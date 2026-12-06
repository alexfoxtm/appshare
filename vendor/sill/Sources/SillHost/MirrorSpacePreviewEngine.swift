import CoreGraphics
import Foundation
import StreamProtocol

/// Composes one picture per Space the live Mirror stream is not showing, and hands the JPEG to the caller.
///
/// The caller sends it. This type does not publish the window list and does not ask for a keyframe.
/// One capture pass runs at a time. Cancelling a pass keeps its slot until that pass has returned.
/// Each pass walks due Spaces ordered by last attempt (never attempted first, ties in catalog order) so
/// slow or hung windows on any number of Spaces cannot starve a healthy Space.
/// A screenshot uses the thumbnail path's timeout. The first one that does not return records that Space's
/// attempt and ends the pass, and a picture that arrives after that pass ended is not stored.
/// A pass that is no longer for the live grant sends nothing.
@MainActor
final class MirrorSpacePreviewEngine {
    struct Desk {
        var displayUUID: String
        var bounds: CGRect
        var current: String
        var ids: [String]
        /// This display is the one Full Screen Mirror is streaming.
        var streamed: Bool
    }

    enum Fetch {
        case ready(CGImage)
        case empty
        case hung

        var hung: Bool {
            if case .hung = self { return true }
            return false
        }

        var image: CGImage? {
            if case .ready(let image) = self { return image }
            return nil
        }
    }

    struct SourceWindow {
        var id: CGWindowID
        var pid: pid_t?
        var own: Bool
        var windowLayer: Int
        var frame: CGRect
        var capture: @MainActor () async -> Fetch
    }

    struct Environment {
        var windows: @MainActor () async -> [SourceWindow]
        var minimized: @MainActor (Set<pid_t>) -> [MirrorSpacePreviews.WindowMark]
        var spaces: @MainActor (CGWindowID) -> [String]
        var now: @MainActor () -> TimeInterval
    }

    private struct Target {
        var desk: Desk
        var space: String
        var key: String
    }

    private let environment: Environment
    private var store = MirrorSpacePreviews.Store()
    private var task: Task<Void, Never>?
    private var audience: ObjectIdentifier?
    private var pass = MirrorSpacePreviews.Pass()
    private var returnSeen = 0
    private var returnApplied = 0

    init(environment: Environment) {
        self.environment = environment
    }

    var passInFlight: Bool { pass.inFlight }

    func reset() {
        pass.cancel()
        task?.cancel()
        if task == nil { pass.finish() }
        store.reset()
        audience = nil
        returnApplied = returnSeen
    }

    /// The viewer cleared its pictures and asked once. The next due pass sends each one again.
    func viewerReturned() {
        returnSeen += 1
    }

