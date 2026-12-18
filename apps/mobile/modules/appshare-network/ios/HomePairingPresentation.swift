import AVFoundation
import ExpoModulesCore
import SwiftUI
import VisionKit

struct HomeRequest {
    let tag: Int
    let id, mount: String
    let copy: [String: String]
    let lifetime = LANRouteLifetime()

    static var available: Bool {
        // The typed code needs no camera, so a device whose camera cannot see the
        // Mac's screen can still pair. Scan asks for the camera when it starts.
        guard HomePolicy.enabled, HomePolicy.eligible,
              let local = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String,
              !local.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let services = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        else { return false }
        return services.contains(where: LANBrowseSeam.isOurServiceType)
    }

    init?(_ raw: [String: Any]) {
        func token(_ value: String) -> Bool {
            (1...96).contains(value.utf8.count) && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
        guard Set(raw.keys).isSubset(of: ["anchorTag", "mountToken", "requestId", "copy"]),
              let tag = AppSharePairingOptions.parse(raw)?.anchorTag,
              let id = raw["requestId"] as? String, token(id),
              let mount = raw["mountToken"] as? String, token(mount),
              let copy = raw["copy"] as? [String: String],
              Set(copy.keys) == ["choose", "unverified", "scan", "cancel", "permission",
                                 "compare", "accept", "decline", "waiting", "discovering", "unconfirmed",
                                 "code", "codeSubmit"],
              copy.values.allSatisfy({ $0.utf16.count <= 256 &&
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil })
        else { return nil }
        self.tag = tag
        self.id = id
        self.mount = mount
        self.copy = copy
    }
}

final class HomeRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var request: HomeRequest?
    private var ended = false
    private var cancelled = Set<String>()

    func admit(_ value: HomeRequest) -> Bool {
        lock.withLock {
            guard !ended, request == nil, !cancelled.contains(value.id) else { return false }
            request = value
            return true
        }
    }

    func cancel(_ id: String? = nil, end: Bool = false) {
        let value = lock.withLock { () -> HomeRequest? in
            if end { ended = true }
            if let id {
                guard id.utf8.count <= 96 else { return nil }
                cancelled.insert(id)
                guard request?.id == id else { return nil }
            }
            return request
        }
        value?.lifetime.revoke()
    }

    func release(_ value: HomeRequest) {
        lock.withLock {
            if request?.lifetime === value.lifetime { request = nil }
        }
    }
}

@MainActor
final class HomePresentation: NSObject, ObservableObject {
    enum Phase {
        case choosing, permission, scanning, checking, comparing(UUID, [String]), waiting, ended
    }
    @Published private(set) var phase = Phase.choosing
    @Published private(set) var choices = [LANEnrollmentLease]()
    @Published private(set) var selected: LANEnrollmentLease?
    /// The 6 digits typed on the chooser, kept across discovery updates.
    @Published var typedCode = ""
    private let request: HomeRequest
    private weak var window: UIWindow?
    private weak var scene: UIWindowScene?
    private weak var anchor: AppSharePairingAnchorView?
    private let registered: @MainActor () -> Bool
    private let resolve: ([String: String]) -> Void
    private var controller: UIHostingController<HomeSheet>?
    private var browser: LANBrowseSource?
    private var exchange: HomeExchange?
    private var unwatchLease: (@Sendable () -> Void)?
    private var watchdog: Task<Void, Never>?
    private var granted = false
    private var ended = false
    private var scanningStarted = false
    private var votedYes = false
    private let expires = ContinuousClock.now.advanced(by: .seconds(120))

    init(request: HomeRequest, anchor: AppSharePairingAnchorView, window: UIWindow, scene: UIWindowScene,
         registered: @escaping @MainActor () -> Bool, resolve: @escaping ([String: String]) -> Void) {
        self.request = request
        self.anchor = anchor
        self.window = window
        self.scene = scene
        self.registered = registered
        self.resolve = resolve
    }

    func text(_ key: String) -> String { request.copy[key] ?? "" }

