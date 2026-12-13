import Network
import StreamProtocol
import SwiftUI
import WebKit

struct MacSignInScope: Equatable {
    let token: String
    let interactive: Bool
    let handoff: Bool
    let launchID: String?

    init?(_ list: WindowList) {
        guard Self.isOwnLock(list),
              let token = list.screenSignIn, ScreenSignIn.isToken(token) else { return nil }
        self.token = token
        launchID = list.launchID
        interactive = list.screenSignInDisplay == ScreenSignIn.displayGeneration
        handoff = interactive && list.launchID?.isEmpty == false && list.screenSignInHandoff == ScreenSignIn.handoffGeneration
    }

    static func isOwnLock(_ list: WindowList) -> Bool {
        list.scopedWindow == true && list.active == .none && list.locked == true &&
            list.offConsole != true && list.offConsoleView != true && list.windowPicker == nil
    }
}

struct MacSignInList {
    let offer: MacSignInScope?
    private let launchID: String?
    private let ownLock: Bool
    private let offerWithdrawn: Bool
    private let unlocked: Bool
    private let scopedUse: Bool

    init(_ list: WindowList) {
        offer = MacSignInScope(list)
        launchID = list.launchID
        ownLock = MacSignInScope.isOwnLock(list)
        offerWithdrawn = list.screenSignIn == nil
        unlocked = list.scopedWindow == true && list.locked != true && list.offConsole != true &&
            list.offConsoleView != true && list.active != .desktop && list.screenSignIn == nil
        if case .window = list.active {
            scopedUse = unlocked
        } else {
            scopedUse = unlocked && list.windowPicker?.version == WindowPickerState.version
        }
    }

    func mayAwaitHandoff(_ scope: MacSignInScope) -> Bool {
        scope.handoff && launchID == scope.launchID && (unlocked || ownLock && (offerWithdrawn || offer == scope))
    }

    func mayUseApp(_ scope: MacSignInScope) -> Bool {
        scope.handoff && launchID == scope.launchID && scopedUse
    }
}

struct MacSignInOffer: Equatable {
    let scope: MacSignInScope
    let owner: NWConnection
    let macID: String
    let pin: Data
    let route: SessionRoute

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner === rhs.owner && lhs.scope == rhs.scope && lhs.macID == rhs.macID &&
            lhs.pin == rhs.pin && lhs.route == rhs.route
    }
}

struct MacSignInHold {
    enum Phase { case awaitingHandoff, awaitingScopedList, scoped }

    let id = UUID()
    let offer: MacSignInOffer
    let transitionDeadline = ProcessInfo.processInfo.systemUptime + 5
    var phase: Phase
    var sawScopedList = false

    func permits(_ list: MacSignInList) -> Bool {
        sawScopedList ? list.mayUseApp(offer.scope) : list.mayAwaitHandoff(offer.scope)
    }

    var transitionTimeRemaining: TimeInterval { max(0, transitionDeadline - ProcessInfo.processInfo.systemUptime) }
}

extension StreamClient {
    func signInOffer(_ scope: MacSignInScope?, from owner: NWConnection) -> MacSignInOffer? {
        guard let scope,
              let session, let macID = session.macID, let pin = savedMac(macID)?.fingerprintData else { return nil }
        let offer = MacSignInOffer(scope: scope, owner: owner, macID: macID, pin: pin, route: session.route)
        return trustsMacSignIn(offer) ? offer : nil
    }

    func trustsMacSignIn(_ offer: MacSignInOffer) -> Bool {
        guard let session, session.macID == offer.macID, session.route == offer.route,
              let saved = savedMac(offer.macID), saved.revoked != true, saved.newKey != true,
              saved.fingerprintData == offer.pin else { return false }
        // A remote winner was authenticated against the saved Mac's pinned key by RemoteConnector.
        if session.route.isRemote { return session.remotePin == offer.pin }
        return session.home == .saved(pin: offer.pin)
    }

    func updateMacSignInOffer(_ offer: MacSignInOffer?) {
        guard macSignInOffer != offer else { return }
        if let signIn = macSignIn, signIn.offer != offer { closeMacSignIn() }
        macSignInOffer = offer
    }

    func clearMacSignIn() {
        suspendMacSignIn()
        updateMacSignInOffer(nil)
    }

    func suspendMacSignIn() {
        endMacSignInHold()
        closeMacSignIn()
    }

    func recheckMacSignInTrust() {
        if let hold = macSignInHold, !trustsMacSignIn(hold.offer) { endMacSignInHold() }
        if let offer = macSignInOffer, !trustsMacSignIn(offer) { updateMacSignInOffer(nil) }
    }

