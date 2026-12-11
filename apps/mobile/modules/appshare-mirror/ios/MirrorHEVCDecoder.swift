import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/HEVCDisplayView.swift (apply/enqueue/checkLayer:
//     format dedupe, sample preparation, flush + wait-for-keyframe)
//   vendor/sill/iOSClient/KeyframePicture.swift (formatDescription/
//     sampleBuffer/decode: one frame through a VTDecompressionSession)
//   vendor/sill/Sources/StreamProtocol/StreamMessage.swift (StreamMessageKind,
//     StreamHeader, ParameterSets)
// Display/zoom/cursor/PiP/input layers are out of scope for this slice.
//
// No UIKit/Expo import, so the simulator-SDK typecheck and the macOS harness
// cover this file.

/// HEVC parameter sets as the host sends them in kind 0
/// (`ParameterSets.encoded()`: nalLen(1) count(1), then per set length(2)
/// + bytes). Pinned to kind 0: nothing else on the wire parses as this.
struct MirrorHEVCParameterSets {
  var nalUnitHeaderLength: Int
  var sets: [Data]

  init(nalUnitHeaderLength: Int, sets: [Data]) {
    self.nalUnitHeaderLength = nalUnitHeaderLength
    self.sets = sets
  }

  func encoded() -> Data {
    var d = Data()
    d.append(UInt8(nalUnitHeaderLength))
    d.append(UInt8(sets.count))
    for s in sets {
      var len = UInt16(s.count).bigEndian
      withUnsafeBytes(of: &len) { d.append(contentsOf: $0) }
      d.append(s)
    }
    return d
  }

  init?(encoded d: Data) {
    guard d.count >= 2 else { return nil }
    let nalLen = Int(d[d.startIndex])
    let count = Int(d[d.startIndex + 1])
    // hvcC-style length prefixes actually seen on the wire are 4; accept
    // the 1...4 range the box format allows and refuse anything else.
    guard (1 ... 4).contains(nalLen), count > 0, count <= MirrorHEVCDecoder.maxParameterSetCount else { return nil }
    var offset = 2
    var result: [Data] = []
    for _ in 0 ..< count {
      guard d.count >= offset + 2 else { return nil }
      let len = (Int(d[d.startIndex + offset]) << 8) | Int(d[d.startIndex + offset + 1])
      offset += 2
      guard len > 0, d.count >= offset + len else { return nil }
      result.append(d.subdata(in: (d.startIndex + offset) ..< (d.startIndex + offset + len)))
      offset += len
    }
    guard offset == d.count else { return nil }
    nalUnitHeaderLength = nalLen
    sets = result
  }
}

/// The result gate for one synchronous decode: the VT callback runs on its
/// own thread and only stores; every signal is raised by the waiting
/// decoder thread after the bounded wait, so a late callback can never
/// surface a picture from a flushed generation.
private final class MirrorHEVCDecodeGate: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var status: OSStatus = -1
  private var image: CVImageBuffer?

  func set(_ s: OSStatus, _ i: CVImageBuffer?) {
    lock.withLock {
      status = s
      image = i
    }
    semaphore.signal()
  }

  func wait(timeout: DispatchTime) -> Bool {
    semaphore.wait(timeout: timeout) == .success
  }

  func result() -> (OSStatus, CVImageBuffer?) {
    lock.withLock { (status, image) }
  }
}