    func consider(recipient: ObjectIdentifier, flagged: Bool, holdsGrant: Bool, locked: Bool, switching: Bool,
                  now: TimeInterval, desks: [Desk], live: @escaping @MainActor () -> Bool,
                  admitsApplication: @escaping @MainActor (pid_t?) -> Bool,
                  send: @escaping @MainActor (Data) -> Void) {
        if audience != recipient {
            pass.cancel()
            store.reset()
            audience = recipient
        }
        if returnSeen != returnApplied {
            store.forgetSent()
            returnApplied = returnSeen
        }
        let grantDisplay = desks.first(where: \.streamed)?.displayUUID
        let pictured = desks.filter { MirrorSpacePreviews.admits(pictureDisplay: $0.displayUUID, grantDisplay: grantDisplay) }
        let catalog = Set(pictured.flatMap { desk in desk.ids.map { MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: $0) } })
        store.retain(catalog)
        let open = MirrorSpacePreviews.Decision(flagged: flagged, holdsGrant: holdsGrant, locked: locked,
                                                switching: switching, secondsSinceRefresh: nil, bytesChanged: true)
        var listed: [MirrorSpacePreviews.Desk] = []
        var byKey: [String: Target] = [:]
        for desk in pictured {
            for space in desk.ids {
                let streamed = desk.streamed && space == desk.current
                listed.append(.init(display: desk.displayUUID, space: space, streamed: streamed))
                let key = MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: space)
                if !streamed, byKey[key] == nil {
                    byKey[key] = Target(desk: desk, space: space, key: key)
                }
            }
        }
        let orderedDue = MirrorSpacePreviews.orderDue(
            MirrorSpacePreviews.due(desks: listed, store: store, now: now, decision: open),
            store: store
        )
        let targets = orderedDue.compactMap { byKey[$0] }
        guard !targets.isEmpty, live() else { return }
        guard let token = pass.start() else { return }
        let job = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.capture(targets: targets, passStarted: now, token: token,
                               live: live, admitsApplication: admitsApplication, send: send)
            // A later pass cannot start until finish, so this task is still the current one.
            self.task = nil
            self.pass.finish()
        }
        task = job
    }

    private func capture(targets: [Target], passStarted: TimeInterval, token: MirrorSpacePreviews.Pass.Token,
                         live: @MainActor () -> Bool, admitsApplication: @MainActor (pid_t?) -> Bool,
                         send: @MainActor (Data) -> Void) async {
        guard pass.current(token), live() else { return }
        let windows = await environment.windows()
        guard pass.current(token), live() else { return }
        let candidates = windows.enumerated().filter { _, window in
            window.windowLayer == 0 && !window.own
                && window.frame.width > 0 && window.frame.height > 0
                && admitsApplication(window.pid)
        }
        let minimized = environment.minimized(Set(candidates.compactMap { $0.element.pid }))
        var placed: [(window: SourceWindow, order: Int, spaces: [String])] = []
        for (order, window) in candidates {
            let pid = window.pid ?? 0
            guard !MirrorSpacePreviews.hides(pid: pid, windowID: window.id, marks: minimized) else { continue }
            placed.append((window, order, environment.spaces(window.id)))
        }
        var shots: [CGWindowID: CGImage?] = [:]
        for target in targets {
            guard pass.current(token), live() else { return }
            let desk = target.desk
            let space = target.space
            let key = target.key
            let streamed = desk.streamed && space == desk.current
            guard !streamed else { continue }
            let chosen = placed.filter { $0.spaces.contains(space) }.prefix(MirrorSpacePreviews.windowCap)
            var images: [CGImage?] = []
            var frames: [MirrorSpacePreviews.Window] = []
            for item in chosen {
                guard pass.current(token), live() else { return }
                guard admitsApplication(item.window.pid) else { continue }
                let image: CGImage?
                if let cached = shots[item.window.id] {
                    image = cached
                } else {
                    let fetched = await item.window.capture()
                    switch MirrorSpacePreviews.ShotBudget.decide(returned: !fetched.hung,
                                                                  passCurrent: pass.current(token) && live(),
                                                                  hasImage: fetched.image != nil) {
                    case .endPass:
                        store.touch(key, at: MirrorSpacePreviews.refreshStamp(produced: environment.now(), passStarted: passStarted))
                        pass.cancel()
                        return
                    case .discard:
                        return
                    case .blank, .keep:
                        guard admitsApplication(item.window.pid) else { continue }
                        let taken = fetched.image
                        shots[item.window.id] = taken
                        image = taken
                    }
                }
                guard pass.current(token), live() else { return }
                images.append(image)
                frames.append(.init(frame: item.window.frame, minimized: false, order: item.order))
            }
            guard let composed = MirrorSpacePreviews.compose(images: images, windows: frames, display: desk.bounds,
                                                             card: MirrorSpacePreviews.card, background: nil),
                  let jpeg = MirrorSpacePreviews.jpegData(composed, maxBytes: MirrorWorkspacePreview.maxBytes - MirrorWorkspacePreview.prefixBytes),
                  let display = UUID(uuidString: desk.displayUUID), let spaceID = UInt64(space), spaceID > 0,
                  let payload = MirrorWorkspacePreview.encode(display: display, space: spaceID, jpeg: jpeg) else {
                if pass.current(token), live() {
                    store.touch(key, at: MirrorSpacePreviews.refreshStamp(produced: environment.now(), passStarted: passStarted))
                }
                continue
            }
            guard pass.current(token), live() else { return }
            let produced = MirrorSpacePreviews.refreshStamp(produced: environment.now(), passStarted: passStarted)
            if store.changed(key, bytes: jpeg) {
                store.store(key, bytes: jpeg, at: produced)
                send(payload)
            } else {
                store.touch(key, at: produced)
            }
        }
    }
}