    func invalidateMacSignIn(on owner: NWConnection) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.connection === owner else { return }
            self.clearMacSignIn()
        }
    }

    fileprivate func canUseMacSignIn(_ offer: MacSignInOffer) -> Bool {
        connected && hostScopedWindow && !switchingWindow && active == .none &&
            lockWhy == .screenLocked && lockShade == .locked(.screenLocked) && !lockView &&
            macSignInOffer == offer && connection === offer.owner && offer.owner.state == .ready &&
            sceneInFront && trustsMacSignIn(offer) && macSignInScopeAllows(offer)
    }

    var macSignInAction: MacSignInOffer? {
        guard let offer = macSignInOffer, macSignIn == nil, macSignInHold == nil,
              !usedMacSignInTokens.contains(offer.scope.token), canUseMacSignIn(offer) else { return nil }
        return offer
    }

    func beginMacSignIn(_ offer: MacSignInOffer) {
        guard macSignInAction == offer, let page = MacSignIn.pageURL else { return }
        macSignInIssue = nil
        let signIn = MacSignIn(offer: offer, page: page, client: self)
        macSignIn = signIn
        signIn.start()
    }

    func closeMacSignIn(_ reason: ScreenSignIn.Reason? = nil, tellHost: Bool = true, for expected: MacSignIn? = nil) {
        guard let signIn = macSignIn, expected == nil || signIn === expected else { return }
        macSignIn = nil
        macSignInIssue = reason?.macSignInMessage(interactive: signIn.offer.scope.interactive)
        signIn.finish(reason ?? .closed, tellHost: tellHost)
    }

    fileprivate func sendMacSignIn(_ op: ScreenSignIn.Op, body: Data = Data(), for signIn: MacSignIn,
                                   processed: @escaping @Sendable (NWError?) -> Void = { _ in }) -> Bool {
        guard macSignIn === signIn, canUseMacSignIn(signIn.offer) else { return false }
        let token = signIn.offer.scope.token
        if op == .open, usedMacSignInTokens.contains(token) { return false }
        let frame = ScreenSignIn.Frame(op: op, token: token, body: body)
        guard frame.bodyIsValid, sendOnMacSignInScope(MacSignIn.message(frame), for: signIn.offer, processed: processed) else { return false }
        if op == .open { usedMacSignInTokens.insert(token) }
        return true
    }

    func receiveMacSignIn(_ frame: ScreenSignIn.Frame?, from owner: NWConnection) {
        guard connection === owner else { return }
        if let hold = macSignInHold, hold.offer.owner === owner {
            guard let frame else { endMacSignInHold(); return }
            guard frame.token == hold.offer.scope.token else { return }
            switch frame.op {
            case .handoff where hold.phase == .awaitingHandoff:
                acceptMacSignInHandoff(hold)
            case .close:
                endMacSignInHold(tellHost: false)
            case .error:
                if lockWhy == .screenLocked, let reason = frame.reason {
                    macSignInIssue = reason.macSignInMessage(interactive: true)
                }
                endMacSignInHold(tellHost: false)
            default:
                break // In-flight sign-in traffic has no recipient after the view was torn down.
            }
            return
        }
        guard let signIn = macSignIn, signIn.offer.owner === owner else { return }
        guard let frame else { closeMacSignIn(.denied); return }
        guard frame.token == signIn.offer.scope.token else { return }
        guard frame.op.fromHost else { closeMacSignIn(.denied); return }
        if frame.op == .handoff {
            guard let hold = parkMacSignIn(signIn, hostAccepted: true) else { closeMacSignIn(.denied); return }
            acceptMacSignInHandoff(hold)
            return
        }
        if frame.op != .close, frame.op != .error, !canUseMacSignIn(signIn.offer) {
            if parkMacSignIn(signIn) == nil { closeMacSignIn() }
            return
        }
        signIn.receive(frame)
    }

    func macSignInListChanged(_ list: MacSignInList, from owner: NWConnection, why: LockedMac.Why?) {
        if let signIn = macSignIn, signIn.offer.owner === owner, signIn.offer.scope != list.offer,
           parkMacSignIn(signIn) == nil {
            closeMacSignIn(why == .screenLocked && signIn.offer.scope.interactive ? .closed : nil, for: signIn)
        }
        guard var hold = macSignInHold, hold.offer.owner === owner else { return }
        guard hold.permits(list) else { endMacSignInHold(); return }
        if !hold.sawScopedList, list.mayUseApp(hold.offer.scope) {
            hold.sawScopedList = true
            if hold.phase == .awaitingScopedList {
                hold.phase = .scoped
                scheduleMacSignInHold(hold, after: hold.transitionTimeRemaining)
            }
            macSignInHold = hold
        }
    }

    fileprivate func parkMacSignIn(_ signIn: MacSignIn, hostAccepted: Bool = false) -> MacSignInHold? {
        let offer = signIn.offer
        guard macSignIn === signIn, macSignInHold == nil, signIn.mayHandoff, isCurrentMacSignInOwner(offer),
              let list = rawMacSignInList(for: offer), list.mayAwaitHandoff(offer.scope),
              hostAccepted || list.offer != offer.scope else { return nil }
        let hold = MacSignInHold(offer: offer, phase: .awaitingHandoff)
        macSignInHold = hold
        closeMacSignIn(tellHost: false, for: signIn)
        scheduleMacSignInHold(hold, after: 5)
        return hold
    }

    private func isCurrentMacSignInOwner(_ offer: MacSignInOffer) -> Bool {
        connected && connection === offer.owner && offer.owner.state == .ready && sceneInFront && trustsMacSignIn(offer)
    }

    private func acceptMacSignInHandoff(_ pending: MacSignInHold) {
        guard isCurrentMacSignInOwner(pending.offer),
              ProcessInfo.processInfo.systemUptime < pending.transitionDeadline,
              let list = rawMacSignInList(for: pending.offer), pending.permits(list) else {
            endMacSignInHold(); return
        }
        var hold = pending
        hold.phase = hold.sawScopedList ? .scoped : .awaitingScopedList
        macSignInHold = hold
        renewMacSignInHold(hold)
    }

    private func renewMacSignInHold(_ hold: MacSignInHold) {
        guard hold.phase != .awaitingHandoff, isCurrentMacSignInOwner(hold.offer), sendMacSignInRenew(hold) else {
            endMacSignInHold(); return
        }
        let delay = hold.phase == .scoped ? 5 : hold.transitionTimeRemaining
        scheduleMacSignInHold(hold, after: delay)
    }

    private func scheduleMacSignInHold(_ expected: MacSignInHold, after delay: TimeInterval) {
        macSignInHoldTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let hold = self.macSignInHold, hold.id == expected.id, hold.phase == expected.phase else { return }
            if hold.phase == .scoped { self.renewMacSignInHold(hold) }
            else { self.endMacSignInHold() }
        }
        macSignInHoldTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func endMacSignInHold(tellHost: Bool = true) {
        macSignInHoldTimer?.cancel()
        macSignInHoldTimer = nil
        guard let hold = macSignInHold else { return }
        macSignInHold = nil
        if tellHost { MacSignIn.release(hold.offer) }
    }
}

