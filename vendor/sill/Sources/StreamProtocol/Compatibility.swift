import Foundation

// Compatibility between builds of the Mac and the device (docs/update-notice-plan.md §3): the
// device's hello (kind 23), the versions both ends compare, and the wire's generation. The rules of
// HostSettings.swift apply to every payload here (JSON only; fields added later are optional; no
// enums on the wire; never rename or retype a field), with three more:
//
// • A device's first message on a session connection is its hello. A host never assumes one
//   arrives: older devices send none.
// • `Goodbye.reason` is always sent (Remote.swift). A new reason carries a `message` that a device
//   from 2026-09-25 on can show as it is, and `reconnect`.
// • A refusal is kind 22 "update" with `"reconnect":false`, and nothing is sent before it.
//
// Pure: Foundation only, so it is checked on its own with swiftc.

/// The wire's generation. 1: the 14-byte header, kinds 0–23, and any later kind an older peer can
/// skip (24, 25 and 27, the Mac's menus: MacMenu.swift; 26, the Mac's pointer: Pointer.swift; 28,
/// the trackpad gesture: Gesture.swift; 32, the clipboard: Clipboard.swift, sent only to a peer that
/// said it takes it; 43, the Mac's sound: Audio.swift, sent only to a device whose hello lists a
/// codec), and the JSON rules of HostSettings.swift, inside TLS 1.3 with both keys pinned at both
/// doors, whose session protocol is the ALPN `sill/1` (RemoteTLS.sessionALPN): the home door pairs
/// as the remote door does, as the first public builds ship it (docs/home-pairing-plan.md; the plain
/// home door is development builds' and the CLI's).
/// Raised only by a change an older peer cannot skip (a new transport, a kind or rule it cannot
/// skip); an additive change never raises it. When it rises, a later session ALPN (`sill/2`) goes
/// beside `sill/1` and `sill-pair/1`, which every host offers for good (RemoteTLS.serverALPNs), and
/// the host's device floor rises with it (DeviceGate, docs/update-notice-plan.md §4.6): a device
/// from the first public build speaks only `sill/1`, and hears kind 22 "update" only inside it, so a
/// host that no longer serves it still completes that handshake, reads its hello through the gate
/// and refuses it with "update".
public enum SillProtocol {
    public static let current = 1
}

/// A version as tags, bundles and the wire write it: "v0.4.0", "0.4.0", "0.4", "1.2.3-beta.1".
///
/// Parsing: surrounding whitespace is trimmed and one leading "v" or "V" dropped; then the longest
/// prefix of ASCII digits and dots is kept, without the dots at its end. It must start with a digit,
/// and split on "." it must have at most 8 parts of 1–9 digits each; anything else is no version.
/// What follows the prefix is ignored: "1.2.3-beta.1" is 1.2.3 (a prerelease is GitHub's flag, not
/// the tag's suffix, and App Store versions are numeric), "0.3.0 (85)" is 0.3.0.
///
/// Compared part by part, a missing part counting as 0: "0.10" > "0.9", "1.0.1" > "1.0", and
/// "v0.4.0" == "0.4". Shown with at least two parts and no trailing zeros beyond them: 0.4.0 is
/// "0.4", 1 is "1.0", 1.0.1 is "1.0.1".
public struct SillVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// The parts, trailing zeros dropped, so "0.4" and "0.4.0" are equal; empty is 0.
    public let components: [Int]

    public init?(_ text: String) {
        func isDigit(_ s: Unicode.Scalar) -> Bool { s.value >= 0x30 && s.value <= 0x39 }   // ASCII only
        var scalars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
        if let first = scalars.first, first == "v" || first == "V" { scalars.removeFirst() }
        var prefix: [Unicode.Scalar] = []
        for s in scalars {
            guard isDigit(s) || s == "." else { break }
            prefix.append(s)
        }
        while prefix.last == "." { prefix.removeLast() }
        guard let first = prefix.first, isDigit(first) else { return nil }
        var digits = String.UnicodeScalarView()
        digits.append(contentsOf: prefix)
        let parts = String(digits).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 8 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...9).contains(part.count), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        self.init(components: numbers)
    }

    /// Any parts; trailing zeros are dropped.
    public init(components: [Int]) {
        var c = components
        while c.last == 0 { c.removeLast() }
        self.components = c
    }

    /// 0: what a device that sends no version counts as.
    public static let zero = SillVersion(components: [])

    public var description: String {
        var c = components
        while c.count < 2 { c.append(0) }
        return c.map(String.init).joined(separator: ".")
    }

    public static func < (a: SillVersion, b: SillVersion) -> Bool {
        for i in 0..<max(a.components.count, b.components.count) {
            let x = i < a.components.count ? a.components[i] : 0
            let y = i < b.components.count ? b.components[i] : 0
            if x != y { return x < y }
        }
        return false
    }
}

