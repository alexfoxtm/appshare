import AVFoundation
import CoreAudio
import Darwin
import Foundation
import os
import Security

/// The driver exposes one input and an in-memory feed property. The receiver never opens the Mac's
/// microphone or creates an audio playback engine. All instance methods run on the receiver queue.
///
/// Demand is bound (MicrophoneReaders): the driver lists its readers to this signed host, the binding picks the
/// ones of the granted app, and only those pids are written back as the driver's allow list ('slma'), so a
/// different process reading at the same time renders silence. `appUses` is true only while a bound reader
/// reads; with nothing bound, or a driver that cannot name its readers, it is false (fail closed).
final class HALMicrophoneOutput: MicrophoneOutput {
    static let deviceUID = "net.waypair.appshare.microphone"
    private static let feedSelector: AudioObjectPropertySelector = 0x736c6d66 // 'slmf'
    static let readersSelector: AudioObjectPropertySelector = 0x736c6d72 // 'slmr'
    static let allowedSelector: AudioObjectPropertySelector = 0x736c6d61 // 'slma'
    static let routableSelector: AudioObjectPropertySelector = 0x736c6d64 // 'slmd'
    /// The Mac's own input, forwarded while AppShare Microphone is the default (host-only).
    private static let macFeedSelector: AudioObjectPropertySelector = 0x736c6d6d // 'slmm'
    /// The physical device the Mac's input is captured from (host-only). Never this device's own UID.
    private static let macSourceSelector: AudioObjectPropertySelector = 0x736c6d69 // 'slmi'
    private static let rate = 48_000.0
    private static let maxFeedFrames = 1024
    let queue: DispatchQueue
    private var device: AudioObjectID?
    private var timer: DispatchSourceTimer?
    private var lastEnd: UInt64?
    private(set) var ready = false
    private(set) var appUses = false
    var onReady: ((Bool) -> Void)?
    var onApp: ((Bool) -> Void)?
    private(set) var running = false
    private(set) var ioBuffer = 0.010
    let outputLatency = 0.0
    private var binding: MicrophoneReaders.Binding
    private let facts: MicrophoneProcessFacts
    /// This host's own pid: the process that writes the feed, never an allowed reader.
    private let writer: Int32
    private var allowed: [Int32]?
    private var authorizedCache: (readers: Set<MicrophoneReaders.Reader>, binding: MicrophoneReaders.Binding, at: Double, pids: [Int32])?
    /// The physical input behind the default route (the route journal's), and the capture feeding it
    /// into 'slmm'. Kept across a device that comes and goes; never followed to "the default", which
    /// after the switch is AppShare Microphone itself.
    private var macSourceUID: String?
    private var macSourceWritten: String?
    private var capture: MacMicrophoneCapture?

    init(queue: DispatchQueue, binding: MicrophoneReaders.Binding = .none,
         facts: MicrophoneProcessFacts = SystemProcessFacts(), writer: Int32 = Int32(getpid())) {
        self.queue = queue
        self.binding = binding
        self.facts = facts
        self.writer = writer
        // No Core Audio here. This init runs on the main actor at launch (StreamCoordinator), and a
        // wedged coreaudiod must never hold the picture: `watch()` reads the route on `queue`.
    }

    /// On the receiver queue: the granted app changed (a share began or ended). Takes effect at once.
    func bind(_ binding: MicrophoneReaders.Binding) {
        self.binding = binding
        authorizedCache = nil
        refresh()
    }

    /// On the receiver queue: the physical input behind the route (the journal's UID), or nil to turn
    /// the pass-through off. Never the default read after the switch, and never this device's own UID.
    func setMacSource(_ uid: String?) {
        let source = Self.macSource(uid)
        guard source != macSourceUID else { return }
        macSourceUID = source
        updateMacSource()
    }

    /// The device the pass-through may capture: a real input, never this device itself.
    static func macSource(_ uid: String?) -> String? {
        guard let uid, !uid.isEmpty, uid != deviceUID else { return nil }
        return uid
    }

    private func updateMacSource() {
        guard let device else { return }
        guard let source = macSourceUID else {
            stopMacCapture()
            if macSourceWritten != nil, Self.setMacSource(nil, on: device) { macSourceWritten = nil }
            return
        }
        if capture == nil {
            let capture = MacMicrophoneCapture()
            guard capture.start(uid: source, onFrames: { samples, at in
                Self.writeMac(samples, at: at, to: device)
            }) else {
                // No capture (permission not given yet, or the device is gone): forward nothing
                // rather than let the driver pass through silence.
                if macSourceWritten != nil, Self.setMacSource(nil, on: device) { macSourceWritten = nil }
                return
            }
            self.capture = capture
        }
        if macSourceWritten != source, Self.setMacSource(source, on: device) { macSourceWritten = source }
    }