extension ScreenSignIn.Reason {
    func macSignInMessage(interactive: Bool) -> String {
        switch self {
        case .unavailable: return "Screen Sharing sign-in is unavailable. Unlock this Mac in person."
        case .busy: return "Another device is signing in to this Mac."
        case .timeout: return "Mac sign-in timed out."
        case .denied: return "Screen Sharing couldn’t complete sign-in."
        case .closed:
            return interactive ? "The Mac Lock Screen session ended."
                : "Sign-in ended. This Mac is still locked."
        case .locked:
            return interactive ? "This Mac is still locked. Try again or unlock it in person."
                : "Apple accepted your password. Unlock your Mac at its Lock Screen to continue."
        }
    }
}

/// A single explicit attempt. WebKit owns the form and password. Swift forwards bounded transport
/// frames and the optional account name. All access is on the main thread.
final class MacSignIn: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    static let pageURL = Bundle.main.url(forResource: "index", withExtension: "html")
    private static let handler = "appshareSignIn"
    private static let maxBase64 = ((ScreenSignIn.maxData + 2) / 3) * 4
    private static let maxPendingInteractions = 64
    private enum Phase { case loading, opening, applyingAccount, relaying, closed }

    let offer: MacSignInOffer
    private let page: URL
    private weak var client: StreamClient?
    private(set) var webView: WKWebView?
    @Published private(set) var pageCanCancel = false
    private var didRequestPage = false
    private var phase = Phase.loading
    private var awaitingAck = false
    private var delivering = false
    private var pendingInbound: ScreenSignIn.Frame?
    private var hasPicture = false
    private var pendingInteractions = 0
    private var deadline: DispatchWorkItem?

    var mayHandoff: Bool { offer.scope.handoff && phase == .relaying && hasPicture }

    private final class MessageReceiver: NSObject, WKScriptMessageHandler {
        weak var signIn: MacSignIn?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            signIn?.receiveScriptMessage(message)
        }
    }

    init(offer: MacSignInOffer, page: URL, client: StreamClient) {
        self.offer = offer
        self.page = page
        self.client = client
        super.init()

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.dataDetectorTypes = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let receiver = MessageReceiver()
        receiver.signIn = self
        configuration.userContentController.add(receiver, name: Self.handler)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isInspectable = false
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.navigationDelegate = self
        view.uiDelegate = self
        webView = view
    }

    func start() {
        let work = DispatchWorkItem { [weak self] in
            self?.fail(.timeout)
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
        webView?.loadFileURL(page, allowingReadAccessTo: page)
    }

    static func message(_ frame: ScreenSignIn.Frame) -> Data {
        StreamMessage(kind: .screenSignIn, timestamp: Date().timeIntervalSince1970,
                      isKeyframe: false, payload: frame.encoded()).serialized()
    }

    static func release(_ offer: MacSignInOffer) {
        guard offer.scope.handoff, offer.owner.state == .ready else { return }
        let frame = ScreenSignIn.Frame(op: .release, token: offer.scope.token)
        offer.owner.send(content: message(frame), completion: .contentProcessed { _ in })
    }

    func finish(_ reason: ScreenSignIn.Reason, tellHost: Bool) {
        let wasOpen = phase != .loading && phase != .closed
        phase = .closed
        pendingInbound = nil
        hasPicture = false
        deadline?.cancel()
        deadline = nil
        if wasOpen, tellHost, offer.owner.state == .ready {
            // A close belongs only to the socket that opened this relay, even if that socket just
            // ceased to be current. Never hold it for a route move or attach it to a replacement.
            if offer.scope.handoff {
                Self.release(offer)
            } else {
                let frame = ScreenSignIn.Frame(op: .close, token: offer.scope.token)
                offer.owner.send(content: Self.message(frame), completion: .contentProcessed { _ in })
            }
        }
        guard let view = webView else { return }
        webView = nil
        view.isHidden = true
        view.endEditing(true)
        view.removeFromSuperview()
        view.configuration.userContentController.removeScriptMessageHandler(forName: Self.handler)
        view.stopLoading()
        Task { @MainActor [weak view] in
            guard let view else { return }
            _ = try? await view.callAsyncJavaScript("window.AppShareSignInClosed?.(code)",
                                                   arguments: ["code": reason.rawValue], in: nil, contentWorld: .page)
            // Drop even the blanked document from the ephemeral view, if SwiftUI still retains it.
            view.navigationDelegate = nil
            view.loadHTMLString("", baseURL: nil)
        }
    }

    func receive(_ frame: ScreenSignIn.Frame) {
        guard phase == .opening || phase == .applyingAccount || phase == .relaying else { return }
        switch frame.op {
        case .ready:
            guard phase == .opening else { fail(.denied); return }
            let interactive = offer.scope.interactive
            guard !interactive || frame.accountName != nil else { fail(.denied); return }
            if let name = frame.accountName {
                phase = .applyingAccount
                invoke("if (window.AppShareSignInAccount(name, interactive) !== true) throw new Error()",
                       arguments: ["name": name, "interactive": interactive]) { [weak self] in
                    guard let self else { return }
                    self.phase = .relaying
                    if let pending = self.pendingInbound {
                        self.pendingInbound = nil
                        self.deliver(pending)
                    }
                }
            } else {
                phase = .relaying
            }
        case .data, .picture:
            guard frame.op != .picture || offer.scope.interactive,
                  !delivering, pendingInbound == nil else { fail(.denied); return }
            switch phase {
            case .applyingAccount where frame.op == .data: pendingInbound = frame
            case .relaying: deliver(frame)
            default: fail(.denied)
            }
        case .ack:
            guard phase == .relaying, awaitingAck else { fail(.denied); return }
            awaitingAck = false
            invoke("window.AppShareSignInSent()")
        case .close:
            client?.closeMacSignIn(offer.scope.interactive ? nil : .closed, tellHost: false, for: self)
        case .error:
            client?.closeMacSignIn(frame.reason ?? .denied, tellHost: false, for: self)
        case .open, .interaction, .handoff, .release, .renew:
            fail(.denied)
        }
    }

    private func deliver(_ frame: ScreenSignIn.Frame) {
        delivering = true
        let picture = frame.op == .picture
        let javascript = picture
            ? "if ((await window.AppShareSignInPicture(chunk)) !== true) throw new Error()"
            : "window.AppShareSignInReceive(chunk)"
        invoke(javascript, arguments: ["chunk": frame.body.base64EncodedString()]) { [weak self] in
            guard let self else { return }
            self.delivering = false
            if picture { self.hasPicture = true }
            self.send(.ack)
        }
    }

    private func invoke(_ javascript: String, arguments: [String: Any] = [:], done: (() -> Void)? = nil) {
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.webView === webView,
                  self.client?.canUseMacSignIn(self.offer) == true else { return }
            do {
                _ = try await webView.callAsyncJavaScript(javascript, arguments: arguments, in: nil, contentWorld: .page)
                if self.webView === webView { done?() }
            } catch {
                if self.webView === webView { self.fail(.closed) }
            }
        }
    }

    @discardableResult
    private func send(_ op: ScreenSignIn.Op, body: Data = Data()) -> Bool {
        guard let client, client.sendMacSignIn(op, body: body, for: self) else {
            if client?.parkMacSignIn(self) == nil { fail(.closed) }
            return false
        }
        return true
    }

    private func fail(_ reason: ScreenSignIn.Reason) { client?.closeMacSignIn(reason, for: self) }

    private func receiveScriptMessage(_ message: WKScriptMessage) {
        guard phase != .closed, let webView, message.webView === webView, message.name == Self.handler,
              message.frameInfo.isMainFrame, message.frameInfo.request.url == page, didRequestPage,
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            guard phase == .loading else { fail(.denied); return }
            pageCanCancel = true
            let mode: Data = offer.scope.handoff ? Data([2]) : offer.scope.interactive ? Data([1]) : Data()
            if send(.open, body: mode) { phase = .opening }
        case "send":
            guard phase == .relaying, !awaitingAck, let base64 = body["data"] as? String,
                  base64.utf8.count <= Self.maxBase64, let data = Data(base64Encoded: base64),
                  (1...ScreenSignIn.maxData).contains(data.count) else { fail(.denied); return }
            awaitingAck = true
            send(.data, body: data)
        case "input":
            guard phase == .relaying, offer.scope.interactive else { fail(.denied); return }
            guard hasPicture else { return }
            guard let base64 = body["data"] as? String, base64.utf8.count <= 12,
                  let data = Data(base64Encoded: base64), pendingInteractions < Self.maxPendingInteractions,
                  let client else { fail(.denied); return }
            pendingInteractions += 1
            guard client.sendMacSignIn(.interaction, body: data, for: self, processed: { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.phase != .closed else { return }
                    self.pendingInteractions -= 1
                    if error != nil { self.fail(.closed) }
                }
            }) else {
                if client.parkMacSignIn(self) == nil { fail(.closed) }
                return
            }
        case "close":
            client?.closeMacSignIn(for: self)
        case "error":
            let code = body["code"] as? String
            fail(code == "authenticationFailed" ? .denied : .unavailable)
        default: fail(.denied)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard phase == .loading, !didRequestPage, action.targetFrame?.isMainFrame == true,
              action.navigationType == .other, action.request.url == page, !action.shouldPerformDownload else {
            decisionHandler(.cancel)
            return
        }
        didRequestPage = true
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let bundled = phase == .loading && didRequestPage && response.isForMainFrame &&
            response.response.url == page && response.canShowMIMEType
        decisionHandler(bundled ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if phase == .loading { fail(.unavailable) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if phase == .loading { fail(.unavailable) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(.closed) }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }
}