/// Kind 23: the first message of every session connection a device makes (home door, remote door,
/// a move's network connection), written straight to that connection before anything else, so a
/// host can judge the device before it sends it anything (DeviceGate). Never on a pairing
/// connection, whose one message is kind 19. Every field is optional: `{}` decodes, so a host never
/// fails on a thin hello.
public struct Hello: Codable, Sendable, Equatable {
    /// CFBundleShortVersionString: "1.0" (the iOS project's MARKETING_VERSION). What a host's floor
    /// compares (DeviceGate).
    public var appVersion: String?
    /// CFBundleVersion: "42". Logged only.
    public var build: String?
    /// SillProtocol.current: 1. Logged only in this build. The JSON key is "protocol".
    public var `protocol`: Int?
    /// "iPad (iPad14,1)", as ClientStats.device. The host cleans it (SafeText.label).
    public var device: String?
    /// The codecs of the Mac's sound this device plays, best first (`AudioCodec.devicePlays`:
    /// ["aac-eld"]). Nil from a device that plays none, every device before 2026-09-27: a host sends
    /// it no kind 43 (Audio.swift).
    public var audio: [String]?
    /// 1 from a device that shows a Mac's off-console view (`WindowList.offConsoleView`, LockedMac.viewGeneration;
    /// docs/off-console-plan.md): a host sends it the view's list. Nil from every device before: a host sends
    /// it the locked list without windows, as Sill for Mac 0.6.0 does.
    public var offConsoleView: Int?
    /// AppShare: 1 (`AudioFormat.scopedGeneration`) from a device that plays a one-window share's selected-app
    /// sound bound to its grant (`WindowList.scopedAudio`, `AudioFormat.grant`), with its own play control. It
    /// must list a codec in `audio` too. Nil from every other device: a one-window Mac sends it no kind 43.
    /// Set after the initializer.
    public var scopedAudio: Int?
    /// 1 opts in to the selected window's display-only microphone setup status.
    public var scopedMicSetup: Int?
    /// AppShare: 1 from a device that sends a one-window share continuous scrolls: `InputEvent.scroll` deltas at its
    /// frame rate, the anchor held through a stroke and its inertia, bounded by `scrollGesture`, both axes, natural
    /// sign. It does so only after its list said `WindowList.scopedScroll` 1. Nil from every other device: a host
    /// keeps one page per scroll for it. Set after the initializer.
    public var scopedScroll: Int?
    /// 1 accepts a pinned reconnect for an automatically followed sibling window.
    public var scopedSiblingFollow: Int?
    /// 1 requests same-connection switching among the granted app’s windows.
    public var scopedWindowSwitch: Int?
    public var sessionCheck: Int?
    /// A paired viewer can explicitly request a presentation mode on this connection.
    public var viewerModes: Int?
    /// Opt in to a Mac-chosen, view-only window. Requires viewerModes and explicit approval.
    public var singleWindow: Int?
    /// AppShare: 1 (`MirrorControl.generation`) from a paired device that asks for Mac-approved
    /// whole-display Mirror control. Home only: the host offers the consent only on a paired,
    /// encrypted, local session, and never advertises automatic control with it. It never grants:
    /// the Mac's own one-time answer does. Nil from every other device, whose Mirror stays view-only.
    public var mirrorControlConsent: Int?
    public var mirrorAutomaticControl: Int?
    public var sessionThumbnails: Int?
    public var scopedFieldFocus: Int?
    /// 1 accepts tap-triggered field-focus metadata scoped to a Full Screen Mirror Control grant.
    public var mirrorFieldFocus: Int?
    /// 1 (`ScopedFieldTap.mirrorGeneration`), with `mirrorFieldFocus` 1: once the list carries
    /// `ViewerMirrorState.fieldTap`, this viewer tags its Mirror releases and opens its keyboard only for a text hint
    /// that echoes its latest one.
    public var mirrorFieldTap: Int?
    /// 1 accepts per-display Mac workspace topology and exact workspace selection in Mirror.
    public var mirrorWorkspaces: Int?
    /// 1 opts in to the Compact rung for an away, single-window stream.
    public var compactQuality: Int?
    /// 1 opts a paired Apple viewer into kind 211 before pictures from a new encoder.
    public var pipPictureOwner: Int?
    public var viewerCredit: Int?
    /// AppShare: 1 (`ScopedDivider.generation`) from a device that drags a one-window share's verified divider live
    /// (kind 205, `ScopedDividerDrag`), only after its list carried `WindowList.scopedDivider`. Nil from every other
    /// device: a host never offers it one. Set after the initializer.
    public var scopedDivider: Int?
    /// Allows a current inline field grant to advertise backward deletion at the stored Mac caret.
    public var inlineBackspace: Int?
    /// 1 opts in to keyboard traits for an exact search or address field.
    public var inlineLiteralInput: Int?
    /// 1 opts in to submitting a verified single-line inline field (Return / Go).
    public var inlineSubmit: Int?
    /// 1 opts in to associating an exact left-up tap with its verified field grant.
    public var scopedFieldTap: Int?
    /// 1 (`ScopedSlider.generation`), only with `scopedFieldTap` 1: once the list carries `WindowList.scopedSlider`, a
    /// tagged App Windows release on a Mac slider may be answered by kind 219 `open` instead of a click.
    public var scopedSlider: Int?
    /// 2 (`UnlockDialog.generation`): the phone can see the shared app's existing Mac unlock card and type into
    /// the password field that card already has. Nil: the host does not send kind 221.
    public var unlockDialog: Int?
    /// 1 opts in to a verified same-field successor token in an inserted kind 201 receipt.
    public var scopedFieldContinuation: Int?
    /// 1 opts in to `WindowList.terminalInput` 0 when requested terminal input could not start.
    public var terminalInputFeedback: Int?
    /// 1 opts in to additional iTerm2 control chords and atomic terminal shortcuts.
    public var terminalKeyExtras: Int?
    /// AppShare: 1 (`ScreenSignIn.generation`) from a device that signs in at its owner's locked Mac through the
    /// relayed Screen Sharing channel (kind 206), only after its list carried `WindowList.screenSignIn`. Nil from
    /// every other device: a host never offers it one. Set after the initializer.
    public var screenSignIn: Int?
    /// AppShare: 1 (`ScreenSignIn.accountGeneration`) opts in to the console account name in sign-in `ready`.
    /// Requires `screenSignIn` 1. Set after the initializer.
    public var screenSignInAccount: Int?
    /// Supports a temporary interactive display after account authentication and explicit user selection.
    public var screenSignInDisplay: Int?
    /// Supports ending the desktop view at unlock and keeping the same Apple session during foreground scoped use.
    public var screenSignInHandoff: Int?
    /// 1 opts in to the fixed status on eligible locked lists without a sign-in offer. Requires `screenSignIn` 1.
    public var screenSignInFeedback: Int?
    /// AppShare: 1 (`FileTransfer.generation`) from a paired device that can receive explicit Mac → device
    /// file transfers over kind 209 after explicit user acceptance. Nil from every other device.
    public var fileReceive: Int?
    public var fileSend: Int?
    /// Dedicated upload connection. Never a viewer, including before the first list.
    public var filesOnly: Int?
    /// 1 opts in to binding device-to-Mac offers to the upload grant in the host's list.
    public var uploadGrantBinding: Int?
    /// AppShare: 1 from a paired device that can be shown a host-approved Virtual Desktop.
    /// Nil from every earlier device, which keeps the one-window share. The device cannot turn the
    /// mode on by sending this. Set after the initializer.
    public var virtualDesktop: Int?
    public var macTerminal: Int?
    /// Negotiates detaching and replaying a paired viewer's running Mac terminal.
    public var macTerminalResume: Int?
    public var macTerminalPersistence: Int?
    /// AppShare: 1 (`ViewerTerminalConsent.version`, Switcher.swift) from a paired viewer that asks
    /// for a dedicated Terminal link, approved at the Mac by committing the pending list. It goes with
    /// `viewerModes` 1 and no other capability, and replaces the legacy `macTerminal` flow for that
    /// device. Nil from every other device, whose Terminal behavior is unchanged.
    public var terminalConsent: Int?
    /// 1 from a paired phone that can approve sudo. Nil leaves sudo on the Mac password prompt.
    public var approval: Int?