    private func stopMacCapture() {
        capture?.stop()
        capture = nil
    }

    private static func setMacSource(_ uid: String?, on device: AudioObjectID) -> Bool {
        var address = property(macSourceSelector)
        var value: CFString = (uid ?? "") as CFString
        return withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFString>.stride), $0) == noErr
        }
    }

    /// One packet of the Mac's input, tagged on the same host-clock frame line as the phone's.
    private static func writeMac(_ samples: [Float], at: Double, to device: AudioObjectID) {
        guard !samples.isEmpty, samples.count <= maxFeedFrames, at.isFinite, at > 0 else { return }
        var start = UInt64((at * rate).rounded()).littleEndian
        var bytes = withUnsafeBytes(of: &start) { Data($0) }
        samples.withUnsafeBufferPointer { bytes.append(UnsafeRawBufferPointer($0).bindMemory(to: UInt8.self)) }
        var address = property(macFeedSelector)
        var value = bytes as CFData
        _ = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFData>.stride), $0)
        }
    }

    /// The bound readers among the driver's, re-judged when the readers or the binding change and every 5 s
    /// (a pid reused between two looks).
    private func authorized(_ device: AudioObjectID) -> [Int32] {
        guard binding != .none, let plist = Self.copyPlist(device, Self.readersSelector) else { return [] }
        let readers = MicrophoneReaders.parse(plist)
        let set = Set(readers)
        let now = MicrophoneClock.now()
        if let c = authorizedCache, c.readers == set, c.binding == binding, now - c.at < 5 { return c.pids }
        let pids = MicrophoneReaders.authorized(readers, binding: binding, facts: facts, writer: writer)
        authorizedCache = (set, binding, now, pids)
        return pids
    }

    private func writeAllowed(_ pids: [Int32], to device: AudioObjectID?) {
        guard let device, pids != allowed else { return }
        if Self.setPlist(device, Self.allowedSelector, pids.map { NSNumber(value: $0) } as CFArray) { allowed = pids }
    }

    deinit {
        timer?.cancel()
        // No Core Audio here: deinit can run on any thread, the main actor included, and a wedged
        // coreaudiod must never hold it. The receiver stops the feed on `sill.mic` at every share end.
    }

    func watch() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        self.timer = timer
    }

    private func refresh() {
        let route = Self.route()
        if route?.0 != device { allowed = nil; macSourceWritten = nil }
        let pids = route.flatMap { $0.1 ? authorized($0.0) : nil } ?? []
        writeAllowed(pids, to: route?.0)
        let uses = !pids.isEmpty
        // A binding change is not a stop: the ring keeps its samples (design v2.1). Only a device
        // that went away ends the feed here; revoke, Stop, lock and unpair clear through `stop()`.
        if route?.0 != device { stop() }
        device = route?.0
        if device != nil { updateMacSource() } else { stopMacCapture() }
        if ready != (route != nil) {
            ready = route != nil
            onReady?(ready)
        }
        if appUses != uses {
            appUses = uses
            onApp?(appUses)
        }
    }

    func start() -> Bool {
        guard appUses, let (device, demand) = Self.route(), demand, device == self.device,
              Self.feed(Data(), to: device) else { return false }
        var frames: UInt32 = 0
        if Self.get(device, Self.property(kAudioDevicePropertyBufferFrameSize), into: &frames), frames > 0 {
            ioBuffer = Double(frames) / Self.rate
        }
        running = true
        lastEnd = nil
        return true
    }

    func stop() {
        if running, let device { _ = Self.feed(Data(), to: device) }
        running = false
        lastEnd = nil
    }

    /// The next phone won the input: every sample the last one queued is overwritten with silence
    /// (design v2.1), so none of it plays after `microphone.replaced`. The ring is never cleared here.
    func replace() {
        guard running, let device, let end = lastEnd else { return }
        let now = UInt64((MicrophoneClock.now() * Self.rate).rounded())
        var tag = min(end, now + UInt64(Self.rate * 0.65))
        while tag > now {
            let count = Int(min(tag - now, UInt64(Self.maxFeedFrames)))
            let start = tag - UInt64(count)
            var from = start.littleEndian
            var bytes = withUnsafeBytes(of: &from) { Data($0) }
            bytes.append(Data(count: count * MemoryLayout<Float>.size))
            guard Self.feed(bytes, to: device) else { return }
            tag = start
        }
        lastEnd = nil
    }

    func reading() -> (sample: Double, time: Double)? {
        guard running else { return nil }
        let now = MicrophoneClock.now()
        return (now * Self.rate, now)
    }

    func schedule(_ samples: [Float], at: Double?) {
        guard running, let device, !samples.isEmpty, samples.count <= Self.maxFeedFrames else { return }
        let current = (MicrophoneClock.now() * Self.rate).rounded()
        let scheduled = at?.rounded() ?? lastEnd.map(Double.init) ?? current
        guard scheduled.isFinite, scheduled > 0, abs(scheduled - current) <= Self.rate * 0.65 else { return }
        var start = UInt64(scheduled).littleEndian
        var bytes = withUnsafeBytes(of: &start) { Data($0) }
        samples.withUnsafeBufferPointer { bytes.append(UnsafeRawBufferPointer($0).bindMemory(to: UInt8.self)) }
        guard Self.feed(bytes, to: device) else { stop(); return }
        lastEnd = UInt64(scheduled) + UInt64(samples.count)
    }

    static func device(uid: String) -> AudioObjectID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var translation = property(kAudioHardwarePropertyTranslateUIDToDevice)
        var cf = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.stride)
        let result = withUnsafePointer(to: &cf) { qualifier in
            AudioObjectGetPropertyData(system, &translation, UInt32(MemoryLayout<CFString>.stride), qualifier, &size, &device)
        }
        return result == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func route() -> (AudioObjectID, Bool)? {
        guard let device = device(uid: deviceUID), let demand = demand(device) else { return nil }
        return (device, demand)
    }

    fileprivate static func demand(_ device: AudioObjectID) -> Bool? {
        var transport: UInt32 = 0
        guard get(device, property(kAudioDevicePropertyTransportType), into: &transport),
              transport == kAudioDeviceTransportTypeVirtual else { return nil }
        var alive: UInt32 = 0
        guard get(device, property(kAudioDevicePropertyDeviceIsAlive), into: &alive), alive == 1 else { return nil }
        var value: Unmanaged<CFNumber>?
        var status: Int32 = 0
        guard get(device, property(feedSelector), into: &value), let number = value?.takeRetainedValue(),
              CFGetTypeID(number) == CFNumberGetTypeID(), CFNumberGetValue(number, .sInt32Type, &status),
              status == 1 || status == 2,
              copyPlist(device, readersSelector) is [Any],
              copyPlist(device, allowedSelector) is [Any] else { return nil }
        var address = property(allowedSelector)
        var writable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &address, &writable) == noErr, writable.boolValue else { return nil }
        return status == 2
    }

    static func copyPlist(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Any? {
        var value: Unmanaged<CFPropertyList>?
        guard get(device, property(selector), into: &value), let object = value?.takeRetainedValue() else { return nil }
        return object
    }

    static func setPlist(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ plist: CFPropertyList) -> Bool {
        var address = property(selector)
        var value: CFPropertyList = plist
        return withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFPropertyList>.stride), $0) == noErr
        }
    }

    private static func feed(_ bytes: Data, to device: AudioObjectID) -> Bool {
        var address = property(feedSelector)
        var value = bytes as CFData
        return withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFData>.stride), $0) == noErr
        }
    }

    static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, into value: inout T) -> Bool {
        var address = property
        var size = UInt32(MemoryLayout<T>.stride)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr
        } && size == MemoryLayout<T>.stride
    }
}

