import Foundation

/// What a connection may use on this Mac. Pairing is the only permission (issue #488): a device
/// on the Mac's trust list gets every feature, and a connection that is not paired gets none.
///
/// The Mac's old per-feature switches (Allow Terminal on paired devices, Use device microphones,
/// Allow sending files to this Mac) and per-device grants are gone. The pairing check, the
/// lock-screen refusal (`LockPolicy`) and macOS's own permission prompts (Screen Recording,
/// Accessibility, the microphone) stay: this decides only what pairing itself allows.
enum DeviceAccess {
    /// The features a device can use. The check walks every case, so a feature added here is
    /// covered by "a paired device passes, an unpaired one fails" at once.
    enum Feature: String, CaseIterable, Sendable {
        /// Watching and controlling this Mac's windows or display.
        case mirror
        /// One shared window, picked on either side.
        case shareOneWindow
        /// A shell on this Mac.
        case terminal
        /// A file from the device, saved on this Mac (Send Files).
        case fileReceive
        /// A file from this Mac, sent to the device.
        case fileSend
        /// The device's microphone as this Mac's input.
        case microphone
        /// Pointer, keyboard and text input.
        case input
    }

    /// The one rule: paired, every feature; anything else, none of them.
    static func allows(_ feature: Feature, paired: Bool) -> Bool { paired }
}
