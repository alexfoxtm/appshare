import AppKit
import Foundation

// One main case and one failure case for Send File's outcome in the native menu: the row each
// phase shows (StatusItemController.swift, MenuBuilder), what can be done with it, and that a
// dismissal can only clear the exact finished result it was built for. MenuEntry and MenuBuilder,
// IncomingFileSummary and DiscoveryStatus, FileTransferStatus, shortName and statusLineHelp are
// extracted verbatim by extract.py; the types below stand in for the rest of their modules,
// shaped as far as the extracted code reads them.

enum AppModel { static let displayName = "AppShare" }

struct StatusPresentation: Equatable {
    struct Attention: Equatable {
        enum Action: Equatable {
            case none, allowScreenRecording, allowAccessibility
            case showRemoteAccess, showDevices, showConnection
            case pairingRequest(name: String, showing: Bool)
        }
        var title: String
        var subtitle: String
        var action: Action = .none
    }
    struct Row: Equatable {
        var id: String
        var symbol: String
        var title: String
        var detail: String?
    }
    struct Session: Equatable {
        var title: String
        var detail: String
    }
    var header: String
    var subtitle: String?
    var advertisedName: String?
    var attention: [Attention] = []
    var session: Session?
    var source: Row?
    var devices: [Row] = []
    var moreDevices = 0
    var away = false
    var virtualDisplayNote: String?
    /// The host's captureStartFailure, read by the extracted status card.
    var captureStartNote: String?
    var remoteAccessNote: String?
    var canPair = false
    var isStatusLine = false
}

struct PermissionState: Equatable {
    var screenRecording: Bool
    var accessibility: Bool
}

struct HostConfig: Equatable {
    var bitrate = 15_000_000
    var awayBitrate = 8_000_000
    var awayCaptureScale = 1.0
    var virtualDisplay = false
    var sendAudio = false
    var directWireless = false
}

enum QualityPreset: Int, CaseIterable {
    case standard = 8_000_000
    case high = 15_000_000
    var title: String { "\(rawValue)" }
    static func title(forBitrate bitrate: Int) -> String { "Custom (\(bitrate))" }
    static func shortTitle(bitrate: Int, captureScale: Double) -> String { "\(bitrate) · \(captureScale)" }
}

struct SillVersion: Equatable {}

enum UpdatePolicy {
    struct Offer: Equatable {
        var version: String
        var build: Int?
        var url: URL
    }
    static func menuTitle(_ offer: Offer) -> String { "Update to \(offer.version)" }
    static func menuSubtitle(running: SillVersion?) -> String? { nil }
}

enum UpdateInstallPolicy {
    enum Phase: Equatable { case idle }
    enum Refusal: Equatable {}
    struct MenuItem: Equatable {
        var title: String
        var subtitle: String?
        var opensSettings: Bool
    }
    static func menuItem(_ phase: Phase, offered: String, running: SillVersion?, available: Bool,
                         refusal: Refusal?, offeredBuild: Int?, runningBuild: Int?) -> MenuItem {
        .init(title: "Update", subtitle: nil, opensSettings: true)
    }
}

enum SettingsTab: Equatable { case general, connection, permissions, devices, display, remoteAccess }

enum PermissionStep: Equatable { case localNetwork }

final class StreamCoordinator {
    struct MirrorStopTarget: Equatable {}
    struct TerminalStopTarget: Equatable {}
}

// MARK: - Cases

var failures = 0
func check(_ passes: Bool, _ name: String) {
    if passes { print("ok \(name)") } else { failures += 1; print("FAIL \(name)") }
}

let config = HostConfig()
let login = LoginState(available: true, on: false, needsApproval: false, error: nil)
let allowed = PermissionState(screenRecording: true, accessibility: true)
let idle = StatusPresentation(header: "No Device Connected",
                              subtitle: "Open AppShare on your device to connect.",
                              advertisedName: "AppShare on Studio Mac")
let recipient = "iPad (iPad14,1)"

func menu(incoming: IncomingFileSummary? = nil) -> [MenuEntry] {
    MenuBuilder.entries(presentation: idle, config: config, login: login, permissions: allowed,
                        incoming: incoming)
}

