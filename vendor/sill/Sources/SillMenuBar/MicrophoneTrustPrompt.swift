import AppKit
import Foundation

/// The Mac's one question before a paired phone becomes its microphone: one prompt for one pairing.
///
/// The phone has already paired and armed its microphone. The first arm from a pairing with no grant
/// (`MicrophoneGrant.Trust.needsTrust`) may be answered with `microphone.needs-trust` once, and this
/// is the question the Mac asks for it. Allow runs `save` once, and `save` persists the grant
/// (`MicrophoneGrant.allow`): the answer is taken only when it succeeded. Don't Allow runs nothing:
/// no grant is saved and the phone stays paired. A prompt asks once: a second Allow changes nothing,
/// and a later arm reads the saved grant instead of asking again.
///
/// It is a Mac control, not a Settings row: no Settings switch hands a phone's microphone to the
/// Mac. A caller presents `alert` from an AppKit action (the modal-loop rule, AppDelegate) and
/// applies the buttons' response itself; `present()` does both for a caller already in one.
package final class MicrophoneTrustPrompt {
    /// What the person chose.
    package enum Answer: Equatable {
        case allow
        case refuse
    }

    /// The phone, as the person knows it: its cleaned display name ("iPad"), never a serial.
    package let phone: String
    /// The pairing identity the answer is for (PairedDevice.fingerprint).
    package let fingerprint: String

    /// Persists an Allow: nil when it did, otherwise why not. The app wires it to
    /// MicrophoneGrant.allow, so the grant is in the trust list before the prompt closes.
    private let save: () -> String?

    /// The answer taken; nil while the question is still open.
    package private(set) var answer: Answer?

    package init(phone: String, fingerprint: String, save: @escaping () -> String?) {
        self.phone = phone
        self.fingerprint = fingerprint
        self.save = save
    }

    /// Whether this pairing's question is settled: a caller presents nothing more for it.
    package var isAnswered: Bool { answer != nil }

    /// The question as the Mac shows it. Don't Allow is the Return default, so a stray key never
    /// hands over the microphone.
    @MainActor
    package var alert: NSAlert {
        let alert = NSAlert()
        alert.messageText = "Allow this Mac to use \(phone)’s microphone?"
        alert.informativeText = Self.explanation(phone: phone)
        let allow = alert.addButton(withTitle: "Allow")
        let refuse = alert.addButton(withTitle: "Don’t Allow")
        allow.keyEquivalent = ""
        refuse.keyEquivalent = "\r"
        return alert
    }

    /// Allow: runs `save` once. Nil when the grant is saved; otherwise the reason, nothing changed,
    /// and the question stays open so a caller can try again.
    @discardableResult
    package func allow() -> String? {
        guard answer == nil else { return nil }
        guard let problem = save() else {
            answer = .allow
            return nil
        }
        return problem
    }

    /// Don't Allow: saves nothing and leaves the pairing as it was, still paired and still untrusted,
    /// so the next arm asks once more.
    package func refuse() {
        guard answer == nil else { return }
        answer = .refuse
    }

    /// Presents the question and applies the answer: the answer, or nil if a failed save kept it
    /// open (the reason is shown in the alert). Runs a modal loop, so call it only from an AppKit
    /// action (the modal-loop rule, AppDelegate), never from a Task.
    ///
    /// The arm arrives from the phone while AppShare is in the background. Without activating
    /// first the alert is visible but never key, so its buttons and Return do nothing; and plain
    /// activate() is refused when no one has touched this app, so the ignoring form is the one
    /// that brings the question forward (MirrorAudioPrompt shows the same way).
    @MainActor
    @discardableResult
    package func present() -> Answer? {
        guard answer == nil else { return answer }
        let question = alert
        NSApp.activate(ignoringOtherApps: true)
        while true {
            guard question.runModal() == .alertFirstButtonReturn else {
                refuse()
                return answer
            }
            if let problem = allow() {
                question.informativeText = Self.explanation(phone: phone) + "\n\n" + problem
                continue
            }
            return answer
        }
    }

    private static func explanation(phone: String) -> String {
        "\(phone) sends what its microphone hears to this Mac while it is connected. AppShare asks once for this phone."
    }
}