    public init(appVersion: String? = nil, build: String? = nil, protocol: Int? = nil, device: String? = nil,
                audio: [String]? = nil, offConsoleView: Int? = nil) {
        self.appVersion = appVersion; self.build = build; self.protocol = `protocol`; self.device = device
        self.audio = audio
        self.offConsoleView = offConsoleView
    }
}

/// The Mirror focus quartet a marked Home Hello may carry, the one extension
/// `Hello.isExactMirrorControlHome` admits, and its exact values.
private enum MirrorFocusHello {
    static let keys: Set<String> = ["scopedWindowSwitch", "scopedFieldFocus", "mirrorFieldFocus", "mirrorFieldTap"]
    static let scopedWindowSwitch = ScopedWindowSwitch.generation
    // ScopedFieldFocus.generation and ScopedFieldTap.mirrorGeneration live in files the pure
    // checks that compile this one do not all carry; the compatibility check builds its
    // extended Hello from the owners, so a drift here fails it.
    static let scopedFieldFocus = 2
    static let mirrorFieldFocus = 1
    static let mirrorFieldTap = 1
}

/// Kind 23's dedicated Terminal Hello, judged on the raw JSON before `JSONDecoder` loses what the
/// typed `Hello` cannot show: `Hello`'s fields are all optional and decoding drops unknown keys and
/// reads a null as absent, so `{"terminalConsent":null}` would look exactly like a Hello that never
/// mentioned it, and a Hello carrying another capability would look clean.
///
/// The dedicated channel's Hello is exactly the four ordinary values, `viewerModes` and
/// `terminalConsent`, each present once with its wire type and version. `absent` is the legacy
/// client, whose behavior is unchanged; `invalid` is a malformed, mixed or present-but-invalid
/// marker and must be closed, never treated as legacy.
///
/// Judged from the text itself, not a decoded dictionary: `JSONSerialization` keeps the last of a
/// repeated key, and bridges `true` and `1.0`/`1e0` to numbers that compare equal to `1`. The six
/// keys are unescaped before they are compared, and punctuation inside a string stays in it.
public enum TerminalHello {
    public enum Verdict: Equatable, Sendable { case absent, invalid, valid }

