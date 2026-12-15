import Foundation
import StreamProtocol

/// What a scoped share's viewer is told about the settings it may change (kind 16): one approved
/// window, so the Mac's virtual display switch is not offered (a device cannot move it there:
/// `StreamCoordinator.setTarget` drops it), and the microphone only with the publication's grant.
/// The rest is the ordinary state: the quality, the running stream, the link, the away pair.
///
/// Pure: Foundation and StreamProtocol, checked with the host's settings check
/// (Tests/checks/away-quality).
enum ScopedSettings {
    /// `state` as the scoped viewer reads it. `virtualDisplay` is the Mac's running switch, which
    /// the target may carry forced off; `microphoneGranted` is the publication's.
    static func state(_ state: HostSettingsState, virtualDisplay: Bool, microphoneGranted: Bool) -> HostSettingsState {
        var s = state
        s.virtualDisplayAvailable = false
        s.virtualDisplayNote = nil
        s.settings.virtualDisplay = virtualDisplay
        if !microphoneGranted { s.microphone = nil }
        return s
    }
}
