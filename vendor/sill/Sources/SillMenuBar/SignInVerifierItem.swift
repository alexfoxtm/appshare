import Foundation
import Observation
import ServiceManagement
import SignInVerifierCore

/// The sign-in verifier daemon (SignInVerifierContract), through SMAppService.daemon: set up and disabled only by the
/// user, approved only by macOS in System Settings › General › Login Items & Extensions. The system's status is the
/// truth and nothing is stored here. Only the genuine copy in /Applications offers it: the daemon accepts no other.
@MainActor @Observable
final class SignInVerifierItem {
    private(set) var status: SMAppService.Status = .notRegistered
    /// The last register or unregister error, shown inline.
    private(set) var error: String?
    let available = Bundle.main.executableURL?.resolvingSymlinksInPath().path == SignInVerifierContract.hostExecutable

    private var service: SMAppService { SMAppService.daemon(plistName: SignInVerifierContract.plistName) }

    var isOn: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    init() { refresh() }

    func refresh() {
        guard available else { return }
        let now = service.status
        if now != status { status = now }
    }

    func set(_ on: Bool) {
        guard available else { return }
        error = nil
        if on {
            var failure: Error?
            do { try service.register() } catch { failure = error }
            refresh()
            // register() can throw a generic error at the normal approval stage (Apple DTS, developer forums thread
            // 802443): waiting for approval is not a failure, so only the native approval instruction shows.
            if let failure, !needsApproval {
                self.error = failure.localizedDescription
                print("The screen sign-in verifier could not be set up: \(failure.localizedDescription)")
            }
            if needsApproval { SMAppService.openSystemSettingsLoginItems() }
        } else {
            let service = service
            Task { @MainActor in
                do {
                    try await service.unregister()
                } catch {
                    self.error = error.localizedDescription
                    print("The screen sign-in verifier could not be disabled: \(error.localizedDescription)")
                }
                self.refresh()
            }
        }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