    public static let fields = ["appVersion", "build", "protocol", "device", "viewerModes", "terminalConsent"]

    public static func judge(_ payload: Data) -> Verdict {
        guard let text = String(data: payload, encoding: .utf8) else { return .invalid }
        var json = RawJSON(text)
        guard let entries = json.object() else { return .invalid }
        if entries.contains(where: { $0.key == "filesOnly" }) {
            let keys: Set<String> = ["appVersion", "build", "protocol", "device",
                                     "fileSend", "uploadGrantBinding", "filesOnly"]
            guard entries.count == keys.count, Set(entries.map(\.key)) == keys else { return .invalid }
            let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
            guard isString(values["appVersion"]), isString(values["build"]), isString(values["device"]),
                  isInteger(values["protocol"], SillProtocol.current),
                  isInteger(values["fileSend"], 1), isInteger(values["uploadGrantBinding"], 1),
                  isInteger(values["filesOnly"], 1) else { return .invalid }
            return .absent // No Terminal marker. The door routes the decoded filesOnly marker.
        }
        // Check marked Home control on the original bytes, before decoding
        // could collapse duplicate keys or normalize numeric markers.
        if entries.contains(where: { $0.key == "mirrorControlConsent" }) {
            let keys: Set<String> = ["appVersion", "build", "protocol", "device", "viewerModes",
                                     "singleWindow", "mirrorControlConsent"]
            // A marked Mirror-control Hello may also carry the Mirror focus quartet,
            // the one extension `Hello.isExactMirrorControlHome` admits. Any other
            // extra key is still a mixed Hello.
            let present = Set(entries.map { $0.key })
            guard entries.count == present.count, keys.isSubset(of: present),
                  present.subtracting(keys).isSubset(of: MirrorFocusHello.keys) else { return .invalid }
            let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
            guard isString(values["appVersion"]), isString(values["build"]), isString(values["device"]),
                  isInteger(values["protocol"], SillProtocol.current),
                  isInteger(values["viewerModes"], ViewerModeState.version),
                  isInteger(values["singleWindow"], 1) || isInteger(values["singleWindow"], 2),
                  isInteger(values["mirrorControlConsent"], MirrorControl.generation) else { return .invalid }
            if !present.subtracting(keys).isEmpty {
                guard isInteger(values["scopedWindowSwitch"], MirrorFocusHello.scopedWindowSwitch),
                      isInteger(values["scopedFieldFocus"], MirrorFocusHello.scopedFieldFocus),
                      isInteger(values["mirrorFieldFocus"], MirrorFocusHello.mirrorFieldFocus),
                      isInteger(values["mirrorFieldTap"], MirrorFocusHello.mirrorFieldTap) else { return .invalid }
            }
            return .absent
        }
        // No marker at all is the legacy client: its other keys are not this channel's business.
        guard entries.contains(where: { $0.key == "terminalConsent" }) else { return .absent }
        // Exactly the six fields, each exactly once.
        guard entries.count == fields.count, Set(entries.map { $0.key }) == Set(fields) else { return .invalid }
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
        guard isString(values["appVersion"]), isString(values["build"]), isString(values["device"]),
              isInteger(values["protocol"], SillProtocol.current),
              isInteger(values["viewerModes"], ViewerModeState.version),
              isInteger(values["terminalConsent"], ViewerTerminalConsent.version) else { return .invalid }
        return .valid
    }