    /// The camera TCC alert is presented on this host, so it is a cover that
    /// belongs to the request: while it is up the sheet is not detached.
    /// `inactive()` already keeps the presentation for this phase; the
    /// attachment checks must agree or the watchdog cancels underneath it.
    private var requestingPermission: Bool {
        if case .permission = phase { return true }
        return false
    }

    private var attached: Bool {
        guard !ended, request.lifetime.isCurrent, let window, !window.isHidden, let scene,
              window.windowScene === scene, let anchor, anchor.window === window, registered(),
              PairingAnchorMount.token(of: anchor) == request.mount, let controller,
              controller.viewIfLoaded?.window === window, controller.presentingViewController != nil,
              !controller.isBeingDismissed,
              controller.presentedViewController == nil || requestingPermission else { return false }
        return selected?.isCurrent != false
    }

    private var active: Bool {
        attached && scene?.activationState == .foregroundActive &&
        (scanningStarted || ContinuousClock.now < expires)
    }

    func present(from presenter: UIViewController) {
        let host = UIHostingController(rootView: HomeSheet(model: self))
        controller = host
        host.modalPresentationStyle = .formSheet
        host.isModalInPresentation = true
        guard request.lifetime.observe({ [weak self] in
            DispatchQueue.main.async { self?.cancel() }
        }) != nil else { return cancel() }
        let center = NotificationCenter.default
        for name in [UIScene.didDisconnectNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(lost), name: name, object: scene)
        }
        center.addObserver(self, selector: #selector(inactive), name: UIScene.willDeactivateNotification, object: scene)
        center.addObserver(self, selector: #selector(resumePermission), name: UIScene.didActivateNotification, object: scene)
        anchor?.homeDetached = { [weak self] in self?.cancel() }
        presenter.present(host, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] in
            guard let self, self.active else { self?.cancel(); return }
            self.browse()
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, !self.ended else { return }
                if self.controller?.isBeingPresented == true && ContinuousClock.now < self.expires { continue }
                guard self.attached else { self.cancel(); return }
                // The permission alert can still be dismissing when activation
                // arrives; retry the transition once it is gone.
                if case .permission = self.phase, self.granted { self.resumePermission() }
                if !self.scanningStarted && ContinuousClock.now >= self.expires {
                    self.fail(self.choices.isEmpty ? "none" : "expired")
                    return
                }
            }
        }
    }

    private func browse() {
        guard browser == nil, active else { return }
        let source = LANBrowseSource { [weak self] rows, error in
            DispatchQueue.main.async {
                guard let self, !self.ended else { return }
                if let error { self.fail(error); return }
                if let selected = self.selected, !rows.contains(where: { $0 === selected }) {
                    self.fail("route-lost")
                    return
                }
                self.choices = rows
            }
        }
        browser = source
        source.start()
    }

    func select(_ lease: LANEnrollmentLease) {
        guard case .choosing = phase, active, choices.contains(where: { $0 === lease }),
              lease.isCurrent else { return }
        unwatchLease?()
        selected = lease
        unwatchLease = lease.observeRevocation { [weak self, weak lease] in
            DispatchQueue.main.async {
                guard let self, self.selected === lease else { return }
                self.fail("route-lost")
            }
        }
        if unwatchLease == nil { fail("route-lost") }
    }

    func submitCode() {
        guard case .choosing = phase, active, selected != nil,
              typedCode.count == 6, typedCode.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return }
        startCode(typedCode)
    }

    /// The typed code: the chosen Mac, then the code, then the comparison.
    private func startCode(_ code: String) {
        guard case .choosing = phase, active, let selected else { return }
        phase = .checking
        scanningStarted = true
        let exchange = HomeExchange(lifetime: request.lifetime, lease: selected, prompt: { [weak self] event in
            guard let self, self.active else { self?.cancel(); return }
            switch event {
            case let .compare(id, digits): self.phase = .comparing(id, digits)
            case .waiting: self.phase = .waiting
            case .clear: self.phase = .checking
            }
        }, completion: { [weak self] reply in self?.finish(reply) })
        self.exchange = exchange
        exchange.start(code: code)
    }

    func scan() {
        guard case .choosing = phase, active, selected != nil else { return }
        guard DataScannerViewController.isSupported else { return fail("camera-unavailable") }
        phase = .permission
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: granted = true; resumePermission()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, case .permission = self.phase, self.attached else { return }
                    guard allowed else { self.fail("camera-denied"); return }
                    self.granted = true
                    self.resumePermission()
                }
            }
        case .restricted: fail("camera-restricted")
        default: fail("camera-denied")
        }
    }

    @objc private func resumePermission() {
        guard case .permission = phase, granted, active,
              controller?.presentedViewController == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              DataScannerViewController.isAvailable else { return fail("camera-unavailable") }
        phase = .scanning
    }

    var canScan: Bool {
        guard case .scanning = phase else { return false }
        return active && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    func payload(_ text: String) {
        guard case .scanning = phase, active, let selected else { return }
        phase = .checking
        scanningStarted = true
        guard text.utf8.count <= 2048 else { return fail("wrong-code") }
        let exchange = HomeExchange(lifetime: request.lifetime, lease: selected, prompt: { [weak self] event in
            guard let self, self.active else { self?.cancel(); return }
            switch event {
            case let .compare(id, digits): self.phase = .comparing(id, digits)
            case .waiting: self.phase = .waiting
            case .clear: self.phase = .checking
            }
        }, completion: { [weak self] reply in self?.finish(reply) })
        self.exchange = exchange
        exchange.start(qr: Data(text.utf8))
    }

    func answer(_ prompt: UUID, match: Bool) {
        guard active, case .comparing(let id, _) = phase, id == prompt else { return }
        votedYes = match
        phase = .waiting
        exchange?.enqueue(.answer(prompt: id, match: match))
    }

    @objc private func inactive() {
        if case .permission = phase { return }
        lost()
    }

    @objc private func lost() {
        controller?.viewIfLoaded?.isHidden = true
        cancel()
    }

    func cancel() { finish(["status": "cancelled"]) }
    func fail(_ code: String) { finish(["status": "failed", "code": code]) }

    private func finish(_ result: [String: String]) {
        guard !ended else { return }
        let saved = result["status"] == "saved"
        let uncertain = votedYes && !saved
        let valid = !saved || active
        ended = true
        phase = .ended
        if !saved { request.lifetime.revoke() }
        exchange?.enqueue(.cancel)
        exchange = nil
        anchor?.homeDetached = nil
        unwatchLease?()
        watchdog?.cancel()
        browser?.stop()
        browser = nil
        choices = []
        selected = nil
        NotificationCenter.default.removeObserver(self)
        let host = controller
        controller = nil
        let done = { [self] in
            guard PairingPresentationSlot.shared.home === self else { return }
            PairingPresentationSlot.shared.home = nil
            let stillOwned = registered() && anchor?.window === window && scene?.activationState == .foregroundActive
            let confirmed = valid && stillOwned && request.lifetime.isCurrent
            request.lifetime.revoke()
            resolve(uncertain || (saved && !confirmed) ? ["status": "failed", "code": "unconfirmed"] : result)
            if stillOwned { UIAccessibility.post(notification: .screenChanged, argument: anchor) }
        }
        guard let host, host.presentingViewController != nil, scene?.activationState != .unattached
        else { return done() }
        host.dismiss(animated: false, completion: done)
    }
}

