import Foundation
import ScreenCaptureKit

/// One bounded, public ScreenCaptureKit query: does macOS list windows to this process now?
/// `SCShareableContent` only, never a stream or a pixel, and never longer than `timeout` (a late
/// answer is dropped). The outcome feeds CaptureAccessGate.
enum CaptureAccessProbe {
    /// The pure file spells the domain and code out; they must be the framework's own.
    static let constantsMatch = CaptureProbeOutcome.streamErrorDomain == SCStreamErrorDomain
        && CaptureProbeOutcome.userDeclinedCode == SCStreamError.Code.userDeclined.rawValue

    static func isRefusal(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue
    }

    nonisolated static func run(timeout: TimeInterval) async -> CaptureProbeOutcome {
        if WindowCatalog.screenless { return .failed(code: 0) }   // TEST ONLY: ScreenCaptureKit never asked
        final class Once: @unchecked Sendable {
            private let lock = NSLock(); private var done = false
            func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
        }
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<CaptureProbeOutcome, Never>) in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
                guard once.first() else { return }
                let ns = error.map { $0 as NSError }
                c.resume(returning: CaptureProbeOutcome.classify(windowCount: content?.windows.count,
                                                                 errorDomain: ns?.domain, errorCode: ns?.code))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.first() { c.resume(returning: .timedOut) }
            }
        }
    }
}