/// The Mac's own input, forwarded into AppShare Microphone while that device is the default: it reads
/// one named physical device, converts to 48 kHz mono Float32 and hands each block with its host time
/// to the driver's 'slmm'. It never follows the system default: after the switch that is AppShare
/// Microphone itself, and hearing it back would feed the microphone into itself.
final class MacMicrophoneCapture {
    /// Asked once: every 250 ms look asks again until the person answers.
    private static let asked = OSAllocatedUnfairLock(initialState: false)
    private lazy var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var onFrames: (([Float], Double) -> Void)?
    private var running = false

    /// Starts on the device `uid` names. False when there is no permission yet (it is asked for once)
    /// or the device cannot be opened; the caller keeps the pass-through off until it can.
    func start(uid: String, onFrames: @escaping ([Float], Double) -> Void) -> Bool {
        guard !running else { return true }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            let first = Self.asked.withLock { asked -> Bool in
                if asked { return false }
                asked = true
                return true
            }
            if first { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
            return false
        default:
            return false
        }
        guard let device = HALMicrophoneOutput.device(uid: uid) else { return false }
        let input = engine.inputNode
        guard let unit = input.audioUnit else { return false }
        var deviceID = device
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &deviceID, UInt32(MemoryLayout<AudioObjectID>.stride)) == noErr else { return false }
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1,
                                         interleaved: false),
              let converter = AVAudioConverter(from: hardware, to: output) else { return false }
        self.converter = converter
        self.outputFormat = output
        self.onFrames = onFrames
        input.installTap(onBus: 0, bufferSize: 1024, format: hardware) { [weak self] buffer, time in
            self?.tapped(buffer, time: time)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.converter = nil
            self.outputFormat = nil
            self.onFrames = nil
            return false
        }
        running = true
        return true
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        outputFormat = nil
        onFrames = nil
    }

    private func tapped(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard let converter, let output = outputFormat, let onFrames else { return }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var supplied = false
        let input: AVAudioConverterInputBlock = { _, status in
            guard !supplied else { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        var error: NSError?
        guard converter.convert(to: converted, error: &error, withInputFrom: input) != .error,
              converted.frameLength > 0, let data = converted.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
        let at = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : MicrophoneClock.now()
        onFrames(samples, at)
    }
}

package enum AppShareMicrophoneSetup {
    package enum Status {
        case ready
        case driverNotLoaded
        case driverUnavailable
    }

    package static var status: Status {
        guard let device = HALMicrophoneOutput.device(uid: HALMicrophoneOutput.deviceUID) else { return .driverNotLoaded }
        return HALMicrophoneOutput.demand(device) == nil ? .driverUnavailable : .ready
    }
}

/// The kernel and code signing, as MicrophoneReaders asks. Reads only the readers the driver named.
struct SystemProcessFacts: MicrophoneProcessFacts {
    func isAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    func parent(_ pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    func teamID(_ pid: Int32) -> String? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// Core Audio for MicrophoneRoute. Changes the default input only when the route asks, never restarts audio.
final class CoreAudioMicrophoneRouteSystem: MicrophoneRouteSystem {
    let appShareUID = HALMicrophoneOutput.deviceUID
    private typealias H = HALMicrophoneOutput
    private var listener: AudioObjectPropertyListenerBlock?
    private let switchWhileInUse = OSAllocatedUnfairLock(initialState: false)

    /// Runs `work` with the live-call refusal off: the session button may switch while the current
    /// input is in use (design v2.1), the older single-window route may not. Every route operation is
    /// serialized on the route's queue, so the flag covers exactly this call.
    func withSwitchAllowed<T>(_ allowed: Bool, _ work: () -> T) -> T {
        switchWhileInUse.withLock { $0 = allowed }
        defer { switchWhileInUse.withLock { $0 = false } }
        return work()
    }

    /// Calls `changed` on `queue` whenever the Mac's default input changes, until `stopWatching(on:)`.
    /// Registers and removes on that queue too: Core Audio is never called on the main actor.
    func watchDefaultInput(on queue: DispatchQueue, _ changed: @escaping () -> Void) {
        queue.async { [self] in
            guard listener == nil else { return }
            var address = H.property(kAudioHardwarePropertyDefaultInputDevice)
            let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block) == noErr {
                listener = block
            }
        }
    }

    func stopWatching(on queue: DispatchQueue) {
        queue.async { [self] in
            guard let block = listener else { return }
            var address = H.property(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
            listener = nil
        }
    }

    func defaultInputUID() -> String? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard H.get(AudioObjectID(kAudioObjectSystemObject), H.property(kAudioHardwarePropertyDefaultInputDevice), into: &device),
              device != kAudioObjectUnknown else { return nil }
        return uid(of: device)
    }

    func setDefaultInput(_ uid: String) -> Bool {
        guard var device = H.device(uid: uid) else { return false }
        var address = H.property(kAudioHardwarePropertyDefaultInputDevice)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.stride), &device) == noErr
    }

    func deviceExists(_ uid: String) -> Bool {
        guard let device = H.device(uid: uid) else { return false }
        var alive: UInt32 = 0
        return H.get(device, H.property(kAudioDevicePropertyDeviceIsAlive), into: &alive) && alive == 1
    }

    func isRunningSomewhere(_ uid: String) -> Bool {
        if switchWhileInUse.withLock({ $0 }) { return false }
        guard let device = H.device(uid: uid) else { return false }
        var running: UInt32 = 0
        return H.get(device, H.property(kAudioDevicePropertyDeviceIsRunningSomewhere), into: &running) && running != 0
    }

    func setRoutable(_ on: Bool) -> Bool {
        guard let device = H.device(uid: appShareUID) else { return !on }
        return H.setPlist(device, H.routableSelector, NSNumber(value: on ? 1 : 0))
    }

    func fallbackInputUID() -> String? {
        var address = H.property(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return nil }
        var first: String?
        for device in devices {
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let uid = uid(of: device), uid != appShareUID else { continue }
            var transport: UInt32 = 0
            if H.get(device, H.property(kAudioDevicePropertyTransportType), into: &transport),
               transport == kAudioDeviceTransportTypeBuiltIn { return uid }
            if first == nil { first = uid }
        }
        return first
    }

    private func uid(of device: AudioObjectID) -> String? {
        var value: Unmanaged<CFString>?
        guard H.get(device, H.property(kAudioDevicePropertyDeviceUID), into: &value), let uid = value?.takeRetainedValue() else { return nil }
        return uid as String
    }
}
