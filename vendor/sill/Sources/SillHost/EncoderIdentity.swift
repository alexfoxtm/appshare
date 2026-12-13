import Foundation

/// What VideoToolbox measured about a session, never what was requested: a hardware request is not
/// a promise, and VideoToolbox can quietly hand back a software one (Saffsanity/sill#278). Shared
/// by the host and CaptureProbe (a symlink, as VirtualDisplayProbe shares VirtualDisplay.swift).
enum EncoderIdentity: Equatable {
    case hardware
    case software
    /// The session did not say: unknown stays unknown, never software.
    case unknown

    init(_ accelerated: Bool?) {
        switch accelerated {
        case true?: self = .hardware
        case false?: self = .software
        case nil: self = .unknown
        }
    }

    /// The word a line or the menu uses for it.
    var label: String {
        switch self {
        case .hardware: return "hardware"
        case .software: return "software"
        case .unknown: return "unknown"
        }
    }

    /// Whether a session that exists proves the hardware takes this size. A measured software
    /// session does not, whatever was required; an unknown identity keeps the session's answer.
    func takesHardware(created: Bool) -> Bool {
        created && self != .software
    }
}
