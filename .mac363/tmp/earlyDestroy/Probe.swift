import Foundation
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL", what); exit(1) } }
final class SCStream {}
final class MonitorInput { var stopped=false; func stop() { stopped=true } }
final class MirrorVirtualDisplay { var stops=0; func stop() { stops += 1 } }
final class MirrorDesktopLayout {
    var attempts=0, settles=3
    var observe: () -> Void = {}
    func restore(until deadline: ContinuousClock.Instant?=nil) -> Bool {
        observe(); attempts += 1
        return attempts >= settles
    }
}
struct MirrorCapture { let recipient: ObjectIdentifier; let generation=UUID(), epoch=UUID() }
class Mode {
    var selected: UUID? = UUID()
    var notes=0
    func mirrorFocusNote(_ text:String?,under:UUID,replacing:String){notes+=1}
    func revokeMirrorControl() {}
}
final class Capture {
    var currentStream: SCStream?
    var stopped=false
    func revokeStarts(){ stopped=true }
    func clearFrameHandler(owned: SCStream) {}
}
final class Injector {
    var released=false, repeating=true
    func stopRepeating(){repeating=false}
    func releaseKeys(of: ObjectIdentifier, revoked: Bool){released=revoked}
}
final class Mic {
    enum Binding {case none}
    var fenced=false, unbound=false, revoked=false
    func fence(){fenced=true}
    func bind(_ binding: Binding){unbound=true}
    func revoked(_ c: NSObject){revoked=true}
}
final class Prompt {
    var declined=false
    func resolve(_ b:Bool){declined = !b}
}
struct Independent {
    var picture: MirrorCapture
    var watch: Task<Void,Never>?
    var pipeline: MonitorInput
}
struct Focus { var task: Task<Void,Never> }
@MainActor final class Fixture {
    var publication=ScopedPublication(), capture=Capture(), injector=Injector()
    var viewerModes=[ObjectIdentifier:Mode](), independentMirrors=[ObjectIdentifier:Independent]()
    var lastPublished=[ObjectIdentifier:Int](), connections=[ObjectIdentifier:NSObject]()
    var mirrorCapture: MirrorCapture?, mirrorAudio:Int?=1, mirrorAudioRequests=Set([1])
    var mirrorAudioPrompt:Prompt?=Prompt(), mirrorMicApp:Int?=1, microphone:Mic?=Mic(), micStates=[ObjectIdentifier:Int]()
    var mirrorWatch:Task<Void,Never>?, mirrorSpaceSwitch:Task<Void,Never>?, mirrorWindowFocus:Focus?
    var mirrorSpaceTransitions=0, mirrorFocusedKeyboard:Int?, mirrorKeyboardWindow:Int?, mirrorFieldFocusAttempt:Int?
    var mirrorControlSpace:Int?, mirrorControlSpaceTransitions:Int?, mirrorInputHeldForSpaces=false
    var mirrorSpaces:Int?, mirrorWorkspaces:Int?, mirrorActivation:Int?
    func cancelMirrorControl(for id:ObjectIdentifier){}
    func republishPickers(){}
    func unwatchMirrorSpaces(){}
    func audioFollow(){}
    func finishScopedCapture(epoch:UUID,stream:SCStream?){}
        private var gatheredDesktop: (owner: ObjectIdentifier, layout: MirrorDesktopLayout, monitor: MonitorInput)?
    private struct DesktopRestore {
        let layout: MirrorDesktopLayout
        var retiring: (display: MirrorVirtualDisplay, deadline: ContinuousClock.Instant)?
    }
    private var pendingDesktopRestore: [ObjectIdentifier: DesktopRestore] = [:]
    private var desktopExitDeadline: ContinuousClock.Instant?

    @discardableResult
    private func restoreDesktop(for id: ObjectIdentifier, retiring display: MirrorVirtualDisplay? = nil) -> Bool {
        if let group = gatheredDesktop, group.owner == id {
            group.monitor.stop()
            gatheredDesktop = nil
            pendingDesktopRestore[id] = DesktopRestore(layout: group.layout)
        }
        guard var pending = pendingDesktopRestore[id] else { display?.stop(); return true }
        // A repeated Stop cannot renew the wait or give another display to the old layout.
        if let retiring = pending.retiring {
            if display !== retiring.display { display?.stop() }
            return false
        }
        if let display {
            // Allow one outstanding gather move and its return (1.5 s each), plus observation time.
            pending.retiring = (display, desktopExitDeadline ?? .now + .milliseconds(3400))
            pendingDesktopRestore[id] = pending
        }
        if pending.layout.restore(until: desktopExitDeadline ?? pending.retiring?.deadline) {
            finishDesktopRestore(id)
            Task { @MainActor [weak self] in self?.republishPickers() }
            return true
        }
        if desktopExitDeadline == nil { retryDesktopRestore(id, pending: pending) }
        return false
    }

    private func finishDesktopRestore(_ id: ObjectIdentifier) {
        pendingDesktopRestore.removeValue(forKey: id)?.retiring?.display.stop()
    }