    private static func isString(_ value: Value?) -> Bool {
        if case .some(.string) = value { return true }
        return false
    }

    private static func isInteger(_ value: Value?, _ expected: Int) -> Bool {
        if case .some(.integer(let found)) = value { return found == expected }
        return false
    }

    /// One top-level member's value, as the raw JSON wrote it: only what the marker's judgment
    /// needs is kept. A boolean, a null, a container, a string where a version belongs, or a
    /// fraction/exponent number is `other`, never an integer.
    private enum Value: Equatable {
        case string
        case integer(Int)
        case other
    }

    /// The members of one flat JSON object, scanned from the text: keys are unescaped before they
    /// are compared, strings are validated (escapes, surrogate pairs, no raw control), and each
    /// value is consumed whole so a brace or colon inside a string cannot shift the reading.
    private struct RawJSON {
        private let characters: [Character]
        private var index = 0

        init(_ text: String) { characters = Array(text) }

        private var current: Character? { index < characters.count ? characters[index] : nil }

        private mutating func skipSpace() {
            while let c = current, c == " " || c == "\t" || c == "\n" || c == "\r" { index += 1 }
        }

        private mutating func take(_ expected: Character) -> Bool {
            guard current == expected else { return false }
            index += 1
            return true
        }

        /// The whole text must be one object.
        mutating func object() -> [(key: String, value: Value)]? {
            skipSpace()
            guard take("{") else { return nil }
            var entries: [(key: String, value: Value)] = []
            skipSpace()
            if take("}") {
                skipSpace()
                return index == characters.count ? entries : nil
            }
            while true {
                skipSpace()
                guard let key = string() else { return nil }
                skipSpace()
                guard take(":") else { return nil }
                skipSpace()
                guard let value = value() else { return nil }
                entries.append((key, value))
                skipSpace()
                if take(",") { continue }
                guard take("}") else { return nil }
                skipSpace()
                return index == characters.count ? entries : nil
            }
        }