func hasOutgoingDismiss(_ rows: [MenuEntry]) -> Bool {
    rows.contains { if case .dismissFileTransfer = $0.action { return true } else { return false } }
}

// main: one transfer through waiting → progress → verified, then the rows around it.
func mainCase() {
    let waiting = FileTransferStatus(phase: .waitingForAcceptance(
        fileName: "Design Review.pdf", recipientName: recipient, size: 5_920_002))
    let waitingRows = MenuBuilder.outgoingEntries(waiting, canSend: true, locked: false)
    check(waitingRows.first?.title == "Waiting for acceptance"
            && waitingRows.first?.subtitle == "Design Review.pdf · iPad"
            && waitingRows.first?.enabled == false,
          "main: waiting names the file and the device, and is not an action")
    check(waitingRows.contains { $0.action == .cancelFileTransfer(waiting.id) }
            && !waitingRows.contains { $0.action == .sendFile },
          "main: a running transfer offers its own Cancel, not Send File")

    let progress = FileTransferStatus(phase: .sending(
        fileName: "Design Review.pdf", recipientName: recipient, sentBytes: 42, totalBytes: 100))
    let progressRows = MenuBuilder.outgoingEntries(progress, canSend: true, locked: false)
    check(progressRows.first?.title == "Sending · 42%", "main: progress is the exact percentage")
    check(progressRows.contains { $0.action == .cancelFileTransfer(progress.id) },
          "main: progress keeps the same transfer's Cancel")

    let verifiedPhase = FileTransferStatus.Phase.completed(fileName: "Design Review.pdf",
                                                          recipientName: recipient)
    let verified = FileTransferStatus(phase: verifiedPhase)
    let verifiedRows = MenuBuilder.outgoingEntries(verified, canSend: true, locked: false)
    check(verifiedRows.first?.title == "Transfer verified", "main: a completed outgoing transfer says verified")
    check(!MenuBuilder.dump(verifiedRows).contains("Saved"), "main: an outgoing verification never says Saved")
    check(verifiedRows.contains { $0.action == .sendFile }, "main: Send File returns once the transfer ended")
    check(verifiedRows.contains { $0.action == .dismissFileTransfer(verified.id, verifiedPhase) },
          "main: Dismiss names the exact result it clears")
    check(MenuBuilder.canDismiss(verified.id, verifiedPhase, current: verified),
          "main: that result may be dismissed")

    // The same menu still holds an incoming saved file with its own Reveal and Dismiss.
    let token = UUID()
    let incoming = IncomingFileSummary(phase: .saved, token: token, name: "notes.txt",
                                       folder: "/Users/me/Downloads")
    let full = menu(incoming: incoming)
    check(full.contains { $0.title == "Saved notes.txt" }
            && full.contains { $0.action == .revealIncomingFile(token) }
            && full.contains { $0.action == .dismissIncomingFile(token) },
          "main: incoming Reveal and Dismiss keep their own token")
    check(MenuBuilder.dump(full, card: idle).contains("Saved notes.txt"),
          "main: the incoming row is in the menu text")
}

