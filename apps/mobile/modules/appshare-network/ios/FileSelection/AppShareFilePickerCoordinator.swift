import UIKit
import UniformTypeIdentifiers

// Adapted from AppShare's Apache-2.0 Sill sources (iOSClient/AppleFileReceiveViews.swift,
// AppleFileSender.swift). See apps/mobile/modules/appshare-network/README.md for the
// upstream notice.

/// Opaque reference to the one held send source. Only the id and generic metadata cross
/// the coordinator boundary; the URL and digest stay inside AppShareFileSource.
struct AppShareFileSourceHandle: Equatable {
    let id: UUID
    let metadata: AppShareFileMetadata
}

/// The only values the coordinator reports to a caller.
enum AppShareFileOutcome: Equatable {
    case selected(AppShareFileSourceHandle)
    case saved
    case cancelled
    case refused(AppShareFileResultCode)
}

/// A file the receive layer already verified. `url` stays native; only `name` and
/// `byteCount` are ever reported.
struct AppShareVerifiedFile {
    let url: URL
    let name: String
    let byteCount: UInt64
}

/// Presents exactly one system picker for one owner token and reports only generic
/// metadata or a safe code. Main-thread only, like every UIKit presentation here.
final class AppShareFilePickerCoordinator: NSObject {
    typealias Completion = (AppShareFileOutcome) -> Void

    private struct Active {
        let session: AppShareFileSession
        let completion: Completion
        let picker: UIDocumentPickerViewController
        let export: AppShareVerifiedFile?
    }

    private var active: Active?
    private var held: (owner: UUID, source: AppShareFileSource)?
    private var observers: [NSObjectProtocol] = []
    private let copyQueue = DispatchQueue(label: "dev.appshare.file-selection", qos: .utility)

    override init() {
        super.init()
        // A backgrounded, locked or protected-data-lost app keeps no live handoff.
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification,
                     UIScene.didEnterBackgroundNotification,
                     UIApplication.protectedDataWillBecomeUnavailableNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.ownerLost()
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        active?.session.cancel()
        held?.source.release()
    }