/// Minimum real HEVC decoder for the mirror module (A2 slice, round 1/3).
///
/// What it ports from native, and nothing more:
/// - kind 0 applies parameter sets into a `CMVideoFormatDescription`
///   (HEVCDisplayView.apply: dedupe by encoded bytes, new generation +
///   flush on change, wait-for-keyframe until the first decode).
/// - kind 1 validates one length-prefixed HEVC access unit and prepares
///   exactly the sample HEVCDisplayView.enqueue / KeyframePicture make
///   (CMBlockBuffer + CMSampleBufferCreateReady + DisplayImmediately),
///   then decodes it for real through a cached VTDecompressionSession
///   (KeyframePicture.decode: Box + WaitForAsynchronousFrames becomes a
///   bounded semaphore wait here).
/// - `onFirstFrame` / `onPictureSizeChanged` fire only on a real
///   successful decode; every other path returns false and signals nothing.
/// - every flush bumps the generation, so a late decode result can never
///   surface after `flushForNewGrant`, `clear`, a format failure, or a
///   decode timeout (HEVCDisplayView.checkLayer / SampleGate generations).
/// - bounded work: ported payload caps, a per-access-unit NAL cap, one
///   frame at a time on a serial queue, and a bounded decode wait.
///
/// Narrow handoff to the existing seams (the writer attaches these later;
/// this file edits no other file):
/// - conforms to `MirrorFrameDecoder`, so `MirrorSession(decoder:)` takes
///   it with no session change; the session's generation guard stays the
///   outer one.
/// - `decodePayload(_:kind:isKeyframe:)` is the production entry: the
///   writer parses the 14-byte StreamHeader and forwards kind + payload +
///   the header's actual `isKeyframe` flag. `MirrorTransport.onMessage`
///   carries kind + payload only today, so the legacy `decode(_:kind:)`
///   applies kind 0 and declines kind 1 (counted in
///   `droppedFramesMissingFlag`) rather than guess the flag.
/// - share lifecycle for the writer: `clear()` when opening a share
///   generation (re-arms first-frame), `flushForNewGrant()` on a grant
///   change (waits for the next keyframe without re-arming, so a mid-share
///   resize arrives as `onPictureSizeChanged`).
/// - `onNeedsKeyframe` is the kind-44 sender: the writer binds it to
///   `transport.send(kind: .keyframeRequest, ...)`; the decoder itself only
///   throttles (1/s per interruption, like UnavailableFrameDecoder) and
///   never touches the wire.
///
/// Callbacks run on the decoder's serial queue and must not re-enter the
/// decoder; MirrorSession already hops them to the main actor.
final class MirrorHEVCDecoder: MirrorFrameDecoder {
  /// Ported caps (StreamMessage.maxFramePayload / maxOtherHostPayload).
  static let maxFramePayload = 32 << 20
  static let maxParameterSetsPayload = 4 << 20
  /// Local bounds for this slice.
  static let maxParameterSetCount = 32
  static let maxNALsPerAccessUnit = 256
  static let keyframeRequestInterval: TimeInterval = 1.0
  static let decodeWait: TimeInterval = 1.0

  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?
  var onFirstFrame: ((MirrorGeometry.Size) -> Void)?
  /// Handoff: bound by the writer to the kind-44 send. Throttled here.
  var onNeedsKeyframe: (() -> Void)?

  var pictureSize: MirrorGeometry.Size? {
    work.sync { lastDecodedSize }
  }

  /// Test/read-only state. Backed by `work`; safe to read off-queue.
  var isWaitingForKeyframe: Bool { work.sync { waitingForKeyframe } }
  var hasFormat: Bool { work.sync { format != nil } }
  var currentGeneration: UInt64 { work.sync { generation } }
  var keyframeRequests: Int { work.sync { _keyframeRequests } }
  var droppedFramesMissingFlag: Int { work.sync { _droppedFramesMissingFlag } }

  private let work = DispatchQueue(label: "appshare.mirror.hevc-decode")
  private var format: CMVideoFormatDescription?
  private var session: VTDecompressionSession?
  private var lastParameterSetsData: Data?
  private var nalLength = 4
  private var waitingForKeyframe = true
  private var generation: UInt64 = 0
  // Armed by clear() (and at init): the next real successful decode fires
  // onFirstFrame and disarms. Format changes and flushes never re-arm, so
  // a mid-share resize surfaces as onPictureSizeChanged — which is how
  // MirrorSession updates a live share — while a share that never decoded
  // can never complete (fail-closed, no mock success).
  private var lastDecodedSize: MirrorGeometry.Size?
  private var armedForFirstFrame = true
  private var lastKeyframeRequest = Date.distantPast
  private var _keyframeRequests = 0
  private var _droppedFramesMissingFlag = 0

  // MARK: - MirrorFrameDecoder seam (narrow handoff)

  @discardableResult
  func decode(_ data: Data, kind: MirrorWireKind) -> Bool {
    switch kind {
    case .parameterSets:
      return applyParameterSets(data)
    case .frame:
      // The header's isKeyframe flag has no slot on MirrorTransport.onMessage
      // yet: decline rather than decode a delta as a keyframe or vice versa.
      work.sync { _droppedFramesMissingFlag += 1 }
      return false
    default:
      return false
    }
  }

  /// The production entry. The writer parses the StreamHeader and forwards
  /// the header's actual `isKeyframe` flag with kinds 0/1; other kinds are
  /// declined (they never route to a decoder).
  @discardableResult
  func decodePayload(_ data: Data, kind: MirrorWireKind, isKeyframe: Bool) -> Bool {
    switch kind {
    case .parameterSets:
      return applyParameterSets(data)
    case .frame:
      return work.sync { decodeFrameOnQueue(data, isKeyframe: isKeyframe) }
    default:
      return false
    }
  }