    // Quit and signals exit synchronously. WindowServer can finish a Space move while
    // the main actor waits, but the regular retry task cannot run until we return.
    private func drainDesktopRestore(until deadline: ContinuousClock.Instant) {
        while !pendingDesktopRestore.isEmpty, ContinuousClock.now < deadline {
            for (id, pending) in pendingDesktopRestore {
                let limit = min(deadline, pending.retiring?.deadline ?? deadline)
                if ContinuousClock.now >= limit || pending.layout.restore(until: limit) {
                    finishDesktopRestore(id)
                }
            }
            if !pendingDesktopRestore.isEmpty, ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.035)
            }
        }
        for id in pendingDesktopRestore.keys { finishDesktopRestore(id) }
    }

    // A Space move can settle after the frame write. Only the original layout may retry it.
    private static let restoringNote = "Restoring Mac windows…"
    private var restorationAttempt: UUID?
    private func retryDesktopRestore(_ id: ObjectIdentifier, pending: DesktopRestore) {
        let token = UUID()
        restorationAttempt = token
        let selection = pending.retiring == nil ? viewerModes[id]?.selected : nil
        Task { @MainActor [weak self] in
            let deadline = pending.retiring?.deadline
            var backoff = [100, 300, 900, 1500].makeIterator()
            while true {
                if let deadline {
                    try? await Task.sleep(until: min(deadline, .now + .milliseconds(100)), clock: .continuous)
                } else if let delay = backoff.next() {
                    try? await Task.sleep(for: .milliseconds(delay))
                } else { break }
                guard let self, self.restorationAttempt == token,
                      self.pendingDesktopRestore[id]?.layout === pending.layout else { return }
                if let deadline, ContinuousClock.now >= deadline { break }
                if pending.layout.restore(until: deadline) {
                    self.finishDesktopRestore(id)
                    if let selection {
                        _ = self.viewerModes[id]?.mirrorFocusNote(nil, under: selection, replacing: Self.restoringNote)
                    }
                    self.republishPickers()
                    return
                }
            }
            guard let self, self.restorationAttempt == token,
                  self.pendingDesktopRestore[id]?.layout === pending.layout else { return }
            if let selection {
                _ = self.viewerModes[id]?.mirrorFocusNote("Some windows could not be restored. Disconnect to retry.",
                    under: selection, replacing: Self.restoringNote)
            }
            if pending.retiring != nil || self.matchingDisplays[id] == nil { self.finishDesktopRestore(id) }
            self.republishPickers()
        }
    }
    private var matchingDisplays: [ObjectIdentifier: MirrorVirtualDisplay] = [:]

    private func stopMirror(for id: ObjectIdentifier, retaining stream: SCStream? = nil) {
        let matched = matchingDisplays.removeValue(forKey: id)
        defer { restoreDesktop(for: id, retiring: matched); matched?.stop() }
        // A question about a picture that is stopping is moot: dismiss it before anything else.
        cancelMirrorControl(for: id)
        if let viewer = independentMirrors.removeValue(forKey: id) {
            publication.removeIndependentMirror(id, generation: viewer.picture.generation)
            viewer.watch?.cancel()
            viewer.pipeline.stop()
            lastPublished[id] = nil
            return
        }
        guard let mirror = mirrorCapture, mirror.recipient == id else { return }
        publication.revoke(mirror.generation)
        retireMirrorControl(capture: mirror, keepDesktop: true)
        mirrorAudio = nil
        mirrorAudioRequests.removeAll()
        if mirrorMicApp != nil { clearMirrorMic(mirror.recipient) }
        mirrorAudioPrompt?.resolve(false)
        capture.revokeStarts()
        mirrorWatch?.cancel()
        mirrorWatch = nil
        unwatchMirrorSpaces()
        mirrorSpaceTransitions = 0
        mirrorSpaceSwitch?.cancel()
        mirrorSpaceSwitch = nil
        mirrorWindowFocus?.task.cancel()
        mirrorWindowFocus = nil
        mirrorFocusedKeyboard = nil
        mirrorKeyboardWindow = nil
        mirrorFieldFocusAttempt = nil
        mirrorInputHeldForSpaces = false
        mirrorSpaces = nil
        mirrorWorkspaces = nil
        mirrorActivation = nil
        if let stream, capture.currentStream === stream {
            // The previous grant is already revoked. Leave only the SCK session available for retarget.
            capture.clearFrameHandler(owned: stream)
            audioFollow()
            return
        }
        mirrorCapture = nil
        // A new Mirror on this connection must publish its state again, not be told it is unchanged.
        lastPublished[id] = nil
        audioFollow()
        finishScopedCapture(epoch: mirror.epoch, stream: capture.currentStream)
    }
    private func retireMirrorControl(capture mirror: MirrorCapture, keepDesktop: Bool = false) {
        cancelMirrorControl(for: mirror.recipient)
        // C goes first: nothing held may still be authorized by the scope we are ending.
        _ = publication.setMirrorInput(false, generation: mirror.generation, epoch: mirror.epoch)
        injector.stopRepeating()
        injector.releaseKeys(of: mirror.recipient, revoked: true)
        mirrorFocusedKeyboard = nil
        mirrorKeyboardWindow = nil
        mirrorFieldFocusAttempt = nil
        mirrorControlSpace = nil
        mirrorControlSpaceTransitions = nil
        viewerModes[mirror.recipient]?.revokeMirrorControl()
        if !keepDesktop { restoreDesktop(for: mirror.recipient) }
    }
    private func clearMirrorMic(_ id: ObjectIdentifier) {
        mirrorMicApp = nil
        micStates[id] = nil
        microphone?.fence()
        microphone?.bind(.none)
        if let connection = connections[id] { microphone?.revoked(connection) }
    }

    func run(_ scenario:String) async {
        let peer=NSObject(), id=ObjectIdentifier(peer), layout=MirrorDesktopLayout(), display=MirrorVirtualDisplay()
        let m=MirrorCapture(recipient:id), monitor=MonitorInput(), mode=Mode()
        connections[id]=peer; viewerModes[id]=mode; micStates[id]=1
        mirrorCapture=m; matchingDisplays[id]=display; gatheredDesktop=(id, layout, monitor)
        let pub=publication, arm=UUID()
        func grant(_ x: MirrorCapture) {
            pub.prepare(.init(generation:x.generation,recipient:id,clipboard:false,microphone:false,mirrorDisplay:2))
            check(pub.bindCapture(x.epoch,generation:x.generation) && pub.activateCapture(x.epoch,generation:x.generation),"setup")
            check(pub.setMirrorInput(true,generation:x.generation,epoch:x.epoch),"input")
            for mic in [false,true] {
                check(pub.setMirrorAudio(mic:mic,request:arm.uuidString.lowercased(),generation:x.generation,epoch:x.epoch),"audio")
            }
            check(pub.setListening(true,generation:x.generation,subscription:arm),"listening")
        }
        grant(m)
        let prior = scenario == "controlThenStop" ? 1 : 0
        if prior == 1 {
            layout.settles += 1
            retireMirrorControl(capture:m)
            check(pub.grant?.generation==m.generation && pub.listeningNow != nil && pub.grant?.microphone==true,"Stop Control changed media")
            check(pub.mirrorInputScope(for:id,generation:m.generation)==nil && display.stops==0 && layout.attempts==1,"control-only input or restore")
        }
        layout.observe = { [unowned self] in
            check(display.stops == 0 && monitor.stopped,"display stopped before settlement")
            check(!pub.allowsMirror(display:2,generation:m.generation,epoch:m.epoch,to:id) && !pub.allows(.audio,to:id,generation:m.generation),"AX entered with live media")
            check(pub.mirrorInputScope(for:id,generation:m.generation)==nil && injector.released && !injector.repeating,"live input during AX")
            check(microphone!.fenced && microphone!.unbound && microphone!.revoked && mirrorMicApp == nil && micStates[id] == nil,"mic not fenced")
            check(mirrorAudio == nil && mirrorAudioRequests.isEmpty && mirrorAudioPrompt!.declined && capture.stopped,"AX before teardown")
        }
        if scenario=="timeout" {layout.settles=Int.max}
        if scenario=="quit" {desktopExitDeadline = .now + .seconds(1)}
        if scenario=="immediate" {layout.settles=1}
        let start=ContinuousClock.now
        stopMirror(for:id)
        if scenario=="immediate" {check(display.stops==1 && pendingDesktopRestore.isEmpty,"immediate"); print("PASS immediate");return}
        check(display.stops==0 && layout.attempts==1+prior,"outstanding move lost")
        stopMirror(for:id)
        check(display.stops==0 && layout.attempts==1+prior,"Stop repeated")
        if scenario=="quit" {
            drainDesktopRestore(until:desktopExitDeadline!)
        } else {
            let newer=MirrorCapture(recipient:id), other=MirrorVirtualDisplay()
            grant(newer); matchingDisplays[id]=other; mode.selected=UUID()
            check(!pub.setMirrorAudio(mic:true,request:"old",generation:m.generation,epoch:m.epoch),"old response accepted")
            while !pendingDesktopRestore.isEmpty && ContinuousClock.now-start < .seconds(5) {
                try? await Task.sleep(for:.milliseconds(20))
            }
            check(pub.grant?.generation==newer.generation && pub.listeningNow?.generation==newer.generation && pub.grant?.microphone==true,"replacement grant changed")
            check(mode.notes==0 && other.stops==0 && matchingDisplays[id] === other,"replacement display changed")
        }
        check(display.stops==1 && pendingDesktopRestore.isEmpty,"display not retired")
        let elapsed=ContinuousClock.now-start
        if scenario=="timeout" { check(elapsed >= .seconds(3) && elapsed < .seconds(5),"timeout budget") }
        else { check(layout.attempts==3+prior,"missing late response") }
        print("PASS",scenario,"attempts",layout.attempts,"elapsed",elapsed)
    }
}
@main struct Entry {
    @MainActor static func main() async {
        for scenario in ["late","immediate","quit","controlThenStop","timeout"] { await Fixture().run(scenario) }
    }
}