private struct HomeSheet: View {
    @ObservedObject var model: HomePresentation

    /// "123456" as "123 456"; any other length shows as it came.
    static func grouped(_ digits: [String]) -> String {
        let all = digits.joined()
        guard all.count == 6 else { return digits.joined(separator: " ") }
        return String(all.prefix(3)) + " " + String(all.suffix(3))
    }

    private var code: Binding<String> {
        Binding(get: { model.typedCode }, set: {
            model.typedCode = String($0.filter { $0.isASCII && $0.isNumber }.prefix(6))
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.phase {
                    case .choosing:
                        Text(model.text("choose")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        if model.choices.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                ProgressView()
                                Text(model.text("discovering"))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(minHeight: 44, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                        ForEach(model.choices) { choice in
                            Button { model.select(choice) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: HomePolicy.clean(choice.hit.serviceName))
                                        Text(model.text("unverified")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if model.selected === choice { Image(systemName: "checkmark") }
                                }.frame(minHeight: 48).contentShape(Rectangle())
                            }.accessibilityAddTraits(model.selected === choice ? .isSelected : [])
                            Divider()
                        }
                        if model.selected != nil {
                            Text(model.text("permission")).foregroundStyle(.secondary)
                            Button(action: model.scan) {
                                Text(model.text("scan")).frame(maxWidth: .infinity, minHeight: 48)
                            }.buttonStyle(.borderedProminent)
                            HStack(spacing: 12) {
                                TextField(model.text("code"), text: code)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityLabel(model.text("code"))
                                    .frame(minHeight: 44)
                                Button(action: model.submitCode) {
                                    Text(model.text("codeSubmit"))
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.typedCode.count != 6)
                            }
                        }
                    case .permission: Text(model.text("permission"))
                    case .scanning:
                        Text(model.text("scan")).font(.headline)
                        ScannerRepresentable(presentation: 1, onPayload: { _, text in model.payload(text) },
                            onStartError: { _, _ in model.fail("camera-unavailable") }, allowed: { model.canScan })
                            .frame(minHeight: 280).clipShape(RoundedRectangle(cornerRadius: 12))
                    case .checking: Text(model.text("waiting"))
                    case .comparing(let id, let digits):
                        Text(model.text("compare")).font(.headline)
                        // Large, in two runs of three like the Mac's window, so the
                        // person can compare at arm's length.
                        Text(verbatim: HomeSheet.grouped(digits))
                            .font(.system(size: 48, weight: .bold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityLabel(digits.joined().map(String.init).joined(separator: ", "))
                        Button { model.answer(id, match: true) } label: {
                            Text(model.text("accept")).frame(maxWidth: .infinity, minHeight: 48)
                        }.buttonStyle(.bordered)
                        Button(role: .destructive) { model.answer(id, match: false) } label: {
                            Text(model.text("decline")).frame(maxWidth: .infinity, minHeight: 48)
                        }.buttonStyle(.bordered)
                    case .waiting: Text(model.text("waiting")).font(.headline)
                    case .ended: EmptyView()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Divider()
            Button(role: .cancel, action: model.cancel) {
                Text(model.text("cancel")).frame(maxWidth: .infinity, minHeight: 48)
            }.padding(.horizontal)
        }.background(Color(uiColor: .systemBackground)).privacySensitive()
    }
}

extension AppShareNetworkModule {
    func presentHome(_ input: [String: Any], promise: Promise) {
        guard HomeRequest.available, let request = HomeRequest(input) else {
            promise.resolve(["status": "failed", "code": "unavailable"])
            return
        }
        guard homeRequests.admit(request) else {
            promise.resolve(["status": "failed", "code": "busy"])
            return
        }
        DispatchQueue.main.async { [weak self, homeRequests] in
            let resolve: ([String: String]) -> Void = { result in
                homeRequests.release(request)
                promise.resolve(result)
            }
            let slot = PairingPresentationSlot.shared
            guard slot.activePairing == nil, slot.home == nil else {
                return resolve(["status": "failed", "code": "busy"])
            }
            guard let self, self.ownsPairingPresentation(), request.lifetime.isCurrent,
                  let context = self.appContext,
                  let anchor = context.findView(withTag: request.tag, ofType: AppSharePairingAnchorView.self),
                  PairingAnchorMount.token(of: anchor) == request.mount,
                  let window = anchor.window, !window.isHidden, let scene = window.windowScene,
                  scene.activationState == .foregroundActive,
                  let initial = anchor.owningViewController ?? window.rootViewController,
                  let presenter = PairingAnchorResolver.presenter(from: initial, in: window)
            else { return resolve(["status": "cancelled"]) }
            let model = HomePresentation(request: request, anchor: anchor, window: window, scene: scene,
                registered: { [weak context, weak anchor] in
                    guard let anchor, PairingAnchorMount.token(of: anchor) == request.mount else { return false }
                    return context?.findView(withTag: request.tag, ofType: AppSharePairingAnchorView.self) === anchor
                }, resolve: resolve)
            slot.home = model
            model.present(from: presenter)
        }
    }
}