  func requestKeyframe() async {
    work.sync { askForKeyframeOnQueue() }
  }

  // MARK: - Generation-scoped flush

  /// A new grant on the same format: keep the decoder, drop the picture,
  /// wait for the next keyframe. Bumps the generation so in-flight results
  /// can never surface (HEVCDisplayView.beginScopedPictureChange/clear).
  /// Never re-arms onFirstFrame: the share's readiness already fired.
  func flushForNewGrant() {
    work.sync {
      generation &+= 1
      invalidateSessionOnQueue()
      waitingForKeyframe = true
      if let desc = format {
        pendingSizeOnQueue = sizeOfFormat(desc)
      }
    }
  }

  /// A new share generation: forget the format too and re-arm first-frame;
  /// the writer calls this when opening a share, the only path that makes
  /// the next real decode complete a share (HEVCDisplayView.clear).

  /// A new session: forget the format too; the source starts clean
  /// (HEVCDisplayView.clear). Picture reads nil until a real decode.
  func clear() {
    work.sync {
      generation &+= 1
      invalidateSessionOnQueue()
      format = nil
      lastParameterSetsData = nil
      pendingSizeOnQueue = nil
      lastDecodedSize = nil
      waitingForKeyframe = true
      armedForFirstFrame = true
    }
  }

  // MARK: - Kind 0 (ported from apply)

  @discardableResult
  func applyParameterSets(_ data: Data) -> Bool {
    work.sync { applyOnQueue(data) }
  }

  private var pendingSizeOnQueue: MirrorGeometry.Size?

