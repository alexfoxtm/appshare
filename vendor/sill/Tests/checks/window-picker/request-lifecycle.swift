import Foundation

private final class FixtureConnection {}
private struct FixtureModes {
    var active: ViewerMode? = .mirror
    var mirrorPictureScope: String? = UUID().uuidString.lowercased()
}

@MainActor
private final class StreamClient {
    var viewerModePicked: ViewerMode? = .mirror
    var viewerModeState: FixtureModes? = .init()
    var sceneInFront = true
    var lockWhy: String?
    var lockShade: String?
    var switchingWindow = false
    var connection: FixtureConnection? = .init()
    var sessionHost = "fixture-host"
    var windowPicker: WindowPickerState? = .init(state: .available, previews: 1, windowPreviews: 1,
                                               offscreenPreviews: 1, mirrorFocus: 1)
    var pickerPreviews = [String: String]()
    var pickerPreviewOffer: String?
    var pickerPreviewRequested = false
    var pickerMirrorPictureScope: String?
    weak var pickerMirrorConnection: FixtureConnection?
    var mirrorPreviewRequest: (id: UUID, connection: FixtureConnection, picture: String, task: Task<Bool, Never>)?
    var pickerPreviewChoices: Set<String>?
    var pickerOpen = false
    var pickerWantsInstalledApps = false
    var pickerPages: WindowPickerPages?
    var pickerDeniedUntil: ContinuousClock.Instant?
    var pickerLastRequest: [Bool: ContinuousClock.Instant] = [:]
    var pickerQuery = ""
    var pickerSearchRequest: (offer: String, query: String)?
    var pickerRequestID: UUID?
    var pickerPendingReply: (id: UUID, connection: FixtureConnection, host: String?, picture: String?,
                             installed: Bool, deadline: ContinuousClock.Instant)?
    var pickerReplyTimeout: DispatchWorkItem?
    var sent = [WindowPickerMessage]()

    func sendWindowPicker(_ request: WindowPickerMessage, on expected: FixtureConnection) -> Bool {
        guard connection === expected else { return false }
        sent.append(request)
        return true
    }

    func ready() {
        cancelPickerReplyWait()
        let offer = UUID().uuidString.lowercased()
        windowPicker = .init(state: .ready, offer: offer, choices: [], previews: 1, windowPreviews: 1,
                             offscreenPreviews: 1, mirrorFocus: 1)
        pickerPreviews = ["fixture-window": "fixture-jpeg"]
    }

    // PRODUCTION_METHODS
}

@main
private struct RequestLifecycleCheck {
    @MainActor
    static func main() async {
        await overlappingRequestsReuseOneCatalog()
        await invalidatedRequestsCannotCommit()
    }

    @MainActor
    static func overlappingRequestsReuseOneCatalog() async {
        let client = StreamClient()
        client.pickerLastRequest[false] = .now.advanced(by: .milliseconds(-1_020))
        let first = Task { await client.requestMirrorWindowPreviews() }
        let second = Task { await client.requestMirrorWindowPreviews() }
        let firstResult = await first.value
        let secondResult = await second.value
        precondition(firstResult && secondResult)
        precondition(client.sent.count == 1 && client.windowPicker?.state == .pending)
        client.ready()
        for _ in 0..<8 {
            let reused = await client.requestMirrorWindowPreviews()
            precondition(reused)
            precondition(client.sent.count == 1 && client.pickerPreviews["fixture-window"] == "fixture-jpeg")
        }
        // A caller already in the generic picker method must also reuse a reply that arrives during pacing.
        client.windowPicker = .init(state: .available, previews: 1, windowPreviews: 1)
        client.pickerLastRequest[false] = .now.advanced(by: .milliseconds(-980))
        let overlapping = Task { await client.requestWindowChoices(showPreviews: true) }
        try? await Task.sleep(for: .milliseconds(10))
        client.ready()
        let reusedAfterWait = await overlapping.value
        precondition(reusedAfterWait && client.sent.count == 1)
        precondition(client.pickerPreviews["fixture-window"] == "fixture-jpeg")
        // A genuine host expiry is a new available state, so one replacement is permitted.
        client.windowPicker = .init(state: .available, previews: 1, windowPreviews: 1)
        client.pickerLastRequest[false] = .now.advanced(by: .seconds(-2))
        let refreshed = await client.requestMirrorWindowPreviews()
        precondition(refreshed)
        precondition(client.sent.count == 2 && client.windowPicker?.state == .pending)
        // A silently ignored request must stop masquerading as a host-owned lookup.
        let ignoredRequest = client.pickerPendingReply!.id
        try? await Task.sleep(for: .milliseconds(3_100))
        precondition(client.windowPicker?.state == .available && !client.hasReusableMirrorPreviews)
        client.pickerLastRequest[false] = .now.advanced(by: .seconds(-2))
        let retry = await client.requestMirrorWindowPreviews()
        precondition(retry && client.sent.count == 3 && client.windowPicker?.state == .pending)
        let overlappingRetry = await client.requestMirrorWindowPreviews()
        precondition(overlappingRetry && client.sent.count == 3)
        client.expirePickerReply(ignoredRequest)
        precondition(client.pickerPendingReply != nil && client.windowPicker?.state == .pending)
        // A genuine pending response owns the 15-second host deadline and must not trigger another send.
        client.cancelPickerReplyWait()
        client.expirePickerReply(ignoredRequest)
        precondition(client.windowPicker?.state == .pending && client.hasReusableMirrorPreviews)
        print("Apple picker requests coalesce, retain completed previews, and refresh once after expiry.")
        print("An ignored send expires its local wait and Retry sends once; authoritative host pending stays reusable.")

        let paged = StreamClient()
        let started = await paged.requestMirrorWindowPreviews()
        precondition(started)
        let offer = UUID().uuidString.lowercased()
        func page(_ index: Int) -> WindowPickerState {
            .init(state: .ready, offer: offer,
                  choices: [.init(id: UUID().uuidString.lowercased(), app: "Fixture", title: "Window \(index)")],
                  page: index, pageCount: 2, previews: 1, windowPreviews: 1)
        }
        paged.receiveWindowPickerPage(page(0))
        precondition(paged.sent.count == 2 && paged.sent.last?.offer == offer && paged.sent.last?.page == 1)
        let stillLoading = await paged.requestMirrorWindowPreviews()
        precondition(stillLoading && paged.windowPicker?.state == .pending && paged.sent.count == 2)
        paged.receiveWindowPickerPage(page(1))
        precondition(paged.windowPicker?.choices?.count == 2 && paged.windowPicker?.state == .ready && paged.sent.count == 2)
    }

