import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private final class CancelController: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private final class ProviderRequest { var progress: Progress? }
        private var requests: [UUID: ProviderRequest] = [:]

        /// Register before starting the load. A synchronous callback or Cancel may win
        /// the race with NSItemProvider returning its Progress.
        func loadProvider(_ start: (_ finished: @escaping () -> Void) -> Progress) {
            let request = ProviderRequest()
            let id = UUID()
            guard lock.withLock({
                guard !cancelled else { return false }
                requests[id] = request
                return true
            }) else { return }
            let progress = start { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.requests[id] = nil }
            }
            let cancelNow = lock.withLock {
                if cancelled { return true }
                requests[id]?.progress = progress
                return false
            }
            if cancelNow { progress.cancel() }
        }

        private var cancelSocket: (@Sendable () -> Void)?
        private var waiters: [DispatchSemaphore] = []

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func setSocketCancel(_ fn: (@Sendable () -> Void)?) {
            let runNow = lock.withLock { () -> (@Sendable () -> Void)? in
                if cancelled { return fn }
                cancelSocket = fn
                return nil
            }
            runNow?()
        }

        func registerWaiter(_ sem: DispatchSemaphore) -> Bool {
            lock.withLock {
                if cancelled { return false }
                waiters.append(sem)
                return true
            }
        }

        func unregisterWaiter(_ sem: DispatchSemaphore) {
            lock.withLock {
                waiters.removeAll { $0 === sem }
            }
        }

        @discardableResult
        func cancel() -> Bool {
            let pending = lock.withLock { () -> ((@Sendable () -> Void)?, [DispatchSemaphore], [Progress])? in
                guard !cancelled else { return nil }
                cancelled = true
                let s = cancelSocket
                cancelSocket = nil
                let w = waiters
                waiters = []
                let loads = requests.values.compactMap(\.progress)
                requests.removeAll()
                return (s, w, loads)
            }
            guard let (sock, sems, loads) = pending else { return false }
            loads.forEach { $0.cancel() }
            sock?()
            for s in sems { s.signal() }
            return true
        }
    }

    private final class OutcomeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: SharedInboxClient.SendOutcome = .unreachable
        func set(_ v: SharedInboxClient.SendOutcome) {
            lock.withLock { value = v }
        }
        func get() -> SharedInboxClient.SendOutcome {
            lock.withLock { value }
        }
    }

    private final class NameLedger: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = Set<String>()
        private var stagedBytes: UInt64 = 0

        func reserveBytes(_ size: UInt64) -> Bool {
            lock.withLock {
                guard size <= UploadNames.maxFileSize, size <= UploadNames.maxBatchSize - stagedBytes else { return false }
                stagedBytes += size
                return true
            }
        }

        func reservePNG(suggested: String?) -> String {
            let base = (suggested ?? "Screenshot").trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            let ext = base.pathExtension
            // Keep dotted screenshot timestamps, which are part of the stem.
            let hasExtension = !ext.isEmpty && ext.rangeOfCharacter(from: .letters) != nil
                && ext.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            let stem = hasExtension ? base.deletingPathExtension : base as String
            return reserveName((stem.isEmpty ? "Screenshot" : stem) + ".png")
        }

        func reserve(base: String, ext: String?) -> String {
            reserveName(SharedInbox.composeFilename(base: base, preferredExtension: ext))
        }

        private func reserveName(_ raw: String) -> String {
            let wanted = UploadNames.clean(raw)
            return lock.withLock {
                let unique = UploadNames.unique(wanted) { taken.contains($0.lowercased()) } ?? UUID().uuidString
                taken.insert(unique.lowercased())
                return unique
            }
        }
    }

    private static let fallbackSerializeQueue = DispatchQueue(label: "dev.appshare.share.fallback", qos: .userInitiated)
    private static let fallbackBytes = 32 * 1024 * 1024
    private static let fallbackTimeout: TimeInterval = 30
    private static let staleStagingAgeSeconds: Int64 = 600

    private let statusLabel = UILabel()
    private let detailLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let cancelButton = UIButton(type: .system)
    private let card = UIView()
    private let messageScroll = UIScrollView()
    private let messageStack = UIStackView()
    private var cardLeft: NSLayoutConstraint?
    private var cardTop: NSLayoutConstraint?
    private var cardWidth: NSLayoutConstraint?
    private var cardHeight: NSLayoutConstraint?

    private let handoffQueue = DispatchQueue(label: "dev.appshare.share.handoff", qos: .userInitiated)
    private let cancelState = CancelController()
    private let stagingLock = NSLock()
    private var stagingDir: URL?
    private let batchID = UUID().uuidString
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        beginShareFlow()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let cardLeft, let cardTop, let cardWidth, let cardHeight else { return }
        let gutter = CGFloat(AppShareDesign.Layout.gutter)
        let spacing = CGFloat(AppShareDesign.Space.lg)
        func closeMetrics(innerWidth: CGFloat) -> CGSize {
            let width = max(0, innerWidth)
            let fit = cancelButton.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return CGSize(
                width: min(fit.width, width),
                height: max(fit.height, CGFloat(AppShareDesign.MinTarget.ios)))
        }
        func messageHeight(innerWidth: CGFloat) -> CGFloat {
            let width = max(0, innerWidth)
            statusLabel.preferredMaxLayoutWidth = width
            detailLabel.preferredMaxLayoutWidth = width
            return messageStack.systemLayoutSizeFitting(
                CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
        }
        func place(message: CGFloat, width: CGFloat, closeSize: CGSize) -> DuoPosture.ShareCardBox {
            let desired = message + closeSize.height + spacing + 2 * gutter
            return DuoPosture.shareCardBox(
                bounds: view.bounds,
                top: view.safeAreaInsets.top,
                left: view.safeAreaInsets.left,
                bottom: view.safeAreaInsets.bottom,
                right: view.safeAreaInsets.right,
                division: shareDivision(),
                card: CGSize(width: width, height: desired),
                message: message, close: closeSize.height, closeWidth: closeSize.width,
                margin: gutter, padding: gutter, spacing: spacing)
        }
        let defaultInner = 340 - 2 * gutter
        var box = place(message: messageHeight(innerWidth: defaultInner), width: 340,
                        closeSize: closeMetrics(innerWidth: defaultInner))
        if box.frame.width + 0.5 < 340 {
            let inner = max(0, box.frame.width - 2 * gutter)
            box = place(message: messageHeight(innerWidth: inner), width: box.frame.width,
                        closeSize: closeMetrics(innerWidth: inner))
        }
        let x = box.frame.minX - view.bounds.minX
        let y = box.frame.minY - view.bounds.minY
        if abs(cardLeft.constant - x) > 0.5 { cardLeft.constant = x }
        if abs(cardTop.constant - y) > 0.5 { cardTop.constant = y }
        if abs(cardWidth.constant - box.frame.width) > 0.5 { cardWidth.constant = box.frame.width }
        if abs(cardHeight.constant - box.frame.height) > 0.5 { cardHeight.constant = box.frame.height }
    }

    /// Active fold only. Flat and every OS before the reserved-region API keep a nil division.
    private func shareDivision() -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return view.reservedRegions(kind: .division).first { $0.isActive }?.frame
    }

    private func setupUI() {
        typealias D = AppShareDesign
        func color(_ rgb: UInt32) -> UIColor {
            UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        view.backgroundColor = color(D.Bg.canvas)

        // C8 card at the file-card size (S12): bg.surface, radius.lg. It sits alone on the canvas, so no outline.
        card.backgroundColor = color(D.Bg.surface)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.cornerRadius = D.Radius.lg
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        view.addSubview(card)

        // C13 indeterminate: fg.secondary, not white.
        spinner.color = color(D.Fg.secondary)
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.text = "Sending to AppShare…"
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = color(D.Text.primary)
        statusLabel.textAlignment = .center

        detailLabel.text = "Preparing original files…"
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.textColor = color(D.Text.secondary)
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        detailLabel.adjustsFontForContentSizeCategory = true

        // C1 secondary, size md: bg.control fill, border.primary 1, text.primary label, bg.controlOpen
        // pressed, radius.sm. Disabled dims only the label.
        var config = UIButton.Configuration.plain()
        config.title = "Cancel"
        config.cornerStyle = .fixed
        config.background.cornerRadius = D.Radius.sm
        config.background.strokeColor = color(D.Border.primary)
        config.background.strokeWidth = D.Layout.hairline
        config.contentInsets = NSDirectionalEdgeInsets(
            top: D.Space.sm, leading: D.Component.Button.pad,
            bottom: D.Space.sm, trailing: D.Component.Button.pad)
        cancelButton.configuration = config
        cancelButton.configurationUpdateHandler = { button in
            guard var next = button.configuration else { return }
            let down = button.isHighlighted && button.isEnabled
            next.background.backgroundColor = color(down ? D.Bg.controlOpen : D.Bg.control)
            next.baseForegroundColor = color(button.isEnabled ? D.Text.primary : D.Text.disabled)
            button.configuration = next
        }
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let gutter = CGFloat(AppShareDesign.Layout.gutter)
        messageStack.axis = .vertical
        messageStack.alignment = .fill
        messageStack.spacing = AppShareDesign.Space.sm
        messageStack.translatesAutoresizingMaskIntoConstraints = false
        messageStack.addArrangedSubview(spinner)
        messageStack.addArrangedSubview(statusLabel)
        messageStack.addArrangedSubview(detailLabel)
        messageScroll.translatesAutoresizingMaskIntoConstraints = false
        messageScroll.addSubview(messageStack)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(messageScroll)
        card.addSubview(cancelButton)

        let left = card.leftAnchor.constraint(equalTo: view.leftAnchor)
        let top = card.topAnchor.constraint(equalTo: view.topAnchor)
        let width = card.widthAnchor.constraint(equalToConstant: 340)
        let height = card.heightAnchor.constraint(equalToConstant: 160)
        cardLeft = left
        cardTop = top
        cardWidth = width
        cardHeight = height
        NSLayoutConstraint.activate([
            left, top, width, height,
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: CGFloat(AppShareDesign.MinTarget.ios)),
            cancelButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            cancelButton.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: gutter),
            cancelButton.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -gutter),
            cancelButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -gutter),

            messageScroll.topAnchor.constraint(equalTo: card.topAnchor, constant: gutter),
            messageScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: gutter),
            messageScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -gutter),
            messageScroll.bottomAnchor.constraint(equalTo: cancelButton.topAnchor, constant: -CGFloat(AppShareDesign.Space.lg)),

            messageStack.topAnchor.constraint(equalTo: messageScroll.contentLayoutGuide.topAnchor),
            messageStack.bottomAnchor.constraint(equalTo: messageScroll.contentLayoutGuide.bottomAnchor),
            messageStack.leadingAnchor.constraint(equalTo: messageScroll.contentLayoutGuide.leadingAnchor),
            messageStack.trailingAnchor.constraint(equalTo: messageScroll.contentLayoutGuide.trailingAnchor),
            messageStack.widthAnchor.constraint(equalTo: messageScroll.frameLayoutGuide.widthAnchor),
        ])
    }

    @objc private func cancelTapped() {
        cancelState.cancel()
        cleanupStaging()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func cleanupStaging() {
        let dir = stagingLock.withLock { () -> URL? in
            let d = stagingDir
            stagingDir = nil
            return d
        }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Sweeps leftover `AppShareShare-<epoch>-<uuid>` directories older than 10 minutes by parsing `<epoch>`
    /// directly from the directory name (avoiding filesystem creation-timestamp APIs that require a
    /// `FileTimestamp` privacy manifest declaration).
    private static func sweepStaleStagingFolders() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else { return }
        let nowEpoch = Int64(Date().timeIntervalSince1970)
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("AppShareShare-") else { continue }
            let parts = name.split(separator: "-", maxSplits: 2)
            if parts.count == 3, let created = Int64(parts[1]) {
                if created >= 0, created < nowEpoch - staleStagingAgeSeconds {
                    try? fm.removeItem(at: entry)
                }
            }
        }
    }

    private func showErrorUI(message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cleanupStaging()
            self.spinner.stopAnimating()
            self.statusLabel.text = "Couldn’t Share to AppShare"
            self.detailLabel.text = message
            var cfg = self.cancelButton.configuration
            cfg?.title = "Close"
            self.cancelButton.configuration = cfg
            self.view.setNeedsLayout()
        }
    }

    private func fail(message: String) {
        guard !cancelState.isCancelled else { return }
        showErrorUI(message: message)
    }

    private func beginShareFlow() {
        Self.sweepStaleStagingFolders()
        let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = extensionItems.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            fail(message: "Nothing to share was found.")
            return
        }
        guard providers.count <= UploadNames.maxFiles else {
            fail(message: "That’s more than \(UploadNames.maxFiles) files. Share fewer at a time.")
            return
        }

        let fm = FileManager.default
        let epoch = Int64(Date().timeIntervalSince1970)
        let dir = fm.temporaryDirectory.appendingPathComponent("AppShareShare-\(epoch)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            fail(message: "Couldn’t prepare temporary storage.")
            return
        }
        stagingLock.withLock { stagingDir = dir }
        detailLabel.text = providers.count == 1 ? "Preparing 1 item…" : "Preparing \(providers.count) items…"
        view.setNeedsLayout()

        stageAllProviders(providers, into: dir) { [weak self] result in
            guard let self, !self.cancelState.isCancelled else { return }
            switch result {
            case .failure(let err):
                self.fail(message: err.message)
            case .success(let staged):
                self.detailLabel.text = "Handing off to AppShare…"
                self.view.setNeedsLayout()
                self.handoffToHostApp(staged)
            }
        }
    }

    private struct StageError: Error {
        let message: String
    }

    private func stageAllProviders(_ providers: [NSItemProvider], into dir: URL,
                                   done: @escaping (Result<[SharedInboxClient.StagedFile], StageError>) -> Void) {
        let lock = NSLock()
        var slots = [SharedInboxClient.StagedFile?](repeating: nil, count: providers.count)
        let names = NameLedger()
        var firstError: String?
        var nextIndex = 0
        var active = 0
        var finishedAll = false
        let maxConcurrent = 4
        let cancelState = self.cancelState

        func launchMore() {
            while true {
                lock.lock()
                if finishedAll || cancelState.isCancelled {
                    lock.unlock()
                    return
                }
                if firstError != nil || nextIndex >= providers.count {
                    if active == 0 {
                        finishedAll = true
                        let err = firstError
                        let collected = slots.compactMap { $0 }
                        lock.unlock()
                        DispatchQueue.main.async {
                            if let err {
                                done(.failure(StageError(message: err)))
                            } else if collected.isEmpty {
                                done(.failure(StageError(message: "AppShare couldn’t read the shared item.")))
                            } else {
                                done(.success(collected))
                            }
                        }
                    } else {
                        lock.unlock()
                    }
                    return
                }
                if active >= maxConcurrent {
                    lock.unlock()
                    return
                }
                let idx = nextIndex
                nextIndex += 1
                active += 1
                lock.unlock()

                Self.stageOne(provider: providers[idx], index: idx, into: dir, names: names, cancel: cancelState,
                              timedOut: { [weak self] in
                                  self?.showErrorUI(message: "The shared item took too long to prepare. Try sharing again.")
                              }) { res in
                    lock.lock()
                    active -= 1
                    switch res {
                    case .success(let file):
                        slots[idx] = file
                    case .failure(let err):
                        if firstError == nil { firstError = err.message }
                    }
                    let shouldRefill = !finishedAll && active < maxConcurrent
                    lock.unlock()
                    if shouldRefill { launchMore() }
                }
            }
        }

        launchMore()
    }

    private func attemptSend(_ staged: [SharedInboxClient.StagedFile], to endpoint: SharedInbox.EndpointInfo) -> SharedInboxClient.SendOutcome {
        let sem = DispatchSemaphore(value: 0)
        guard cancelState.registerWaiter(sem) else { return .unreachable }
        defer { cancelState.unregisterWaiter(sem) }
        let box = OutcomeBox()
        let cancelConn = SharedInboxClient.sendBatch(staged, batchID: batchID, to: endpoint, queue: handoffQueue) { outcome in
            box.set(outcome)
            sem.signal()
        }
        cancelState.setSocketCancel(cancelConn)
        sem.wait()
        cancelState.setSocketCancel(nil)
        return cancelState.isCancelled ? .unreachable : box.get()
    }

    private func handoffToHostApp(_ staged: [SharedInboxClient.StagedFile]) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "AppShare share handoff") { [weak self] expired in
            guard let self else { return }
            if expired {
                guard self.cancelState.cancel() else { return }
                self.showErrorUI(message: "iOS paused the share before it finished. Try sharing while AppShare is open.")
                return
            }
            guard !self.cancelState.isCancelled else { return }

            guard let endpoint = SharedInbox.loadEndpoint() else {
                self.fail(message: "Open AppShare first (or keep AppShare in Split View or Picture in Picture), then share again.")
                return
            }

            switch self.attemptSend(staged, to: endpoint) {
            case .received:
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.cancelState.isCancelled else { return }
                    self.cleanupStaging()
                    self.extensionContext?.completeRequest(returningItems: nil)
                }
            case .rejected:
                self.fail(message: "Connect AppShare to your paired Mac. In AppShare Settings on the Mac, open Devices and allow this device to send files. Update older Macs first.")
            case .unreachable:
                self.fail(message: "Open AppShare first (or keep AppShare in Split View or Picture in Picture), then share again.")
            }
        }
    }

    private static func preferredType(for provider: NSItemProvider) -> String? {
        let ids = provider.registeredTypeIdentifiers.filter { id in
            guard let ut = UTType(id) else { return false }
            if ut.conforms(to: .livePhoto) || ut.conforms(to: .directory) || ut.conforms(to: .folder) || ut.conforms(to: .package) {
                return false
            }
            if ut.conforms(to: .url) && !ut.conforms(to: .fileURL) {
                return false
            }
            return true
        }
        if let media = ids.first(where: { id in
            guard let ut = UTType(id) else { return false }
            return ut.conforms(to: .movie) || ut.conforms(to: .image) || ut.conforms(to: .pdf) || ut.conforms(to: .audio)
        }) {
            return media
        }
        if let data = ids.first(where: { id in
            guard let ut = UTType(id) else { return false }
            return ut.conforms(to: .data) && !ut.conforms(to: .url)
        }) {
            return data
        }
        return ids.first(where: { id in
            guard let ut = UTType(id) else { return false }
            return ut.conforms(to: .fileURL) || (ut.conforms(to: .item) && !ut.conforms(to: .url))
        })
    }

    private static func isDirectoryOrPackage(_ url: URL) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return vals?.isDirectory == true || vals?.isPackage == true
    }

    private static func copyFile(_ url: URL, to dest: URL, budget: NameLedger, cancelled: () -> Bool,
                                 limit: UInt64 = UploadNames.maxFileSize) -> UInt64? {
        guard !cancelled(), url.isFileURL, !isDirectoryOrPackage(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let size = try? input.seekToEnd(), size <= limit, budget.reserveBytes(size),
              (try? input.seek(toOffset: 0)) != nil else { return nil }
        let out = open(dest.path, O_EXCL | O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard out >= 0 else { return nil }
        let output = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        do {
            var left = size
            while left > 0 {
                guard !cancelled(), let data = try input.read(upToCount: Int(min(left, 65536))),
                      !data.isEmpty, !cancelled() else { return nil }
                try output.write(contentsOf: data)
                left -= UInt64(data.count)
            }
            guard !cancelled(), try input.read(upToCount: 1)?.isEmpty != false else { return nil }
            try output.close()
            return size
        } catch { return nil }
    }

    private final class PNGOutput {
        let file: FileHandle
        let budget: NameLedger
        var count: UInt64 = 0
        let cancel: CancelController
        init(_ file: FileHandle, _ budget: NameLedger, _ cancel: CancelController) {
            self.file = file
            self.budget = budget
            self.cancel = cancel
        }
        func append(_ bytes: UnsafeRawPointer, count length: Int) -> Int {
            guard !cancel.isCancelled, UInt64(length) <= UploadNames.maxFileSize - count, budget.reserveBytes(UInt64(length)) else { return 0 }
            do {
                var offset = 0
                while offset < length {
                    guard !cancel.isCancelled else { return 0 }
                    let size = min(65536, length - offset)
                    let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes + offset), count: size, deallocator: .none)
                    try file.write(contentsOf: slice)
                    offset += size
                }
                count += UInt64(length)
                return length
            } catch { return 0 }
        }
    }

    private static func writeImageDirectToPNG(_ image: UIImage, to dest: URL, budget: NameLedger, cancel: CancelController) -> UInt64? {
        // Check the full-resolution backing before allocating a CI render or starting a PNG encoder.
        let extent = image.ciImage?.extent.size ?? image.size.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        guard !cancel.isCancelled, extent.width > 0, extent.height > 0,
              extent.width.rounded(.up) * extent.height.rounded(.up) <= CGFloat(fallbackBytes / 4) else { return nil }
        if let cg = image.cgImage {
            guard cg.height > 0, cg.bytesPerRow <= fallbackBytes / cg.height else { return nil }
        }
        let fd = open(dest.path, O_EXCL | O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        let output = PNGOutput(FileHandle(fileDescriptor: fd, closeOnDealloc: true), budget, cancel)
        return withExtendedLifetime(output) {
            var callbacks = CGDataConsumerCallbacks(putBytes: { context, bytes, length in
                guard let context else { return 0 }
                return Unmanaged<PNGOutput>.fromOpaque(context).takeUnretainedValue().append(bytes, count: length)
            }, releaseConsumer: nil)
            guard let cg = image.cgImage ?? image.ciImage.flatMap({ CIContext(options: nil).createCGImage($0, from: $0.extent) }),
                  let consumer = CGDataConsumer(info: Unmanaged.passUnretained(output).toOpaque(), cbks: &callbacks),
                  let destination = CGImageDestinationCreateWithDataConsumer(consumer, UTType.png.identifier as CFString, 1, nil) else { return nil }
            let props: [CFString: Any] = [kCGImagePropertyOrientation: cgImagePropertyOrientation(from: image.imageOrientation)]
            guard !cancel.isCancelled else { return nil }
            CGImageDestinationAddImage(destination, cg, props as CFDictionary)
            return !cancel.isCancelled && CGImageDestinationFinalize(destination) && !cancel.isCancelled ? output.count : nil
        }
    }

    private static func cgImagePropertyOrientation(from ui: UIImage.Orientation) -> UInt32 {
        switch ui {
        case .up: return 1
        case .down: return 3
        case .left: return 8
        case .right: return 6
        case .upMirrored: return 2
        case .downMirrored: return 4
        case .leftMirrored: return 5
        case .rightMirrored: return 7
        @unknown default: return 1
        }
    }

    private static func stagePNG(_ image: UIImage, suggested: String?, into dir: URL,
                                 names: NameLedger, cancel: CancelController) -> SharedInboxClient.StagedFile? {
        let name = names.reservePNG(suggested: suggested)
        let dest = dir.appendingPathComponent(name)
        guard let size = writeImageDirectToPNG(image, to: dest, budget: names, cancel: cancel) else {
            return nil
        }
        return .init(url: dest, name: name, size: size, type: UTType.png.identifier)
    }

    private static func stageOne(provider: NSItemProvider, index: Int, into dir: URL,
                                 names: NameLedger, cancel: CancelController, timedOut: @escaping () -> Void,
                                 done: @escaping (Result<SharedInboxClient.StagedFile, StageError>) -> Void) {
        let fallbackBase = "Shared \(index + 1)"
        let suggested = provider.suggestedName.flatMap { $0.isEmpty ? nil : $0 }
        guard let typeID = preferredType(for: provider) else {
            done(.failure(StageError(message: "Folders and web links aren’t sent as files.")))
            return
        }
        let type = UTType(typeID)
        let preferredExt = type?.preferredFilenameExtension

        func stageURL(_ url: URL, limit: UInt64 = UploadNames.maxFileSize) {
            guard !cancel.isCancelled else { return }
            guard url.isFileURL, !isDirectoryOrPackage(url) else {
                done(.failure(StageError(message: "AppShare sends files, not folders or web links.")))
                return
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let name = names.reserve(base: suggested ?? (stem.isEmpty ? fallbackBase : stem),
                                     ext: preferredExt ?? (url.pathExtension.isEmpty ? nil : url.pathExtension))
            let dest = dir.appendingPathComponent(name)
            if let size = copyFile(url, to: dest, budget: names, cancelled: { cancel.isCancelled }, limit: limit) {
                done(.success(.init(url: dest, name: name, size: size, type: typeID)))
            } else {
                try? FileManager.default.removeItem(at: dest)
                done(.failure(StageError(message: "The file could not be staged within the size limit.")))
            }
        }

        cancel.loadProvider { finish in
            provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, _ in
                defer { finish() }
                guard !cancel.isCancelled else { return }
                if let url { stageURL(url); return }
                if type?.conforms(to: .movie) == true {
                    done(.failure(StageError(message: "Couldn’t read video “\(suggested ?? fallbackBase)”.")))
                    return
                }
                fallbackSerializeQueue.async {
                    runFallback(cancel: cancel, timedOut: timedOut) { completed in
                        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier), provider.canLoadObject(ofClass: NSURL.self) {
                            return provider.loadObject(ofClass: NSURL.self) { object, _ in
                                defer { completed() }
                                guard !cancel.isCancelled else { return }
                                guard let url = object as? URL else {
                                    done(.failure(StageError(message: "Couldn’t read the shared file.")))
                                    return
                                }
                                let scoped = url.startAccessingSecurityScopedResource()
                                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                                stageURL(url)
                            }
                        }
                        if type?.conforms(to: .image) == true, provider.canLoadObject(ofClass: UIImage.self) {
                            return provider.loadObject(ofClass: UIImage.self) { object, _ in
                                defer { completed() }
                                guard !cancel.isCancelled else { return }
                                if let image = object as? UIImage,
                                   let file = stagePNG(image, suggested: suggested, into: dir, names: names, cancel: cancel) {
                                    done(.success(file))
                                } else {
                                    done(.failure(StageError(message: "Couldn’t save screenshot within the size limit.")))
                                }
                            }
                        }
                        // Request generic data as a file. Its length is checked before the
                        // first read; an arbitrary provider Data object never enters this process.
                        return provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, _ in
                            defer { completed() }
                            guard !cancel.isCancelled else { return }
                            if let url { stageURL(url, limit: UInt64(fallbackBytes)) }
                            else { done(.failure(StageError(message: "AppShare couldn’t load “\(suggested ?? fallbackBase)”."))) }
                        }
                    }
                }
            }
        }
    }

    /// Runs on the serial fallback queue only. Keep the slot until the provider callback
    /// finishes staging. A timeout ends this batch so a stalled provider cannot pile up images.
    private static func runFallback(cancel: CancelController, timedOut: () -> Void,
                                    timeout: TimeInterval = fallbackTimeout,
                                    start: (_ completed: @escaping () -> Void) -> Progress) {
        let sem = DispatchSemaphore(value: 0)
        guard cancel.registerWaiter(sem) else { return }
        defer { cancel.unregisterWaiter(sem) }
        cancel.loadProvider { finish in
            start { finish(); sem.signal() }
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut, cancel.cancel() {
            timedOut()
        }
    }
}