  private func applyOnQueue(_ data: Data) -> Bool {
    guard data.count <= Self.maxParameterSetsPayload,
          let ps = MirrorHEVCParameterSets(encoded: data),
          !ps.sets.isEmpty, ps.sets.allSatisfy({ !$0.isEmpty })
    else {
      failFormatOnQueue()
      return false
    }
    // Repeats of the current sets keep playing (no new format, no flush).
    if data == lastParameterSetsData, format != nil { return true }
    // Build the format description (KeyframePicture.formatDescription).
    let buffers = ps.sets.map { set -> UnsafeMutablePointer<UInt8> in
      let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
      set.copyBytes(to: p, count: set.count)
      return p
    }
    defer { buffers.forEach { $0.deallocate() } }
    var desc: CMVideoFormatDescription?
    let pointers = buffers.map { UnsafePointer($0) }
    let sizes = ps.sets.map(\.count)
    let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
      allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
      parameterSetSizes: sizes, nalUnitHeaderLength: Int32(ps.nalUnitHeaderLength),
      extensions: nil, formatDescriptionOut: &desc)
    guard status == noErr, let desc else {
      failFormatOnQueue()
      return false
    }
    generation &+= 1
    invalidateSessionOnQueue()
    format = desc
    lastParameterSetsData = data
    nalLength = ps.nalUnitHeaderLength
    waitingForKeyframe = true
    pendingSizeOnQueue = sizeOfFormat(desc)
    return true
  }

  private func failFormatOnQueue() {
    generation &+= 1
    invalidateSessionOnQueue()
    format = nil
    lastParameterSetsData = nil
    pendingSizeOnQueue = nil
    waitingForKeyframe = true
  }

  // MARK: - Kind 1 (ported from enqueue + KeyframePicture.decode)

  private func decodeFrameOnQueue(_ data: Data, isKeyframe: Bool) -> Bool {
    guard let desc = format else { return false }
    guard !data.isEmpty, data.count <= Self.maxFramePayload else { return false }
    // Deltas decode to nothing while the picture waits for its keyframe.
    if waitingForKeyframe, !isKeyframe { return false }
    guard isValidAccessUnit(data, nalLength: nalLength) else { return false }
    let gen = generation
    guard let sample = makeSample(data, format: desc) else { return false }
    if session == nil { session = makeSession(format: desc) }
    guard let vt = session else { return false }
    let gate = MirrorHEVCDecodeGate()
    var info = VTDecodeInfoFlags()
    let submit = VTDecompressionSessionDecodeFrame(
      vt, sampleBuffer: sample, flags: [], infoFlagsOut: &info
    ) { status, flags, image, _, _ in
      gate.set(status, flags.contains(.frameDropped) ? nil : image)
    }
    guard submit == noErr else {
      // The session refused the frame: break it and wait for a keyframe,
      // like checkLayer's flush on a failed layer.
      invalidateSessionOnQueue()
      waitingForKeyframe = true
      askForKeyframeOnQueue()
      return false
    }
    guard gate.wait(timeout: .now() + Self.decodeWait) else {
      // Bounded: abandon the attempt. The generation bump drops the late
      // callback's result when it lands; nothing signals from this frame.
      generation &+= 1
      invalidateSessionOnQueue()
      waitingForKeyframe = true
      askForKeyframeOnQueue()
      return false
    }
    let (status, image) = gate.result()
    guard status == noErr, image != nil, generation == gen else {
      // A late result (or a real decode failure): no picture, no signals.
      // Decoder-reported failures wait for a keyframe and ask once.
      if status != noErr {
        waitingForKeyframe = true
        askForKeyframeOnQueue()
      }
      return false
    }
    // Real successful decode: the only place size signals come from.
    // Armed (fresh share): complete readiness once, then disarm. Live
    // share: a changed size updates through onPictureSizeChanged; an
    // unchanged one resumes silently.
    let size = sizeOfFormat(desc)
    let previous = lastDecodedSize
    lastDecodedSize = size
    pendingSizeOnQueue = nil
    waitingForKeyframe = false
    if armedForFirstFrame {
      armedForFirstFrame = false
      let cb = onFirstFrame
      cb?(size)
    } else if previous != size {
      let cb = onPictureSizeChanged
      cb?(size)
    }
    return true
  }

  // MARK: - Keyframe ask (ported from checkLayer's onNeedsKeyframe)

  private func askForKeyframeOnQueue() {
    let now = Date()
    guard now.timeIntervalSince(lastKeyframeRequest) >= Self.keyframeRequestInterval else { return }
    lastKeyframeRequest = now
    _keyframeRequests += 1
    let cb = onNeedsKeyframe
    cb?()
  }

  // MARK: - Primitives

  private func sizeOfFormat(_ desc: CMVideoFormatDescription) -> MirrorGeometry.Size {
    let d = CMVideoFormatDescriptionGetDimensions(desc)
    return MirrorGeometry.Size(width: Double(d.width), height: Double(d.height))
  }

  /// Strict walk of one length-prefixed access unit (hvcC style): every
  /// NAL length must land inside the payload, at least one NAL, nothing
  /// trailing, count capped so one frame is bounded work.
  private func isValidAccessUnit(_ data: Data, nalLength: Int) -> Bool {
    var offset = 0
    var count = 0
    let total = data.count
    while offset < total {
      guard total - offset >= nalLength else { return false }
      var len = 0
      for i in 0 ..< nalLength {
        len = (len << 8) | Int(data[data.startIndex + offset + i])
      }
      guard len > 0, len <= total - offset - nalLength else { return false }
      offset += nalLength + len
      count += 1
      if count > Self.maxNALsPerAccessUnit { return false }
    }
    return count > 0
  }

  /// Exactly the sample HEVCDisplayView.enqueue / KeyframePicture.sampleBuffer
  /// make: block memory, replaced bytes, one ready sample, DisplayImmediately.
  private func makeSample(_ data: Data, format desc: CMVideoFormatDescription) -> CMSampleBuffer? {
    let count = data.count
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil,
      customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0,
      blockBufferOut: &block) == noErr, let block,
      CMBlockBufferAssureBlockMemory(block) == noErr
    else { return nil }
    let replaced = data.withUnsafeBytes { raw -> OSStatus in
      guard let base = raw.baseAddress else { return -1 }
      return CMBlockBufferReplaceDataBytes(
        with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
    }
    guard replaced == noErr else { return nil }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
    var size = count
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReady(
      allocator: nil, dataBuffer: block, formatDescription: desc, sampleCount: 1,
      sampleTimingEntryCount: 1, sampleTimingArray: &timing,
      sampleSizeEntryCount: 1, sampleSizeArray: &size,
      sampleBufferOut: &sample) == noErr, let sample
    else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
       let first = attachments.firstObject as? NSMutableDictionary
    {
      first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
    }
    return sample
  }

  private func makeSession(format desc: CMVideoFormatDescription) -> VTDecompressionSession? {
    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    ]
    var made: VTDecompressionSession?
    let status = VTDecompressionSessionCreate(
      allocator: nil, formatDescription: desc, decoderSpecification: nil,
      imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
      decompressionSessionOut: &made)
    guard status == noErr, let made else { return nil }
    return made
  }

  private func invalidateSessionOnQueue() {
    if let s = session {
      VTDecompressionSessionInvalidate(s)
      session = nil
    }
  }
}