// failure: a locked Mac, a rejected transfer whose device left, and an old dismissal.
func failureCase() {
    // Locked: the outcome stays, the file's and the device's names go.
    let completed = FileTransferStatus(phase: .completed(fileName: "Secret Plans.pdf",
                                                        recipientName: "Aleksandr’s iPad"))
    let lockedText = MenuBuilder.dump(MenuBuilder.outgoingEntries(completed, canSend: true, locked: true))
    check(lockedText.contains("Transfer verified") && !lockedText.contains("Secret Plans")
            && !lockedText.contains("iPad"),
          "failure: a locked Mac shows the outcome without the file or device name")

    // The recipient rejects before sending, then disconnects: the reason stays, readable, and
    // dismissable.
    let declinedPhase = FileTransferStatus.Phase.failed(fileName: "Design Review.pdf",
                                                       message: "iPad declined the file.")
    let declined = FileTransferStatus(phase: declinedPhase)
    let declinedRows = MenuBuilder.outgoingEntries(declined, canSend: false, locked: false)
    check(declinedRows.contains {
        $0.title == "Couldn’t Send the File" && $0.subtitle == "iPad declined the file." && $0.attention
    }, "failure: a rejection's reason stays in the menu")
    check(!declinedRows.contains { $0.action == .sendFile },
          "failure: no Send File after the recipient disconnected")
    check(declinedRows.contains { $0.action == .dismissFileTransfer(declined.id, declinedPhase) },
          "failure: the failed result stays dismissable")

    // A dismissal built for that result never clears a newer transfer.
    let newID = UUID()
    let running = FileTransferStatus(phase: .sending(
        fileName: "New.pdf", recipientName: recipient, sentBytes: 1, totalBytes: 2), id: newID)
    check(!MenuBuilder.canDismiss(declined.id, declinedPhase, current: running),
          "failure: a running transfer is not dismissed by an old result")
    check(!MenuBuilder.canDismiss(declined.id, declinedPhase, current: FileTransferStatus(phase: .failed(
        fileName: "New.pdf", message: "Transfer timed out."), id: newID)),
          "failure: a newer failed transfer is not dismissed by an old result")

    // Two successive transfers of the same file to the same named device can show the exact
    // same phase: the identity, not the phase, tells their Dismiss and Cancel apart.
    let samePhase = FileTransferStatus.Phase.failed(fileName: "Design Review.pdf",
                                                   message: "iPad declined the file.")
    let first = FileTransferStatus(phase: samePhase, id: UUID())
    let second = FileTransferStatus(phase: samePhase, id: newID)
    check(second.phase == first.phase && second.id != first.id,
          "identity: the fixture is two transfers in one phase")
    check(MenuBuilder.outgoingEntries(second, canSend: false, locked: false).contains {
        $0.action == .dismissFileTransfer(second.id, samePhase)
    }, "identity: the new result's Dismiss carries its own identity")
    check(MenuBuilder.canDismiss(second.id, samePhase, current: second),
          "identity: the result Dismiss was built for clears")
    check(!MenuBuilder.canDismiss(first.id, samePhase, current: second),
          "identity: an old result never clears a new transfer with the same phase")
    check(MenuBuilder.canCancel(second.id, current: running),
          "identity: Cancel stops the transfer it was built for")
    check(!MenuBuilder.canCancel(first.id, current: running),
          "identity: an old Cancel never stops a newer transfer")
    check(!MenuBuilder.canDismiss(second.id, samePhase, current: FileTransferStatus(
        phase: .failed(fileName: "Design Review.pdf", message: "The device couldn’t save the file."),
        id: newID)),
          "identity: a result that changed under the same transfer is not cleared unseen")

    // Incoming rows keep their own actions beside the outgoing result.
    let incomingToken = UUID()
    let incoming = IncomingFileSummary(phase: .failed, token: incomingToken,
                                       message: "No space left on device.")
    let full = menu(incoming: incoming)
    check(full.contains { $0.action == .dismissIncomingFile(incomingToken) },
          "failure: incoming Dismiss still carries its own token")
    check(!hasOutgoingDismiss(full), "failure: an incoming result does not offer the outgoing dismissal")

    // The app's own handler and the coordinator hold these rules.
    let controller = (try? String(contentsOfFile: "Sources/SillMenuBar/StatusItemController.swift",
                                  encoding: .utf8)) ?? ""
    let sender = (try? String(contentsOfFile: "Sources/SillHost/FileTransferSender.swift",
                              encoding: .utf8)) ?? ""
    check(controller.contains("MenuBuilder.canDismiss(id, phase, current: current)"),
          "failure: the menu handler checks the result before dismissing")
    check(controller.contains("MenuBuilder.canCancel(id, current: current)"),
          "failure: the menu handler checks the transfer before cancelling")
    check(sender.contains("guard !status.isActive else { return }"),
          "failure: the coordinator refuses to dismiss a running transfer")
    check(sender.contains("if let id, id != status.id { return }"),
          "failure: the coordinator refuses an action for another transfer")
}

mainCase()
failureCase()
if failures > 0 { exit(1) }
print("file outcomes hold for the main path and the failure path")