    /// False when another owner's picker is outstanding or a source is still held; the
    /// completion settles with `busy` and no UI is presented.
    @discardableResult
    func beginSendSource(owner: UUID, from presenter: UIViewController,
                         completion: @escaping Completion) -> Bool {
        precondition(Thread.isMainThread)
        guard active == nil, held == nil else {
            completion(.refused(.busy))
            return false
        }
        guard Self.canPresent(from: presenter) else {
            completion(.refused(.notCurrent))
            return false
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        active = Active(session: AppShareFileSession(owner: owner), completion: completion,
                        picker: picker, export: nil)
        return present(picker, from: presenter)
    }

    /// Presents the Files save sheet for an already verified receive. The source URL is
    /// read by the picker only; the destination URL the user picks is never read,
    /// reported or deleted here.
    @discardableResult
    func beginExport(_ file: AppShareVerifiedFile, owner: UUID, from presenter: UIViewController,
                     completion: @escaping Completion) -> Bool {
        precondition(Thread.isMainThread)
        guard active == nil, held == nil else {
            completion(.refused(.busy))
            return false
        }
        guard file.url.isFileURL else {
            completion(.refused(.notFileURL))
            return false
        }
        guard Self.canPresent(from: presenter) else {
            completion(.refused(.notCurrent))
            return false
        }
        switch AppShareFileSelectionPolicy.decideExport(
            owner: owner, currentOwner: owner, name: file.name, byteCount: file.byteCount) {
        case .refuse(let code):
            completion(.refused(code))
            return false
        case .accept:
            break
        }
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = self
        active = Active(session: AppShareFileSession(owner: owner), completion: completion,
                        picker: picker, export: file)
        return present(picker, from: presenter)
    }

    /// Retires exactly this owner: an outstanding picker is dismissed, a held source is
    /// released, and a late callback is ignored rather than delivered.
    func cancel(owner: UUID) {
        precondition(Thread.isMainThread)
        if let held, held.owner == owner {
            self.held = nil
            held.source.release()
        }
        guard let current = active, current.session.owner == owner else { return }
        current.session.cancel()
        active = nil
        current.picker.dismiss(animated: true)
        current.completion(.cancelled)
    }

    /// Releases the held source exactly once. A stale id or owner owns nothing.
    func releaseSource(_ handle: AppShareFileSourceHandle, owner: UUID) {
        precondition(Thread.isMainThread)
        guard let held, held.owner == owner, held.source.id == handle.id else { return }
        self.held = nil
        held.source.release()
    }

    private static var isForeground: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    private static func canPresent(from presenter: UIViewController) -> Bool {
        isForeground && presenter.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
            && presenter.presentedViewController == nil && !presenter.isBeingDismissed
            && !presenter.isBeingPresented
    }

    private func present(_ picker: UIDocumentPickerViewController, from presenter: UIViewController) -> Bool {
        presenter.present(picker, animated: true) { [weak self, weak picker] in
            guard let self, let picker, self.active?.picker === picker else { return }
            picker.presentationController?.delegate = self
        }
        guard let current = active, current.picker === picker else { return false }
        guard picker.presentingViewController != nil else {
            current.session.cancel()
            finish(.refused(.notCurrent))
            return false
        }
        picker.presentationController?.delegate = self
        return true
    }

    /// Background, lock or protected-data loss retires the one live owner: the picker is
    /// dismissed without animation, an in-flight copy stops at its next check and a
    /// staged source is discarded.
    private func ownerLost() {
        precondition(Thread.isMainThread)
        let current = active
        active = nil
        current?.session.cancel()
        current?.picker.dismiss(animated: false)
        if let held {
            self.held = nil
            held.source.release()
        }
        current?.completion(.cancelled)
    }

    private func finish(_ outcome: AppShareFileOutcome) {
        guard let current = active else { return }
        active = nil
        current.completion(outcome)
    }

    private func stage(_ url: URL, name: String, session: AppShareFileSession) {
        copyQueue.async { [weak self] in
            let result = AppShareFileStager.stage(
                from: url, approvedName: name,
                maximumBytes: AppShareFileSelectionPolicy.maximumSendBytes,
                isCancelled: { session.isCancelled })
            DispatchQueue.main.async { [weak self] in
                self?.staged(result, session: session)
            }
        }
    }

    private func staged(_ result: Result<AppShareFileSource, AppShareFileSource.Failure>,
                        session: AppShareFileSession) {
        precondition(Thread.isMainThread)
        guard !session.isCancelled, let current = active, current.session === session else {
            if case .success(let source) = result { source.release() }
            return
        }
        guard Self.isForeground else {
            if case .success(let source) = result { source.release() }
            ownerLost()
            return
        }
        switch result {
        case .success(let source):
            held = (session.owner, source)
            finish(.selected(AppShareFileSourceHandle(id: source.id, metadata: source.metadata)))
        case .failure(let failure):
            finish(.refused(Self.code(failure)))
        }
    }

    private static func code(_ failure: AppShareFileSource.Failure) -> AppShareFileResultCode {
        switch failure {
        case .unreadable: return .unreadable
        case .notRegularFile: return .notRegularFile
        case .tooLarge: return .tooLarge
        case .changedDuringRead: return .unreadable
        case .cancelled: return .notCurrent
        case .storage: return .unreadable
        }
    }

    private static func candidate(for url: URL) -> AppShareFileCandidate {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        let byteCount = values?.fileSize.map { UInt64(max(0, $0)) }
        return AppShareFileCandidate(
            isFileURL: url.isFileURL,
            isDirectory: values?.isDirectory ?? url.hasDirectoryPath,
            isRegularFile: values?.isRegularFile ?? false,
            name: url.lastPathComponent,
            byteCount: byteCount)
    }
}

extension AppShareFilePickerCoordinator: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let current = active, current.picker === controller,
              current.session.consume(current.session.owner) else {
            // A stale picker owns nothing. Its URLs may be an export destination, an
            // already staged source or another process's inbox copy: never delete them.
            return
        }
        guard Self.isForeground else { ownerLost(); return }
        if current.export != nil {
            // The returned URLs are the user's destinations. They are never read,
            // reported or deleted; only the fact that Files took the copy is reported.
            finish(urls.count == 1 ? .saved : .cancelled)
            return
        }
        guard urls.count == 1, let url = urls.first else {
            finish(.refused(urls.isEmpty ? .empty : .multiple))
            return
        }
        let candidate = Self.candidate(for: url)
        switch AppShareFileSelectionPolicy.decideSendSource(
            owner: current.session.owner, currentOwner: current.session.owner, candidates: [candidate]) {
        case .refuse(let code):
            finish(.refused(code))
        case .accept(let metadata):
            stage(url, name: metadata.name, session: current.session)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let current = active, current.picker === controller,
              current.session.consume(current.session.owner) else { return }
        finish(.cancelled)
    }
}

extension AppShareFilePickerCoordinator: UIAdaptivePresentationControllerDelegate {
    /// A picker the user swiped away never calls its delegate, so retire it here. Only
    /// the live session is consumed; a pick already staging is left alone.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        precondition(Thread.isMainThread)
        guard let current = active,
              current.picker.presentationController === presentationController,
              current.session.consume(current.session.owner) else { return }
        finish(.cancelled)
    }
}