    @MainActor
    static func invalidatedRequestsCannotCommit() async {
        for invalidation in 0..<4 {
            let client = StreamClient()
            client.pickerLastRequest[false] = .now.advanced(by: .milliseconds(-980))
            let request = Task { await client.requestMirrorWindowPreviews() }
            try? await Task.sleep(for: .milliseconds(10))
            switch invalidation {
            case 0:
                client.connection = FixtureConnection()
            case 1:
                client.viewerModeState?.mirrorPictureScope = UUID().uuidString.lowercased()
            case 2:
                client.pickerQuery = "new search"
                client.pickerRequestID = nil
            default:
                client.clearWindowPickerPages()
            }
            let sent = await request.value
            precondition(!sent)
            precondition(client.sent.isEmpty)
        }
        let client = StreamClient()
        client.pickerLastRequest[false] = .now.advanced(by: .milliseconds(-980))
        let caller = Task { await client.requestMirrorWindowPreviews() }
        try? await Task.sleep(for: .milliseconds(10))
        caller.cancel()
        let successor = Task { await client.requestMirrorWindowPreviews() }
        let shared = await successor.value
        precondition(shared)
        _ = await caller.value
        precondition(client.sent.count == 1)
        for invalidation in 0..<4 {
            let pending = StreamClient()
            let sent = await pending.requestMirrorWindowPreviews()
            precondition(sent)
            let request = pending.pickerPendingReply!.id
            switch invalidation {
            case 0: pending.connection = FixtureConnection()
            case 1: pending.viewerModeState?.mirrorPictureScope = UUID().uuidString.lowercased()
            case 2: pending.pickerQuery = "new search"
            default: pending.lockWhy = "locked"
            }
            pending.expirePickerReply(request)
            precondition(pending.windowPicker?.state == .pending && pending.sent.count == 1)
            if invalidation < 3 { precondition(!pending.hasReusableMirrorPreviews) }
        }
        let installed = StreamClient()
        installed.viewerModePicked = .windows
        installed.viewerModeState?.active = .windows
        installed.windowPicker?.allApps = WindowPickerState.allAppsVersion
        let asked = await installed.requestWindowChoices(allApps: true, showPreviews: false)
        precondition(asked && installed.windowPicker?.catalog == WindowPickerState.installedCatalog)
        installed.expirePickerReply(installed.pickerPendingReply!.id)
        installed.pickerLastRequest[true] = .now.advanced(by: .seconds(-2))
        let retried = await installed.requestWindowChoices(allApps: true, showPreviews: false)
        precondition(retried && installed.sent.count == 2 && installed.sent.allSatisfy { $0.allApps == true })
        installed.clearWindowPickerPages()
        print("Cancelled view callers share the request, while reconnect, retarget, search and picker close reject queued sends.")
    }
}