        private mutating func value() -> Value? {
            guard let c = current else { return nil }
            switch c {
            case "\"":
                guard string() != nil else { return nil }
                return .string
            case "{", "[", "t", "f", "n":
                return skipValue() ? Value.other : nil
            default:
                return number()
            }
        }

        /// A JSON number: an integer token stays one, a fraction or an exponent is only consumed.
        /// `01` is not a JSON number: the single zero is taken and the next digit fails the caller.
        private mutating func number() -> Value? {
            let start = index
            if current == "-" { index += 1 }
            guard let first = current, asciiDigit(first) else { return nil }
            if first == "0" {
                index += 1
            } else {
                while let c = current, asciiDigit(c) { index += 1 }
            }
            var integer = true
            if current == "." {
                integer = false
                index += 1
                guard let c = current, asciiDigit(c) else { return nil }
                while let c = current, asciiDigit(c) { index += 1 }
            }
            if current == "e" || current == "E" {
                integer = false
                index += 1
                if current == "+" || current == "-" { index += 1 }
                guard let c = current, asciiDigit(c) else { return nil }
                while let c = current, asciiDigit(c) { index += 1 }
            }
            guard integer, let number = Int(String(characters[start..<index])) else { return .other }
            return .integer(number)
        }

        /// Consumes one JSON value of any shape, validating it.
        private mutating func skipValue() -> Bool {
            guard let c = current else { return false }
            switch c {
            case "\"": return string() != nil
            case "{":
                index += 1
                skipSpace()
                if take("}") { return true }
                while true {
                    skipSpace()
                    guard string() != nil else { return false }
                    skipSpace()
                    guard take(":") else { return false }
                    skipSpace()
                    guard skipValue() else { return false }
                    skipSpace()
                    if take(",") { continue }
                    return take("}")
                }
            case "[":
                index += 1
                skipSpace()
                if take("]") { return true }
                while true {
                    skipSpace()
                    guard skipValue() else { return false }
                    skipSpace()
                    if take(",") { continue }
                    return take("]")
                }
            case "t": return literal("true")
            case "f": return literal("false")
            case "n": return literal("null")
            default: return number() != nil
            }
        }

        private mutating func literal(_ text: String) -> Bool {
            for expected in text {
                guard take(expected) else { return false }
            }
            return true
        }