struct MacSignInScreen: View {
    @ObservedObject var signIn: MacSignIn
    let cancel: () -> Void
    @Environment(\.duoEnvironment) private var duoEnvironment

    var body: some View {
        GeometryReader { geometry in
            let posture = DuoPosture.read(geometry, duoEnvironment)
            let page = posture.info(in: geometry.size).band == nil
                ? CGRect(origin: .zero, size: geometry.size) : posture.overlayPage(in: geometry.size)
            VStack(spacing: 0) {
                if !signIn.pageCanCancel {
                    HStack {
                        Spacer()
                        // Tertiary (C1): the sign-in page's own submit is the view's one primary.
                        Button("Cancel", action: cancel)
                            .buttonStyle(AppShareButtonStyle(.tertiary))
                            .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                    }
                    .padding(.horizontal, AppShareDesign.Space.lg)
                }
                MacSignInWebView(signIn: signIn)
            }
            .frame(width: page.width, height: page.height)
            .clipped()
            .position(x: page.midX, y: page.midY)
        }
        .background(Color(hex: AppShareDesign.Bg.canvas).ignoresSafeArea())
        .privacySensitive()
    }
}

private struct MacSignInWebView: UIViewRepresentable {
    let signIn: MacSignIn

    func makeUIView(context: Context) -> UIView { signIn.webView ?? UIView() }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
