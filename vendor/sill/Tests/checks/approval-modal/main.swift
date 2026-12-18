import Foundation

// The sudo approval overlay during a session (issue 167). Reads StreamScreen.swift and
// ApprovalSheet.swift as source text: the session overlay is modal for VoiceOver and hides the
// stream underneath until Approve or Use Mac Password, the escape gesture and Esc decline, focus
// starts on the "Approve sudo" heading, and closing the overlay returns VoiceOver to the session.
// The modal trait stays on StreamScreen's overlay, not ApprovalSheet, so the Mac list's system
// sheet is unchanged.

var checks = 0
var failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if ok {
        print("ok   \(what())")
    } else {
        failures += 1
        print("FAIL (line \(line)): \(what())")
    }
}

let root = "iOSClient"
let stream = try String(contentsOfFile: "\(root)/StreamScreen.swift", encoding: .utf8)
let approval = try String(contentsOfFile: "\(root)/ApprovalSheet.swift", encoding: .utf8)

let overlay = stream.components(separatedBy: "if client.approvalPresenterCount > 0, let request = client.phoneApproval {").last?
    .components(separatedBy: ".onChange(of: outsideDockTaps)").first ?? ""

check(overlay.contains("ApprovalSheet(comparison:")
      && overlay.contains(".padding(AppShareDesign.Space.lg)")
      && overlay.contains(".approvalPage()"),
      "the session approval keeps the sheet on its Duo page")
check(overlay.contains("Color.black.opacity(0.45).ignoresSafeArea()")
      && overlay.contains(".accessibilityHidden(true)"),
      "the session approval dims out of VoiceOver's tree")
check(overlay.contains(".accessibilityElement(children: .contain)")
      && overlay.contains(".accessibilityAddTraits(.isModal)"),
      "the session approval is a VoiceOver modal container like PairingOverlay")
check(overlay.contains(".accessibilityAction(.escape) { client.declinePhone(request) }"),
      "the VoiceOver escape gesture declines Approve sudo")
check(overlay.contains(".background(EscapeKey(action: { client.declinePhone(request) }))"),
      "hardware Esc declines Approve sudo")
check(overlay.contains("onApprove: { client.approvePhone(request) }")
      && overlay.contains("onDecline: { client.declinePhone(request) }"),
      "the two sheet choices still approve and decline")

check(stream.contains("private var approvalShown: Bool { client.approvalPresenterCount > 0 && client.phoneApproval != nil }"),
      "StreamScreen tracks when the approval overlay covers the session")
check(stream.contains("streamBody\n            .accessibilityHidden(while: approvalShown)"),
      "the stream underneath is hidden from VoiceOver while approval shows")
check(stream.contains(".accessibilityHidden(while: settingsOpen || client.macTerminal != nil || tourOwnsInput || approvalShown)"),
      "the session layout stays hidden from VoiceOver under approval too")

let closeBlock = stream.components(separatedBy: ".onChange(of: approvalShown)").last?
    .components(separatedBy: "if client.approvalPresenterCount > 0").first ?? ""
check(closeBlock.contains("if wasShown, !shown { AccessibilityNotification.ScreenChanged().post() }"),
      "closing approval returns VoiceOver to the session")

let titleBlock = approval.components(separatedBy: "Text(\"Approve sudo\")").last?
    .components(separatedBy: "Text(comparison)").first ?? ""
check(approval.contains("@AccessibilityFocusState private var titleFocused: Bool")
      && titleBlock.contains(".accessibilityAddTraits(.isHeader)")
      && titleBlock.contains(".accessibilityFocused($titleFocused)"),
      "VoiceOver focus starts on the Approve sudo heading")
check(approval.contains(".onAppear { titleFocused = true }"),
      "the approval sheet asks for title focus when it appears")
check(!approval.contains("accessibilityAddTraits(.isModal)"),
      "the shared ApprovalSheet adds no modal trait, leaving the Mac list's system sheet as it is")

print("\(checks) checks, \(failures) failed")
if failures != 0 { exit(1) }