        /// A JSON string, unescaped: `\uXXXX`, a surrogate pair as one scalar, never a raw control.
        private mutating func string() -> String? {
            guard take("\"") else { return nil }
            var scalars: [Unicode.Scalar] = []
            while let c = current {
                index += 1
                if c == "\"" {
                    return String(String.UnicodeScalarView(scalars))
                }
                if c != "\\" {
                    let text = c.unicodeScalars
                    guard !text.contains(where: { $0.value < 0x20 }) else { return nil }
                    scalars.append(contentsOf: text)
                    continue
                }
                guard let escape = current else { return nil }
                index += 1
                switch escape {
                case "\"", "\\", "/": scalars.append(contentsOf: escape.unicodeScalars)
                case "b": scalars.append("\u{08}")
                case "f": scalars.append("\u{0C}")
                case "n": scalars.append("\n")
                case "r": scalars.append("\r")
                case "t": scalars.append("\t")
                case "u":
                    guard let unit = hex4() else { return nil }
                    if (0xD800...0xDBFF).contains(unit) {
                        guard take("\\"), take("u"), let low = hex4(), (0xDC00...0xDFFF).contains(low),
                              let scalar = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
                        else { return nil }
                        scalars.append(scalar)
                    } else if (0xDC00...0xDFFF).contains(unit) {
                        return nil
                    } else if let scalar = Unicode.Scalar(unit) {
                        scalars.append(scalar)
                    } else {
                        return nil
                    }
                default: return nil
                }
            }
            return nil
        }

        private mutating func hex4() -> UInt32? {
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let c = current, let digit = asciiHex(c) else { return nil }
                value = value << 4 | digit
                index += 1
            }
            return value
        }

        private func asciiDigit(_ c: Character) -> Bool {
            guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first else { return false }
            return s.value >= 0x30 && s.value <= 0x39
        }

        private func asciiHex(_ c: Character) -> UInt32? {
            guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first else { return nil }
            switch s.value {
            case 0x30...0x39: return s.value - 0x30
            case 0x61...0x66: return s.value - 0x61 + 10
            case 0x41...0x46: return s.value - 0x41 + 10
            default: return nil
            }
        }
    }
}

extension Hello {
    public var isExactFilesOnly: Bool {
        guard let appVersion, let build, let device,
              [appVersion, build, device].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return false
        }
        var exact = Hello(appVersion: appVersion, build: build, protocol: SillProtocol.current, device: device)
        exact.fileSend = 1
        exact.uploadGrantBinding = 1
        exact.filesOnly = 1
        return self == exact
    }

    /// The exact Home Mirror-control Hello: the four ordinary identity fields, `viewerModes` 1,
    /// `singleWindow` 1 and `mirrorControlConsent` 1, and no other capability or legacy field.
    ///
    /// A marked Hello is never silently downgraded to legacy viewing or widened with a mixed
    /// feature: the host refuses it unless this holds. The key set is read back from the encoded
    /// JSON, so a field added to Hello later counts as an extra until it is listed here.
    public var isExactMirrorControlHome: Bool { exactMirrorControlHome(singleWindow: 1) }

    /// The same exact marked Hello with `singleWindow` 2: the device chooses one exact window.
    /// Nothing else differs; a v2 Hello that is not exactly this shape is refused, never served as
    /// a chooser or a generic picker.
    public var isExactMirrorControlHomeV2: Bool { exactMirrorControlHome(singleWindow: 2) }

    private func exactMirrorControlHome(singleWindow marker: Int) -> Bool {
        guard viewerModes == ViewerModeState.version, singleWindow == marker,
              mirrorControlConsent == MirrorControl.generation,
              let appVersion, !appVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let build, !build.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              `protocol` != nil,
              let device, !device.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = try? JSONEncoder().encode(self),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let required: Set<String> = ["appVersion", "build", "protocol", "device", "viewerModes",
                                     "singleWindow", "mirrorControlConsent"]
        // The Mirror focus quartet is the one extension a marked Hello may carry:
        // without it the Mac never offers `ViewerMirrorState.fieldTap`.
        let present = Set(fields.keys)
        guard required.isSubset(of: present),
              present.subtracting(required).isSubset(of: MirrorFocusHello.keys) else { return false }
        if !present.subtracting(required).isEmpty {
            guard scopedWindowSwitch == MirrorFocusHello.scopedWindowSwitch,
                  scopedFieldFocus == MirrorFocusHello.scopedFieldFocus,
                  mirrorFieldFocus == MirrorFocusHello.mirrorFieldFocus,
                  mirrorFieldTap == MirrorFocusHello.mirrorFieldTap else { return false }
        }
        return true
    }
}
