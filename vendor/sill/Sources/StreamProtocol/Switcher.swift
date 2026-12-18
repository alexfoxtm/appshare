import Foundation

/// What the host streams. The client decides; the host only ever streams one source.
public enum StreamSource: Codable, Hashable {
    case none
    case window(UInt32)   // CGWindowID, stable for the life of the window
    case desktop          // one of the Mac's displays: the main one unless a device stepped to another (kind 47)
}

/// Identifies the encoder and selected source of frames following a negotiated kind 211.
public struct PiPPictureOwner: Codable, Equatable {
    public let encoder: UUID
    public let source: StreamSource
    public let display: Int?

    public init(encoder: UUID, source: StreamSource, display: Int?) {
        self.encoder = encoder
        self.source = source
        self.display = source == .desktop ? (display ?? 1) : nil
    }

    public func matches(source: StreamSource, display: Int?) -> Bool {
        self.source == source && source != .none && (source != .desktop || self.display == (display ?? 1))
    }
}

/// Kind 6 uses the existing StreamSource object, with the current scoped grant alongside it.
public enum ScopedWindowSwitch {
    public static let generation = 1
    public static func pictureScope(in list: WindowList, paired: Bool) -> String? {
        guard paired, list.scopedWindow == true, list.locked != true, case .window = list.active,
              let scope = list.scopedWindowSwitch, WindowPickerMessage.isLowercaseUUID(scope) else { return nil }
        return scope
    }

    public static func isPending(target: UInt32, scope: String?, nextScope: String?, list: WindowList) -> Bool {
        scope != nil && scope == nextScope && list.scopedWindowSwitchFailed != true
            && list.active != .window(target) && list.windows.contains { $0.id == target }
    }

    public static let scopeKey = "scopedWindowSwitch"

    public static func encode(_ payload: Data, scope: String?) -> Data {
        guard let scope else { return payload }
        guard var object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return Data() }
        object[scopeKey] = scope
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    public static func matches(_ payload: Data, scope: String) -> Bool {
        struct Stamp: Decodable { let scopedWindowSwitch: String }
        return Wire.decode(Stamp.self, from: payload)?.scopedWindowSwitch == scope
    }

    public static func selection(_ payload: Data, scope: String) -> UInt32? {
        guard payload.count <= 512, matches(payload, scope: scope),
              case .window(let id)? = Wire.decode(StreamSource.self, from: payload) else { return nil }
        return id
    }
}

public struct SessionThumbnailPreference: Codable, Equatable, Sendable {
    public static let maxBytes = 128

    public let scope: String
    public let enabled: Bool

    public init(scope: String, enabled: Bool) {
        self.scope = scope
        self.enabled = enabled
    }

    public static func decode(_ payload: Data, expectedScope: String) -> Self? {
        guard payload.count <= maxBytes, let request = Wire.decode(Self.self, from: payload),
              request.scope == expectedScope else { return nil }
        return request
    }
}

/// The ordered tabs for a scoped session. Selection follows the host's active source.
public struct ScopedWindowTabs: Equatable {
    public struct Tab: Identifiable, Equatable {
        public let id: UInt32
        public let title: String
        public let selected: Bool
    }

    public let tabs: [Tab]

    public init(windows: [WindowInfo], active: StreamSource, available: Bool) {
        guard available, case .window(let id) = active, windows.contains(where: { $0.id == id }) else {
            tabs = []
            return
        }
        tabs = windows.sorted { $0.id < $1.id }.map { window in
            let title = window.title.pickerBounded(WindowPickerState.maxTitle)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Tab(id: window.id, title: title.isEmpty ? "Untitled Window" : title, selected: window.id == id)
        }
    }
}

/// One on-screen Mac window, as the client sees it. WindowList order is stable: first seen first.
public struct WindowInfo: Codable, Hashable, Identifiable {
    public var id: UInt32
    public var title: String
    public var appName: String
    public var bundleID: String
    public var width: Int      // points
    public var height: Int

    public init(id: UInt32, title: String, appName: String, bundleID: String, width: Int, height: Int) {
        self.id = id; self.title = title; self.appName = appName; self.bundleID = bundleID
        self.width = width; self.height = height
    }
}

/// An installed app, for the drawer's "All apps" section.
public struct AppInfo: Codable, Hashable, Identifiable {
    public var id: String { bundleID }
    public var name: String
    public var bundleID: String

    public init(name: String, bundleID: String) { self.name = name; self.bundleID = bundleID }
}

/// AppShare inline field editing (kind 203). The host advertises `WindowList.inlineField` only while
/// the exact field a scoped click selected is ready for inline edits; omission revokes it. A device
/// sends kind 203 only to a host whose current list carries a grant, and only for that grant.
///
/// The device owns one composed segment that starts empty at the field's caret. Each request names
/// the whole desired segment. A negotiated Backspace may also erase characters immediately before it.
/// At most one request is in flight; the next goes only after `applied`.
public struct InlineFieldGrant: Codable, Equatable, Sendable {
    public static let literalInputGeneration = 1
    /// Lowercase UUID, stable for one field of one share and peer.
    public let token: String
    /// The revision the next request must carry. 0 for a new grant.
    public let revision: UInt64
    public let multiline: Bool?
    public let backspace: Int?
    /// A previous token for the same verified field, when the stable focus epoch was rebound atomically.
    public let replaces: String?
    /// 1 asks the viewer to preserve the typed text without automatic corrections or capitalization.
    public let literalInput: Int?
    /// 1 allows submitting a verified single-line field (e.g. URL bar or search box) with Return.
    public let submit: Int?

    public init(token: String, revision: UInt64, multiline: Bool? = nil, backspace: Int? = nil,
                replaces: String? = nil, literalInput: Int? = nil, submit: Int? = nil) {
        self.token = token
        self.revision = revision
        self.multiline = multiline
        self.backspace = backspace
        self.replaces = replaces
        self.literalInput = literalInput
        self.submit = submit
    }
}

public enum ScopedMicrophoneSetup: String {
    public static let generation = 1
    case off
    case driverUnavailable
    case reselect
}

/// The presentation requested by a paired viewer. The host still owns capture and input grants.
public enum ViewerMode: String, Codable, CaseIterable, Sendable {
    case mirror, windows, terminal
}

/// AppShare's Mac-approved Mirror control: kind 2's `viewerModes.mirror.controlConsent`, the marked
/// kind 216 request, kind 8's `scopedWindowSwitch` stamp and the Mac's own one-time question.
///
/// A saved device, a rendered screen or a shared window never grants control. The Mac offers the
/// consent only on a live whole-display Mirror, asks locally, and mints the input scope only when a
/// person allows it. A marked request keeps `control:false` on purpose: an older parser that ignores
/// the marker stays view-only, and a marker always means ask, never grant.
public enum MirrorControl {
    /// The version of `MirrorControlConsent`, `Hello.mirrorControlConsent` and the kind 216 marker.
    public static let generation = 1
}

/// The Mac's one-time decision on a viewer's control request, carried in kind 2's Mirror state.
///
/// - `offered`: the Mac can ask; no request is pending.
/// - `pending`: its question is up for `request`; no input scope is minted.
/// - `granted`: it allowed `request`; the sibling `controlScope` is the live input stamp.
///
/// `request` is the offer generation the viewer asked with, for correlation. It is never the input
/// scope, and the scope is never sent to JS.
public struct MirrorControlConsent: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case offered, pending, granted }

    public let version: Int
    public let phase: Phase
    public let request: String?

    public init(phase: Phase, request: String? = nil) {
        self.version = MirrorControl.generation
        self.phase = phase
        self.request = request
    }

    public var valid: Bool {
        guard version == MirrorControl.generation else { return false }
        switch phase {
        case .offered: return request == nil
        case .pending, .granted: return request.map(WindowPickerMessage.isLowercaseUUID) == true
        }
    }
}

public struct ViewerMirrorState: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Identifiable, Sendable {
        public static let screenRole = "screen"
        public static let virtualRole = "virtual"

        public let id: String
        public let name: String
        /// "screen" or "virtual". nil from a Mac that predates roles. Any other string decodes and is not
        /// virtual, so a future role never fails the whole Mirror state. The key is left out when nil.
        public let role: String?

        /// Only the session's role makes a display virtual. Its name, size and place in the list never do.
        public var isVirtual: Bool { role == Self.virtualRole }

        public init(id: String, name: String, role: String? = nil) {
            self.id = id
            self.name = name
            self.role = role
        }
    }

    public struct Spaces: Codable, Equatable, Sendable {
        public static let maxCount = 32
        public let revision: String
        public let current: String
        /// Ordered exactly as Mission Control presents the display's Spaces.
        public let ids: [String]
        /// 1 when this viewer may switch desktops: sent only to the one viewer whose Mirror
        /// control grant is live, and only while it is. Older clients ignore the key; an older
        /// Mac never sends it, so a viewer keeps its desktops read-only.
        public let consentSwitch: Int?

        public init(revision: String, current: String, ids: [String], consentSwitch: Int? = nil) {
            self.revision = revision
            self.current = current
            self.ids = ids
            self.consentSwitch = consentSwitch
        }

        /// The same offer, with the consent marker set or left out for this recipient.
        public func withConsentSwitch(_ value: Int?) -> Spaces {
            Spaces(revision: revision, current: current, ids: ids, consentSwitch: value)
        }

        public var valid: Bool {
            WindowPickerMessage.isLowercaseUUID(revision) && ids.count <= Self.maxCount
                && Set(ids).count == ids.count && ids.contains(current)
                && (consentSwitch == nil || consentSwitch == 1)
                && ids.allSatisfy { id in UInt64(id).map { $0 > 0 && String($0) == id } ?? false }
        }
    }

    public struct WorkspaceDisplay: Codable, Equatable, Sendable {
        public let display: String
        public let current: String
        public let ids: [String]

        public init(display: String, current: String, ids: [String]) {
            self.display = display
            self.current = current
            self.ids = ids
        }
    }

    public struct Workspaces: Codable, Equatable, Sendable {
        public static let version = 1
        public let revision: String
        public let displays: [WorkspaceDisplay]

        public init(revision: String, displays: [WorkspaceDisplay]) {
            self.revision = revision
            self.displays = displays
        }

        public var valid: Bool {
            guard WindowPickerMessage.isLowercaseUUID(revision), !displays.isEmpty,
                  displays.count <= ViewerMirrorState.maxDisplays,
                  Set(displays.map(\.display)).count == displays.count else { return false }
            var spaces = Set<String>()
            return displays.allSatisfy { display in
                ViewerMirrorState.isDisplayID(display.display) && !display.ids.isEmpty
                    && display.ids.count <= Spaces.maxCount && display.ids.contains(display.current)
                    && display.ids.allSatisfy { id in
                        UInt64(id).map { $0 > 0 && String($0) == id } == true && spaces.insert(id).inserted
                    }
            }
        }
    }

    public static let maxDisplays = 32
    public let displays: [Display]
    public let display: String
    public let canControl: Bool
    /// The live capture's input grant. View-only and older hosts omit it.
    public let controlScope: String?
    public let spaces: Spaces?
    public let inputPaused: Bool?
    /// The display capture's identity, stable across changes to the viewer offer and input grant.
    public let pictureScope: String?
    /// The paired viewer opted in to Control when it explicitly chooses Mirror.
    public let automaticControl: Bool?
    public let workspaces: Workspaces?
    /// The Mac's one-time Mirror control decision (`MirrorControlConsent`): offered while it can ask,
    /// pending while its local question is up, granted only with the sibling live `controlScope`.
    /// Nil on every other path, and from older hosts, which a viewer keeps view-only.
    public let controlConsent: MirrorControlConsent?
    /// 1 (`ScopedFieldTap.mirrorGeneration`) with `controlScope`, to a recipient whose hello carried `mirrorFieldTap`
    /// 1: the host echoes the token of a tagged release in the text hint that answers it (`ScopedFieldFocus.fieldTap`).
    /// Nil from an older host, which a viewer keeps its conservative untagged policy for.
    public var onlyDisplay: Bool?
    public let fieldTap: Int?
    /// Why this live picture carries no control offer (`MirrorControlHold`). Only without a consent or
    /// a scope; a viewer reads an unknown code as none, and nil comes from older hosts.
    public var controlHold: String?

    public init(displays: [Display], display: String, canControl: Bool, controlScope: String? = nil,
                spaces: Spaces? = nil, inputPaused: Bool? = nil, pictureScope: String? = nil,
                automaticControl: Bool? = nil, workspaces: Workspaces? = nil, controlConsent: MirrorControlConsent? = nil,
                fieldTap: Int? = nil, controlHold: MirrorControlHold? = nil) {
        self.displays = displays
        self.display = display
        self.canControl = canControl
        self.controlHold = controlHold?.rawValue
        self.controlScope = controlScope
        self.spaces = spaces
        self.inputPaused = inputPaused
        self.pictureScope = pictureScope
        self.automaticControl = automaticControl
        self.workspaces = workspaces
        self.controlConsent = controlConsent
        self.fieldTap = fieldTap
    }

    public static func isDisplayID(_ id: String) -> Bool {
        WindowPickerMessage.isLowercaseUUID(id) && id != "00000000-0000-0000-0000-000000000000"
    }

    public var valid: Bool {
        let ids = displays.map(\.id)
        if onlyDisplay != nil {
            guard display == ViewerModeRequest.matchingDisplay, controlConsent?.phase == .granted,
                  controlScope != nil, inputPaused != true else { return false }
        }
        return ids.count <= Self.maxDisplays && Set(ids).count == ids.count && ids.contains(display)
            && ids.allSatisfy(Self.isDisplayID)
            && (controlHold == nil || (controlConsent == nil && controlScope == nil))
            && (controlScope.map { canControl && WindowPickerMessage.isLowercaseUUID($0) } ?? true)
            && (pictureScope.map { Self.isDisplayID($0) && $0 != controlScope && !ids.contains($0) } ?? true)
            && (workspaces.map { $0.valid && $0.displays.allSatisfy { ids.contains($0.display) } } ?? true)
            // The desktop-switch marker rides only a live grant: it is sent to one viewer whose
            // Mirror control is granted with its scope, never beside a pending or absent consent.
            && (spaces?.consentSwitch == nil || (controlConsent?.phase == .granted && controlScope != nil))
            && (controlConsent.map { consent in
                consent.valid && (consent.phase == .granted ? controlScope != nil : controlScope == nil)
            } ?? true)
    }
}

/// `ViewerMirrorState.controlHold`. Never an offer: a viewer that asks on every offer stays quiet under one.
public enum MirrorControlHold: String, Sendable {
    /// Another paired device has control. A touch on this one may claim it with the marked ask.
    case taken
    /// The person at the Mac stopped control for this connection; only Allow Control there ends it.
    case stopped
}

/// What the Mirror's Display choices offer for one session (shared spec, Unfolded): the Current Screen and
/// Virtual Display cards and the named screen strip. A pure value, so both postures and the checks read the
/// same rule.
///
/// - The virtual target comes only from a listed display whose role is "virtual". A legacy list (no roles)
///   has none, whatever its names, so Virtual Display stays disabled.
/// - The strip is every display the session lists, in the host's order. More than one shows it; nothing else
///   hides it.
/// - A card whose tap would be dropped (its display is already shown, or there is none) is disabled.
public struct MirrorDisplayChoice: Equatable, Sendable {
    public let currentID: String?
    /// The current display when it is virtual, otherwise the first virtual display listed.
    public let virtualTarget: ViewerMirrorState.Display?
    /// The current display when it is not virtual, otherwise the first listed display that is not.
    public let screenTarget: ViewerMirrorState.Display?
    public let onVirtual: Bool
    public let onScreen: Bool
    public let strip: [ViewerMirrorState.Display]

    public var currentScreenEnabled: Bool { screenTarget != nil && !onScreen }
    public var virtualEnabled: Bool { virtualTarget != nil && !onVirtual }
    public var showsStrip: Bool { strip.count > 1 }

    public init(_ mirror: ViewerMirrorState?) {
        let displays = mirror?.displays ?? []
        let currentID = mirror?.display
        let current = displays.first { $0.id == currentID }
        self.currentID = currentID
        if let current, current.isVirtual {
            virtualTarget = current
        } else {
            virtualTarget = displays.first(where: \.isVirtual)
        }
        if let current, !current.isVirtual {
            screenTarget = current
        } else {
            screenTarget = displays.first { !$0.isVirtual }
        }
        // A shown virtual display is the virtual target itself (above); an unlisted current ID is neither.
        onVirtual = current?.isVirtual == true
        onScreen = current?.isVirtual == false
        strip = displays
    }
}

/// AppShare's exact-window consent. Generation 1 is the Mac-chosen, view-only window. Generation 2
/// (a marked Mirror Hello with `singleWindow` 2) has the device choose one exact sharable window from
/// a frozen list the Mac publishes in the pending state, and grants scoped input for that window
/// when the Mac can deliver it. Only `pending` may carry `choices`; only `granted` may carry
/// `control`, and only as `true`.
public struct ViewerSingleWindow: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case offered, pending, granted }

    /// The exact-window generation this build speaks: the device chooses the window.
    public static let exactChoiceGeneration = 2
    /// Most choices one pending list holds.
    public static let maxChoices = 64
    public static let maxChoiceApp = 128
    public static let maxChoiceTitle = 256

    /// One exact sharable window as the pending list names it. The id is an opaque per-offer UUID,
    /// never a CGWindowID; the Mac keeps the window itself.
    public struct Choice: Codable, Equatable, Sendable {
        public let id: String
        public let app: String
        public let title: String

        public init(id: String, app: String, title: String) {
            self.id = id
            self.app = app
            self.title = title
        }
    }

    public let version: Int
    public let phase: Phase
    public let request: String?
    public let windowId: UInt32?
    public let pictureScope: String?
    /// Pending only, generation 2: the exact windows, frozen once published. No field means the Mac
    /// is still enumerating; an empty array means none is available.
    public let choices: [Choice]?
    /// Granted only, generation 2: scoped input is available for this exact window. Omitted when not.
    public let control: Bool?

    public init(phase: Phase, request: String? = nil, windowId: UInt32? = nil, pictureScope: String? = nil,
                version: Int = 1, choices: [Choice]? = nil, control: Bool? = nil) {
        self.version = version
        self.phase = phase
        self.request = request
        self.windowId = windowId
        self.pictureScope = pictureScope
        self.choices = choices
        self.control = control
    }

    /// The generation 2 pending list's choices: 0...64, each an id that is a fresh lowercase nonzero
    /// UUID, unique here and distinct from the request and the pending generation, with an app of
    /// 1...128 UTF-8 bytes and a title of 0...256.
    public static func validChoices(_ choices: [Choice], request: String, generation: String) -> Bool {
        guard choices.count <= maxChoices else { return false }
        var ids = Set<String>()
        for choice in choices {
            guard WindowPickerMessage.isLowercaseUUID(choice.id),
                  choice.id != "00000000-0000-0000-0000-000000000000",
                  choice.id != request, choice.id != generation,
                  ids.insert(choice.id).inserted,
                  !choice.app.isEmpty, choice.app.utf8.count <= maxChoiceApp,
                  choice.title.utf8.count <= maxChoiceTitle else { return false }
        }
        return true
    }

    /// A label cut to whole characters within `limit` UTF-8 bytes, never leaving a broken scalar.
    public static func boundedLabel(_ text: String, limit: Int) -> String {
        let clean = text.pickerBounded(Int.max)
        guard clean.utf8.count > limit else { return clean }
        let budget = max(0, limit - 3)
        var out = "", used = 0
        for character in clean {
            let size = character.utf8.count
            guard used + size <= budget else { break }
            out.append(character)
            used += size
        }
        return limit >= 3 ? out + "…" : out
    }

    /// The app name as pending carries it: a nonempty, bounded label.
    public static func choiceApp(_ app: String) -> String {
        let bounded = boundedLabel(app, limit: maxChoiceApp)
        return bounded.isEmpty ? "App" : bounded
    }

    /// The window title as pending carries it: bounded, with the app name when it is blank.
    public static func choiceTitle(_ title: String, app: String) -> String {
        let shown = boundedLabel(title, limit: maxChoiceTitle)
        guard shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return shown }
        return boundedLabel(app, limit: maxChoiceTitle)
    }
}

/// AppShare's dedicated Terminal consent, shared by the Mac and the device
/// (`ViewerModeState.terminalConsent`, answered by kind 216 `ViewerModeRequest`).
///
/// One offer generation is consumed by one request. The Mac answers `pending` (the request is
/// being decided by a person at the Mac) and then `granted` with a fresh `attachment` UUID that the
/// viewer's one kind 210 open must carry. Nothing here grants a PTY by itself: the Mac's own prompt
/// decides, and the attachment is single-use.
public struct ViewerTerminalConsent: Codable, Equatable, Sendable {
    public static let version = 1
    public static let zeroUUID = "00000000-0000-0000-0000-000000000000"

    public enum Phase: String, Codable, Sendable { case offered, pending, granted }

    public let version: Int
    public let phase: Phase
    public let request: String?
    public let attachment: String?

    public init(phase: Phase, request: String? = nil, attachment: String? = nil) {
        self.version = Self.version
        self.phase = phase
        self.request = request
        self.attachment = attachment
    }

    /// The wire's UUID rule here: lowercase and canonical, and never the zero UUID.
    public static func isCanonicalUUID(_ text: String) -> Bool {
        WindowPickerMessage.isLowercaseUUID(text) && text != zeroUUID
    }

    /// `offered` names nothing; `pending` names its consumed request; `granted` names both, distinctly.
    public var valid: Bool {
        guard version == Self.version else { return false }
        switch phase {
        case .offered:
            return request == nil && attachment == nil
        case .pending:
            return request.map(Self.isCanonicalUUID) == true && attachment == nil
        case .granted:
            guard let request, let attachment else { return false }
            return Self.isCanonicalUUID(request) && Self.isCanonicalUUID(attachment) && request != attachment
        }
    }
}

public struct ViewerModeState: Codable, Equatable, Sendable {
    public static let version = 1
    public struct MirrorInputPicture: Equatable, Sendable {
        public let picture: String
        public let control: String
        public let display: String
        public let space: String?
    }
    public let generation: String
    public let offered: [ViewerMode]
    public let active: ViewerMode?
    public let note: String?
    public let mirror: ViewerMirrorState?
    public let singleWindow: ViewerSingleWindow?
    /// AppShare's dedicated Terminal consent for this connection (`ViewerTerminalConsent`, above),
    /// only on a link whose hello said `terminalConsent` 1. Omission means the legacy Terminal flow.
    public let terminalConsent: ViewerTerminalConsent?

    public init(generation: String, offered: [ViewerMode], active: ViewerMode?, note: String? = nil,
                mirror: ViewerMirrorState? = nil, singleWindow: ViewerSingleWindow? = nil,
                terminalConsent: ViewerTerminalConsent? = nil) {
        self.generation = generation
        self.offered = offered
        self.active = active
        self.note = note
        self.mirror = mirror
        self.singleWindow = singleWindow
        self.terminalConsent = terminalConsent
    }

    public var mirrorPictureScope: String? {
        guard active == .mirror, WindowPickerMessage.isLowercaseUUID(generation) else { return nil }
        if let scope = mirror?.pictureScope { return mirror?.valid == true ? scope : nil }
        return generation
    }

    public var mirrorInputPicture: MirrorInputPicture? {
        guard let picture = mirrorPictureScope, let mirror, mirror.valid,
              mirror.canControl, mirror.inputPaused != true, let control = mirror.controlScope else { return nil }
        return MirrorInputPicture(picture: picture, control: control, display: mirror.display,
                                  space: mirror.spaces?.current)
    }

    public static func mirrorPictureScope(in list: WindowList, paired: Bool) -> String? {
        guard paired, list.scopedWindow == true, list.locked != true, list.offConsole != true,
              list.active == .desktop else { return nil }
        return list.viewerModes?.mirrorPictureScope
    }
}

/// A mode change is valid only for the exact offer on the authenticated connection.
public struct ViewerModeRequest: Codable, Equatable, Sendable {
    public let generation: String
    public let mode: ViewerMode
    public let display: String?
    public let control: Bool?
    public var fps: Int?
    /// AppShare: true marks the fps this device's viewport carries as its ceiling, so a host that
    /// adapts the stream rate may settle below it, never above. Nil or false keeps the legacy rule,
    /// the rate as sent. An older host ignores the key, and an older device sends none.
    public let autoFPS: Bool?
    public var maxStreamLongEdge: Int?
    public static let matchingDisplay = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"
    public var onlyDisplay: Bool?
    public var scope: String?
    public var w: Int?
    public var h: Int?

    public let singleWindow: Int?
    /// 1 (`ViewerTerminalConsent.version`): this request asks for the dedicated Terminal consent
    /// instead of a legacy Terminal activation. Only with `mode` terminal.
    public let terminalConsent: Int?
    /// AppShare: `MirrorControl.generation` on a whole-display Mirror ask. It means ask the Mac, never
    /// grant: it rides with `control:false` and an exact display, and an older host ignores it.
    public let mirrorControlConsent: Int?

    public init(generation: String, mode: ViewerMode, display: String? = nil, control: Bool? = nil,
                autoFPS: Bool? = nil, singleWindow: Int? = nil, terminalConsent: Int? = nil,
                mirrorControlConsent: Int? = nil) {
        self.singleWindow = singleWindow
        self.terminalConsent = terminalConsent
        self.mirrorControlConsent = mirrorControlConsent
        self.autoFPS = autoFPS
        self.generation = generation
        self.mode = mode
        self.display = display
        self.control = control
    }

    public static func parse(_ payload: Data) -> ViewerModeRequest? {
        guard payload.count <= 256, let request = try? JSONDecoder().decode(Self.self, from: payload),
              WindowPickerMessage.isLowercaseUUID(request.generation),
              request.mode == .mirror || (request.display == nil && request.control == nil),
              request.display.map(ViewerMirrorState.isDisplayID) ?? true,
              let fields = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return nil }
        if fields.keys.contains("onlyDisplay") || fields.keys.contains("scope") {
            guard Set(fields.keys) == ["generation", "mode", "display", "onlyDisplay", "scope"],
                  payload.filter({ $0 == 58 }).count == 5,
                  request.mode == .mirror, request.display == Self.matchingDisplay,
                  request.onlyDisplay != nil, let scope = request.scope,
                  ViewerMirrorState.isDisplayID(scope) else { return nil }
            return request
        }
        if fields.keys.contains("w") || fields.keys.contains("h") {
            guard request.mode == .mirror, request.control != true, request.mirrorControlConsent == nil,
                  request.display == Self.matchingDisplay, let w = request.w, let h = request.h,
                  (1...16384).contains(w), (1...16384).contains(h) else { return nil }
        }
        if request.fps != nil || request.maxStreamLongEdge != nil {
            guard request.mode == .mirror, let fps = request.fps, (24...120).contains(fps),
                  request.maxStreamLongEdge.map({ [1280, 1920, 2560, 3840].contains($0) }) ?? true else { return nil }
        }
        if fields.keys.contains("singleWindow") || request.singleWindow != nil {
            // This flat request has exactly three scalar fields. Reject nulls, duplicates,
            // client-selected sources and a marker attached to any other mode. Generation 2 is
            // the same exact shape with the exact-window marker 2.
            guard request.mode == .windows, request.singleWindow == 1 || request.singleWindow == 2,
                  Set(fields.keys) == ["generation", "mode", "singleWindow"],
                  payload.filter({ $0 == 58 }).count == 3,
                  let marker = request.singleWindow,
                  let text = String(data: payload, encoding: .utf8),
                  text.range(of: #""singleWindow"\s*:\s*\#(marker)\s*[,}]"#, options: .regularExpression) != nil else { return nil }
        }
        if fields.keys.contains("terminalConsent") || request.terminalConsent != nil {
            guard TerminalConsentRequest.valid(request, fields: fields, payload: payload) else { return nil }
        }
        if fields.keys.contains("mirrorControlConsent") || request.mirrorControlConsent != nil {
            // One exact ask: Mirror, an explicit false, one exact display, the current marker, no
            // nulls or duplicates. A true, a retarget or any other key is never the consent request.
            guard request.mode == .mirror, request.control == false,
                  request.mirrorControlConsent == MirrorControl.generation, request.singleWindow == nil,
                  request.display != nil,
                  Set(fields.keys) == ["generation", "mode", "display", "control", "mirrorControlConsent"],
                  payload.filter({ $0 == 58 }).count == 5,
                  let text = String(data: payload, encoding: .utf8),
                  text.range(of: #""mirrorControlConsent"\s*:\s*1\s*[,}]"#, options: .regularExpression) != nil else { return nil }
        }
        return request
    }
}

public enum MatchDisplay {
    public static let name = "Match this device"

    /// The exact marked Mirror Hello makes Match discoverable. Some marked clients still
    /// omit the pane size, so the host checks both dimensions before switching displays.
    public static func choices(_ displays: [ViewerMirrorState.Display], current: String,
                               mirrorControlConsent: Bool, canMatch: @autoclosure () -> Bool) -> [ViewerMirrorState.Display] {
        guard mirrorControlConsent, current != ViewerModeRequest.matchingDisplay,
              displays.count < ViewerMirrorState.maxDisplays,
              !displays.contains(where: { $0.id == ViewerModeRequest.matchingDisplay }),
              canMatch() else { return displays }
        return displays + [.init(id: ViewerModeRequest.matchingDisplay, name: name,
                                 role: ViewerMirrorState.Display.virtualRole)]
    }
}

/// Kind 216's flat Terminal request: `{"generation":"…","mode":"terminal","terminalConsent":1}` and
/// nothing else. The same rule as the existing `singleWindow` marker: exact fields, one scalar
/// each, no nulls, no display, no control, no client-chosen identifiers.
public enum TerminalConsentRequest {
    public static func valid(_ request: ViewerModeRequest, fields: [String: Any], payload: Data) -> Bool {
        guard request.mode == .terminal, request.terminalConsent == 1,
              request.singleWindow == nil, request.display == nil, request.control == nil,
              Set(fields.keys) == ["generation", "mode", "terminalConsent"],
              payload.filter({ $0 == 58 }).count == 3,
              let text = String(data: payload, encoding: .utf8),
              text.range(of: #""terminalConsent"\s*:\s*1\s*[,}]"#, options: .regularExpression) != nil else { return false }
        return true
    }
}


public struct WindowList: Codable {
    public var macName: String
    public var windows: [WindowInfo]
    public var active: StreamSource
    /// The host selects exactly one window locally; the viewer cannot choose sources.
    public var scopedWindow: Bool?
    /// 1 when this list is the catalog for a verified Virtual Desktop surface.
    public var virtualDesktop: Int? = nil
    /// The permission to switch within this share and the scope of its window input.
    public var scopedWindowSwitch: String?
    public var sessionCheck: Int?
    /// Whether the viewer requested images of the current share’s switchable sibling windows.
    /// Absent for a host or share that does not offer this viewer control.
    public var siblingWindowPreviews: Bool?
    /// Available for the recipient of a live scoped grant when the Mac has enabled adaptive cadence.
    public var scopedFrameRate: ScopedFrameRate?
    /// A one-shot note for a peer that negotiated live switching.
    public var scopedWindowSwitchFailed: Bool?
    public var scopedFieldFocus: Int?
    /// 1 grants literal terminal input for this approved window. 0 reports an unavailable iTerm2
    /// keyboard when requested, and only to a viewer that advertised `Hello.terminalInputFeedback` 1.
    public var terminalInput: Int?
    /// The paired peer can open a session in the Mac’s Terminal panel.
    public var macTerminal: Int?
    /// Negotiates detaching and replaying a paired viewer's running Mac terminal.
    public var macTerminalResume: Int?
    public var macTerminalPersistence: Int?
    /// File-transfer update controls are accepted on this paired AppShare connection.
    public var galaxyUpdate: Int?
    /// Paired viewers may check for an update installed by the Mac’s Apple device tools.
    public var appleUpdate: Int?
    public var hostFileReceive: Int?
    /// The exact upload grant for this connection, sent only to viewers that negotiated binding.
    public var uploadGrant: String?
    /// 1 on the live iTerm2 grant for the recipient whose hello carried `terminalKeyExtras` 1.
    public var terminalKeyExtras: Int?
    /// One exact editable field selected by the viewer through a scoped click. Omission revokes the token.
    public var scopedField: String?
    /// Kind 203's grant for that field while it is ready for inline edits (InlineFieldEdit.swift).
    /// Omission revokes it; an older device ignores the key and keeps using `scopedField`.
    public var inlineField: InlineFieldGrant?
    public var scopedFieldTap: Int?
    /// Opaque identifier for the current share, required on every tagged pointer.
    public var fieldTapScope: String?
    /// The direct tap that established the current verified inline or committed field grant.
    public var fieldTap: String?
    /// 1 (`ScopedSlider.generation`) beside `fieldTapScope`, only to the share's writing recipient whose hello said
    /// `scopedSlider` 1 and `scopedFieldTap` 1: kind 219 messages for that scope are live. Absent: none are.
    public var scopedSlider: Int?
    /// Random, picked once per launch of the host and the same in every list to every device: two
    /// connections whose lists carry the same one reach the same running host. A name cannot tell
    /// that (two Macs can share one, and mDNS renames neither when they share no link), and a
    /// device moving its session from AWDL to the network must not land on another Mac. Optional:
    /// nil from a host older than 2026-09-24, and an older device ignores the key.
    public var launchID: String?
    /// The host's version: Sill.app's CFBundleShortVersionString ("0.4.0"); nil from SillHost (no
    /// bundle) and from hosts before 2026-09-25. For later devices: which Mac to update, and to what
    /// (docs/update-notice-plan.md §14).
    public var hostVersion: String?
    /// The host's SillProtocol.current; nil from hosts before 2026-09-25, which speak 1. The JSON key
    /// is "protocol".
    public var `protocol`: Int?
    /// Which trackpad gestures this host takes (kind 28, Gesture.swift): 1 is the six of
    /// `TrackpadGesture.names`, each turned into the Mac's own shortcut. Nil from every host before
    /// 2026-09-27, to which a device sends no kind 28. A later generation of gestures says 2 and
    /// goes only to a host that says so.
    public var gestures: Int?
    /// Whether this host takes a two-finger pinch and turn as the Mac's own trackpad gestures
    /// (`InputEvent.magnify` and `InputEvent.rotate`, PinchGestures): 1 (`Pinch.generation`) takes both.
    /// Nil from every host before it: a device sends it neither, and its pinch zooms the picture there
    /// whatever its Pinch says. Not kind 28's four-finger `pinch` (TrackpadGesture), which `gestures`
    /// covers. A later generation says 2 and goes only to a host that says so. Set after the initializer,
    /// as `keyRepeat`.
    public var pinch: Int?
    /// What this host takes and sends of the clipboard (kind 32, Clipboard.swift): 1 is text
    /// (`ClipboardPolicy.generation`). Nil from every host before 2026-10-14, and from one whose Share
    /// clipboard with devices is off: a device sends no kind 32 to either. A later generation
    /// (images) says 2, and a device sends images only to a host that says so. An Int, as `gestures`:
    /// pull request #66's `Bool` (never released) does not decode here and becomes an Int as it
    /// rebases.
    public var clipboard: Int?
    /// Whether this host repeats a device's key held down (KeyRepeat, #162): 1 is a key repeated between
    /// its down and its up, after the Mac's own Delay Until Repeat and at its Key Repeat Rate, each repeat
    /// the key's down again with the autorepeat flag. Nil from every host before 2026-10-29: a device then
    /// types a hardware keyboard's characters through iPadOS's text system, as it always did (iPadOS
    /// repeats Delete and Space itself; sent as keys, a Mac that repeats none would type each once), and
    /// sends them as keys only to a host that says so (the device's KeyTyping). Set after the initializer,
    /// whose parameters stay as they were. Generation 2 also supports ISO Non-US # and Non-US backslash.
    public var keyRepeat: Int?
    /// What this host does when a device records the stream (#284, docs/recording-plan.md): 1 is its menu
    /// and its log saying that the device is recording, from the device's `ClientStats.recording`
    /// (`RecordingNotice.generation`). In every list, a locked Mac's too. Nil from every host before it,
    /// whose menu says nothing: a device records anyway, and its Settings say that Mac won't show it. Set
    /// after the initializer, as `keyRepeat`.
    public var recordings: Int?
    /// How many stops the Desktop has (DesktopDisplays: the Mac's displays, never Sill's own nor macOS's
    /// stand-in, one per mirror set), 2 or more, and which of them it shows, or comes back to while a
    /// window streams, counting from 1 in the cycle's order: 1 is the main display, then each display to
    /// its right as they sit, wrapping round (issue #91, docs/virtual-desktop-plan.md §1). A device's
    /// Desktop button then reads "Desktop 2", with a dot per stop while the Desktop streams, and a tap
    /// then sends kind 47 for the next. Left out with one stop, while the Mac is locked or another user
    /// is on its screen, and by every host before this, to which a device sends no kind 47. Set after the
    /// initializer, as `keyRepeat`.
    public var desktopDisplays: Int?
    public var desktopDisplay: Int?
    /// Each stop's name in that order (NSScreen's, "DELL U2723QE"; empty when it has none), for
    /// VoiceOver's value ("Display 2 of 3, DELL U2723QE") and, later, a list to choose from (PR #296's).
    /// With `desktopDisplays` only.
    public var desktopDisplayNames: [String]?
    /// This Mac shows nothing of itself to devices (the host's LockPolicy, docs/locked-mac-plan.md): its
    /// screen is locked, or another user, the login window or nobody is on its console. True, with no
    /// windows and no `clipboard` in the list, while the host streams a placeholder (a black frame) and
    /// sends no thumbnail, icon, app list, sound, clipboard, pointer or cursor shape. Left out otherwise,
    /// and by every host before 2026-10-31, whose lists are what they were. A device covers its stream
    /// and says why (`LockedMac`). Set after the initializer, as `keyRepeat`.
    public var locked: Bool?
    /// With `locked`: true while this Mac's console is not this session's (another user's session, the
    /// login window, or none), left out while its own screen is locked. A device words its cover by it:
    /// nothing typed reaches the Mac then (`LockedMac.Why`).
    public var offConsole: Bool?
    /// With `locked` and `offConsole`: true while the Mac shows this session anyway, its user's switch Show
    /// this account while another user is on the screen on (docs/off-console-plan.md, issue #316): the list
    /// has its windows, the Mac streams this session's own desktop or a window picked, to look at, and nothing
    /// a device sends acts on it. Sent only to a device whose hello said it shows it (`Hello.offConsoleView`),
    /// left out otherwise and by every host before. A device keeps the picture, covers nothing and says what it
    /// is (`LockedMac.viewLine`).
    public var offConsoleView: Bool?
    /// What this host takes of a device's microphone (kind 48, Microphone.swift; #191's field): 1 is
    /// generation 1 (`MicrophoneCodec.generation`: AAC-ELD mono, the three types' layouts), from paired
    /// sessions, answered by kind 16's `microphone`; 0 is a Mac that has the receiving side with its Use iPhone
    /// and iPad microphones off or Sill Microphone not set up, to which a device sends no kind 48 but whose row
    /// says why. Left out by every host before, by the CLI (which cannot feed Sill Microphone), and while the
    /// Mac is locked or another user is on its screen (`LockPolicy.list`): a device sends no kind 48 to any of
    /// them. A later generation says 2 and goes only to a device that says so. Set after the initializer, as
    /// `keyRepeat`.
    public var microphone: Int?
    /// Identity of the specific share permitted to use this device's microphone.
    public var scopedMic: String?
    /// Display-only setup status for the active share, sent to a viewer that opts in with its hello.
    public var scopedMicSetup: String?
    /// AppShare: this session may choose the shared window (kind 202, WindowPickerState below), with no approval
    /// at the Mac. Sent only to a paired session of a one-window Mac while unlocked; a device sends no kind 202
    /// without it.
    public var windowPicker: WindowPickerState?
    public var viewerModes: ViewerModeState?
    /// AppShare: 1 when this host serves its Dock's apps (kind 218, MacDock.swift) to this session: paired,
    /// encrypted, local, with a viewer mode and the window picker, while unlocked. A device sends no kind 218 without it.
    public var macDock: Int?
    /// AppShare: the Mac's consent to send the approved window's app sound (kind 43) to this session: the grant's
    /// token (a lowercase UUID), equal to `AudioFormat.grant` of the sound it may play. Sent only to the grant's
    /// recipient whose hello said `scopedAudio` 1, only while the grant includes the app's sound and the Mac is
    /// unlocked. Absent or changed: the device stops and flushes what it holds at once.
    public var scopedAudio: String?
    public var mirrorAudio: MirrorAudioState?
    /// AppShare: 1 when this host fits the shared window to a device's usable content area (`Viewport.fitSharedWindow`),
    /// in logical points, per paired connection, putting the window back on stop or switch. Sent on every scoped list
    /// to a paired session (waiting or active) while unlocked; a device sets `fitSharedWindow` only after reading it.
    public var scopedViewport: Int?
    /// AppShare: 1 when this host scrolls the shared window continuously and in proportion (both axes) from that
    /// connection's `InputEvent.scroll` deltas, as `Hello.scopedScroll` describes. Sent on scoped lists only to a paired
    /// session whose own hello said `scopedScroll` 1, while unlocked; a device keeps its one page per swipe without it.
    public var scopedScroll: Int?
    /// AppShare: the one divider of the shared window a device may drag live (kind 205), with its token. Sent on scoped
    /// lists only to the writing-granted recipient whose hello said `scopedDivider` 1, while unlocked and while the
    /// divider is verified and measured fresh; absent otherwise. Absent or another token: the device stops any stroke.
    public var scopedDivider: ScopedDivider?
    /// AppShare: the sign-in offer at this user's own locked Mac (kind 206, ScreenSignIn.swift), a lowercase UUID. Sent
    /// only on a locked list (`locked` true, `offConsole` absent) to the paired, encrypted session whose hello said
    /// `screenSignIn` 1; it names that connection and that lock, and changes or goes with either. Absent: no sign-in,
    /// and a device closes one under way.
    public var screenSignIn: String?
    /// Available only alongside this connection's current sign-in offer.
    public var screenSignInDisplay: Int?
    /// An opt-in foreground one-window handoff is available with this interactive offer.
    public var screenSignInHandoff: Int?
    /// Fixed availability status ("busy", "limit" or "cooldown") on an eligible locked list without an offer.
    /// Sent only after `Hello.screenSignInFeedback` 1 alongside the base sign-in capability.
    public var screenSignInStatus: String?

    /// Whether this host takes an Apple Pencil as a pen (kind 45, Pen.swift): 1 is `PenInput`'s six
    /// phases, posted with a tablet pen's pressure and tilt. Nil from every host before
    /// 2026-10-13, to which a device sends the Pencil as kind 8, the mouse. A later generation says
    /// 2 and goes only to a host that says so.
    public var pencil: Int?

    /// Whether this host applies kind 8's optional pen fields (`PointerPen`) to the pointer event it
    /// posts: 1 is PointerTilt.generation. Nil from a host before it, which a device must send no pen
    /// fields to. Set after the initializer, as `pinch`.
    public var pointerTilt: Int?

    /// 1 when this host sends kind 224 (`CaptureGeometry`) to this connection, because its hello said
    /// `captureGeometry` 1: the shared window's canvas, W inside it and its companions, each with a
    /// generation a device stamps its taps by (issue #340). Absent from a host that does not, which a
    /// device reads as no geometry.
    public var captureGeometry: Int?

    public init(macName: String, windows: [WindowInfo], active: StreamSource, launchID: String? = nil,
                hostVersion: String? = nil, protocol: Int? = nil, gestures: Int? = nil, clipboard: Int? = nil,
                pencil: Int? = nil) {
        self.macName = macName; self.windows = windows; self.active = active; self.launchID = launchID
        self.hostVersion = hostVersion; self.protocol = `protocol`; self.gestures = gestures
        self.clipboard = clipboard
        self.pencil = pencil
    }
}

/// A locked Mac on the device (`WindowList.locked`, `offConsole`; docs/locked-mac-plan.md): why, the one
/// line the Apps drawer and the Settings panel's header show where the Mac's windows would be, and the
/// cover over the stream (`Shade`) with its words, which VoiceOver reads as they are. Pure; checked with
/// the host's rule (Tests/checks/lock-policy).
public enum LockedMac {
    /// Why a Mac's list says `locked`: its own screen is locked, or it is switched to another user (or
    /// to the login window).
    public enum Why: Equatable, Sendable { case screenLocked, otherUser }

    /// Why `list` says locked; nil for a list that does not (every host before 2026-10-31's).
    public static func why(_ list: WindowList) -> Why? {
        guard list.locked == true else { return nil }
        return list.offConsole == true ? .otherUser : .screenLocked
    }

    /// What covers the stream: the Mac locked, then, after the unlock, until its picture comes back.
    public enum Shade: Equatable, Sendable {
        case locked(Why)
        case unlocking
    }

    /// The cover after a window list that says `why` (nil: not locked): the Mac switched to another user
    /// while it says so; this session's own screen locked shows no cover, since the Mac streams its lock
    /// screen (`LockPolicy.lockScreenStreams`); after a cover, "Unlocking…" until the next keyframe
    /// (`shade(_:frameIsKeyframe:)`, the lock screen's or the window's); else none.
    public static func shade(_ was: Shade?, list why: Why?) -> Shade? {
        if why == .otherUser { return .locked(.otherUser) }
        return was == nil ? nil : .unlocking
    }

    /// The cover after a frame: a keyframe ends "Unlocking…" (the picture is back); nothing else does.
    public static func shade(_ was: Shade?, frameIsKeyframe: Bool) -> Shade? {
        was == .unlocking && frameIsKeyframe ? nil : was
    }

    /// How long "Unlocking…" waits for the picture at most before it goes anyway.
    public static let unlockingTimeout: Double = 4

    // MARK: The off-console view (docs/off-console-plan.md)

    /// What this device says in its hello (`Hello.offConsoleView`): it shows a Mac's off-console view.
    public static let viewGeneration = 1

    /// Whether `list` is the off-console view's: this session's own desktop and windows, to look at.
    public static func view(_ list: WindowList) -> Bool {
        list.locked == true && list.offConsole == true && list.offConsoleView == true
    }

    /// Whether the stream is covered (and its picture cleared once, as it comes): only for a Mac off console
    /// that shows nothing of itself; the off-console view's picture is live.
    public static func covers(_ why: Why?, view: Bool) -> Bool { why == .otherUser && !view }

    /// The cover after a window list, the off-console view's included: none for it (its picture is live),
    /// else as `shade(_:list:)`.
    public static func shade(_ was: Shade?, list why: Why?, view: Bool) -> Shade? {
        if view, why == .otherUser { return nil }
        return shade(was, list: why)
    }

    /// The line over the stream while the off-console view lasts (where the link's line goes), three lines at
    /// most; VoiceOver hears it once as it comes.
    public static let viewLine = "Your account’s own desktop, not this Mac’s screen. Taps and keys reach it once your account is back on the screen."

    /// The Settings panel's header and the Apps drawer, above its open apps, in the off-console view.
    public static let viewPanelLine = "Another user is on this Mac’s screen. You’re seeing your account’s own desktop and windows, not the screen. Taps, keys and opening apps wait until your account is back on it."

    /// What VoiceOver hears after a dimmed Aa's name and value in the off-console view (no window is sized).
    public static let viewTextScaleHint = "Available once your account is back on this Mac’s screen."

    /// The Apps drawer's and the Settings panel's line, where the Mac's windows would be. Another user's
    /// is the cover's title and line together, in Noah's words (2026-11-02), with no Mac's name in them.
    public static func line(mac: String, why: Why) -> String {
        switch why {
        case .screenLocked: return "\(name(mac)) is locked. Unlock it to see its windows."
        case .otherUser: return "Another user started controlling this Mac. Log in to your account to reactivate screen sharing with AppShare."
        }
    }

    /// The cover's title. Another user's is Noah's words (2026-11-02: "Keep the current overlay, change the
    /// text to …"), with no Mac's name in them.
    public static func title(mac: String, shade: Shade) -> String {
        switch shade {
        case .locked(.screenLocked): return "\(name(mac)) is locked"
        case .locked(.otherUser): return "Another user started controlling this Mac."
        case .unlocking: return "Unlocking…"
        }
    }

    /// The cover's line under its title. `paired`: this session's key is the Mac's (its settings state's
    /// `sessionPaired`; nil before it has said): only then do keys typed here reach a locked screen.
    /// Another user's, Noah's words too, is the same either way: nothing typed here reaches that session.
    public static func detail(shade: Shade, paired: Bool?) -> String? {
        switch shade {
        case .locked(.screenLocked):
            return paired == true ? "To unlock it from here, type its password and press Return. Its windows come back once it is unlocked."
                                  : "Its windows come back once it is unlocked."
        case .locked(.otherUser):
            return "Log in to your account to reactivate screen sharing with AppShare."
        case .unlocking:
            return nil
        }
    }

    private static func name(_ mac: String) -> String { mac.isEmpty ? "The Mac" : mac }
}

public struct LaunchApp: Codable {
    public var bundleID: String
    public init(bundleID: String) { self.bundleID = bundleID }
}

/// Client → host: what the bar's long-press menu asks of a window, the three traffic lights.
public struct WindowCommand: Codable {
    public enum Action: String, Codable { case close, minimize, fullScreen }
    public var id: UInt32
    public var action: Action
    public init(id: UInt32, action: Action) { self.id = id; self.action = action }
}

/// JSON payloads. Everything here is small and infrequent; frames never go through JSON.
public enum Wire {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}

/// Binary image payloads: a key, then the image bytes.
public enum ImageBlob {
    /// windowID(4, BE) + JPEG
    public static func encodeThumbnail(windowID: UInt32, jpeg: Data) -> Data {
        var d = Data(capacity: 4 + jpeg.count)
        d.appendBigEndian(windowID)
        d.append(jpeg)
        return d
    }
    public static func decodeThumbnail(_ d: Data) -> (windowID: UInt32, jpeg: Data)? {
        guard d.count > 4 else { return nil }
        return (d.readBigEndian(UInt32.self, at: 0), d.subdata(in: (d.startIndex + 4)..<d.endIndex))
    }

    /// Scoped previews carry the exact live UUID before the existing thumbnail payload.
    public static let sessionThumbnailMaxBytes = 65_536

    public static func encodeSessionThumbnail(scope: UUID, windowID: UInt32, jpeg: Data) -> Data? {
        guard !jpeg.isEmpty, jpeg.count <= sessionThumbnailMaxBytes - 40 else { return nil }
        return Data(scope.uuidString.lowercased().utf8) + encodeThumbnail(windowID: windowID, jpeg: jpeg)
    }

    public static func decodeSessionThumbnail(_ d: Data) -> (scope: String, windowID: UInt32, jpeg: Data)? {
        guard d.count > 40, d.count <= sessionThumbnailMaxBytes,
              let scope = String(data: d.prefix(36), encoding: .ascii),
              UUID(uuidString: scope)?.uuidString.lowercased() == scope,
              let thumbnail = decodeThumbnail(Data(d.dropFirst(36))) else { return nil }
        return (scope, thumbnail.windowID, thumbnail.jpeg)
    }

    /// bundleIDLength(2, BE) + bundleID UTF-8 + PNG
    public static func encodeIcon(bundleID: String, png: Data) -> Data {
        let id = Data(bundleID.utf8)
        var d = Data(capacity: 2 + id.count + png.count)
        d.appendBigEndian(UInt16(id.count))
        d.append(id)
        d.append(png)
        return d
    }
    public static func decodeIcon(_ d: Data) -> (bundleID: String, png: Data)? {
        guard d.count > 2 else { return nil }
        let len = Int(d.readBigEndian(UInt16.self, at: 0))
        guard d.count > 2 + len else { return nil }
        let idStart = d.startIndex + 2
        guard let id = String(data: d.subdata(in: idStart..<(idStart + len)), encoding: .utf8) else { return nil }
        return (id, d.subdata(in: (idStart + len)..<d.endIndex))
    }
}

// MARK: AppShare device-side window choice

/// AppShare's device-side window choice (kind 202, `WindowList.windowPicker`). Only a paired, pinned
/// session of an unlocked Mac in one-window mode is offered it: pairing itself authorizes choosing an app
/// (Alex, 2026-11-21), so a request is answered with the list at once, with no approval at the Mac. A
/// device sends kind 202 only to a host whose window list carries `windowPicker` version 1; an older
/// device ignores the key. Paging (`page`, `pageCount`), `Choice.detail` and `note` are optional additions
/// of version 1: a device that knows none of them sees the first 48 choices and picks as before.
public struct WindowPickerState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case available, pending, ready, denied
    }

    public struct Choice: Codable, Equatable, Sendable {
        /// Lowercase opaque UUID, new for each offer. Never a CGWindowID.
        public var id: String
        public var app: String
        public var title: String
        /// Optional: "window" (one exact window) or "app" (a running app instance with no window to list,
        /// or a hidden one, shown on pick). A plain string, so an older device never fails to decode it.
        public var kind: String?
        /// Optional lowercase opaque UUID of the running app instance (process and launch), the same on every
        /// choice of that instance within one offer and new for each offer.
        public var appID: String?
        /// Optional short state of a choice that is not a window on screen now: "Minimized", "Hidden" or
        /// "No open window". Omitted for a window on screen.
        public var detail: String?
        /// One base64 PNG on the first choice of an app on this page, only after the viewer opts in.
        public var iconPNG: String?
        /// Optional stable macOS bundle identifier for recent-app suggestions; never replaces the
        /// ephemeral per-offer `id` or `appID`.
        public var bundleID: String?
        /// 1 when this choice opens on the Mac's approved Virtual Desktop. Omitted otherwise, so an
        /// older device keeps the choice it already understood.
        public var virtualDesktop: Int?
        /// With `mirrorFocus`, this exact window can be restored and its desktop shown in Mirror.
        public var mirrorFocusable: Bool?
        public init(id: String, app: String, title: String, kind: String? = nil, appID: String? = nil,
                    detail: String? = nil, iconPNG: String? = nil, bundleID: String? = nil, virtualDesktop: Int? = nil,
                    mirrorFocusable: Bool? = nil) {
            self.id = id; self.app = app; self.title = title; self.kind = kind; self.appID = appID
            self.detail = detail; self.iconPNG = iconPNG; self.bundleID = bundleID.flatMap(Self.validBundleID)
            self.virtualDesktop = virtualDesktop
            self.mirrorFocusable = mirrorFocusable
        }

        private enum CodingKeys: String, CodingKey {
            case id, app, title, kind, appID, detail, iconPNG, bundleID, virtualDesktop, mirrorFocusable
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            app = try values.decode(String.self, forKey: .app)
            title = try values.decode(String.self, forKey: .title)
            kind = try values.decodeIfPresent(String.self, forKey: .kind)
            appID = try values.decodeIfPresent(String.self, forKey: .appID)
            detail = try values.decodeIfPresent(String.self, forKey: .detail)
            // A malformed optional icon or bundle ID must not take away the choice.
            let encoded = try? values.decode(String.self, forKey: .iconPNG)
            iconPNG = encoded.flatMap { $0.utf8.count <= WindowPickerIcon.maxEncodedBytes ? $0 : nil }
            let rawBundleID = try? values.decode(String.self, forKey: .bundleID)
            bundleID = rawBundleID.flatMap(Self.validBundleID)
            let marked = try? values.decode(Int.self, forKey: .virtualDesktop)
            virtualDesktop = marked == 1 ? 1 : nil
            mirrorFocusable = try? values.decode(Bool.self, forKey: .mirrorFocusable)
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(app, forKey: .app)
            try values.encode(title, forKey: .title)
            try values.encodeIfPresent(kind, forKey: .kind)
            try values.encodeIfPresent(appID, forKey: .appID)
            try values.encodeIfPresent(detail, forKey: .detail)
            try values.encodeIfPresent(iconPNG, forKey: .iconPNG)
            try values.encodeIfPresent(bundleID, forKey: .bundleID)
            try values.encodeIfPresent(virtualDesktop, forKey: .virtualDesktop)
            try values.encodeIfPresent(mirrorFocusable, forKey: .mirrorFocusable)
        }

        public static func validBundleID(_ value: String) -> String? {
            guard !value.isEmpty, value.utf8.count <= 256,
                  value.unicodeScalars.allSatisfy({
                      ($0.value >= 0x30 && $0.value <= 0x39) ||
                      ($0.value >= 0x41 && $0.value <= 0x5A) ||
                      ($0.value >= 0x61 && $0.value <= 0x7A) ||
                      $0 == "." || $0 == "-" || $0 == "_" || $0 == "+"
                  }) else { return nil }
            return value
        }

        public static let windowKind = "window", appKind = "app", reopenKind = "reopen"
        public static let installedKind = "installed"
        public static let reopenDetail = "Closed · Open & share"
        public static let installedDetail = "Open & share"
        public static let minimizedDetail = "Minimized"
        public static let offscreenDetail = "Off-screen"

        public func permitsPreview(offscreen: Bool) -> Bool {
            kind == Self.windowKind && (detail == nil ||
                (offscreen && (detail == Self.minimizedDetail || detail == Self.offscreenDetail)))
        }
    }

    public static let version = 1
    public static let reopenLastVersion = 1
    public static let allAppsVersion = 1
    public static let previewsVersion = 1
    public static let windowPreviewsVersion = 1
    public static let offscreenPreviewsVersion = 1
    public static let mirrorFocusVersion = 1
    public static let installedCatalog = "installed"
    /// Choices on one page.
    public static let maxChoices = 48
    /// Pages in one offer: an offer lists at most `maxChoices * maxPages` choices.
    public static let maxPages = 10
    public static let maxTitle = 256
    public static let maxApp = 128
    public static let maxDetail = 32
    public static let maxNote = 160

    /// A choice from the waiting screen can complete on this socket. A choice made while
    /// sharing a window waits for the handoff, even if a sibling becomes active first.
    public static func endsWaitingChoice(source: StreamSource, macID: String?, launchID: String?,
                                         currentMacID: String?, list: WindowList) -> Bool {
        guard source == .none else { return false }
        if let currentMacID, currentMacID != macID { return true }
        if let launchID, let current = list.launchID, current != launchID { return true }
        if case .window = list.active { return list.scopedWindow == true && list.locked != true }
        return false
    }

    public var version: Int
    public var state: Phase
    /// Lowercase UUID, only while `state` is ready.
    public var offer: String?
    public var choices: [Choice]?
    /// Only while ready, and only from a host that pages: this page (0-based) of the offer's fixed list.
    public var page: Int?
    /// Only while ready, with `page`: how many pages the offer's list has (at least 1).
    public var pageCount: Int?
    /// Optional, with `denied`: why the last pick could not be shown (a privacy-safe sentence).
    public var note: String?
    /// App icon format supported by the host, including when the picker is available.
    public var icons: Int?
    /// Reopen-last-shared-app format supported by the host (`1`), including when the picker is available.
    public var reopenLast: Int?
    /// Host supports on-demand static Running App previews bound to the live picker offer.
    public var previews: Int?
    /// Host can return a preview for each eligible window after the viewer opts in.
    public var windowPreviews: Int?
    /// The host can attempt exact window captures for off-screen and minimized choices on request.
    public var offscreenPreviews: Int?
    /// A Control-authorized Mirror gesture can focus an exact on-screen window from this offer.
    public var mirrorFocus: Int?
    /// Scoped installed-app catalog capability. The running picker remains the default.
    public var allApps: Int?
    /// The installed catalog is named only while its lookup or offer is current.
    public var catalog: String?
    /// Search over the ready offer's snapshot (`1`).
    public var search: Int?
    /// The current filter, including an empty string after clearing it.
    public var query: String?

    public init(state: Phase, offer: String? = nil, choices: [Choice]? = nil, page: Int? = nil,
                pageCount: Int? = nil, note: String? = nil, icons: Int? = nil, reopenLast: Int? = nil,
                allApps: Int? = nil, catalog: String? = nil, search: Int? = nil, query: String? = nil,
                previews: Int? = nil, windowPreviews: Int? = nil, offscreenPreviews: Int? = nil,
                mirrorFocus: Int? = nil) {
        self.previews = previews
        self.windowPreviews = windowPreviews
        self.offscreenPreviews = offscreenPreviews
        self.mirrorFocus = mirrorFocus
        self.version = Self.version; self.state = state; self.offer = offer; self.choices = choices
        self.page = page; self.pageCount = pageCount; self.note = note; self.icons = icons
        self.reopenLast = reopenLast
        self.allApps = allApps
        self.catalog = catalog
        self.search = search
        self.query = query
    }
}

/// One small, transparent PNG per app per page. The fixed size bounds decoded image memory as
/// well as wire bytes. Check the PNG signature and IHDR before handing the bytes to an image decoder.
public enum WindowPickerIcon {
    public static let version = 1
    public static let pixels = 56
    public static let maxPNGBytes = 13 * 1024
    public static let maxEncodedBytes = ((maxPNGBytes + 2) / 3) * 4
    private static let header: [UInt8] = [
        137, 80, 78, 71, 13, 10, 26, 10,
        0, 0, 0, 13, 73, 72, 68, 82, // IHDR length and chunk type
        0, 0, 0, UInt8(pixels), 0, 0, 0, UInt8(pixels)
    ]

    public static func encode(_ png: Data) -> String? {
        isBoundedPNG(png) ? png.base64EncodedString() : nil
    }

    public static func png(_ encoded: String) -> Data? {
        guard encoded.utf8.count <= maxEncodedBytes, let data = Data(base64Encoded: encoded),
              isBoundedPNG(data) else { return nil }
        return data
    }

    private static func isBoundedPNG(_ data: Data) -> Bool {
        data.count <= maxPNGBytes && data.starts(with: header)
    }
}

/// Kind 202, device → host: `{"action":"request"}` (optionally `"page":N`, 0-based, and the `"offer"` it
/// pages) or `{"action":"choose","offer":…,"id":…}`. A request naming the session's live ready offer gets
/// that page of the same snapshot; any other request gets a fresh list at `page` (or 0).
public struct WindowPickerMessage: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case request, choose, cancelPreviews }
    public static let maxPayloadBytes = 512
    public static let maxQueryBytes = 128

    public var action: Action
    public var offer: String?
    public var id: String?
    public var page: UInt?
    /// The viewer understands format 1, as advertised in a prior list. A fresh request opts in for its offer.
    public var icons: Bool?
    /// The viewer opts in to receiving this pairing's single verified closed last-shared app choice on page 0.
    public var reopenLast: Bool?
    public var previews: Bool?
    public var windowPreviews: Bool?
    public var offscreenPreviews: Bool?
    /// A fresh request for the installed catalog instead of the running catalog.
    public var allApps: Bool?
    /// Filters only the named live offer. Omit on page turns and send an empty string to clear.
    public var query: String?

    public init(action: Action, offer: String? = nil, id: String? = nil, page: UInt? = nil, icons: Bool? = nil,
                reopenLast: Bool? = nil, allApps: Bool? = nil, query: String? = nil, previews: Bool? = nil,
                windowPreviews: Bool? = nil, offscreenPreviews: Bool? = nil) {
        self.action = action; self.offer = offer; self.id = id; self.page = page; self.icons = icons
        self.reopenLast = reopenLast
        self.allApps = allApps
        self.query = query
        self.previews = previews
        self.windowPreviews = windowPreviews
        self.offscreenPreviews = offscreenPreviews
    }

    /// Decodes a bounded payload, rejecting a choose without two lowercase UUIDs and a page past the cap.
    public static func parse(_ payload: Data) -> WindowPickerMessage? {
        guard payload.count <= maxPayloadBytes,
              let message = try? JSONDecoder().decode(WindowPickerMessage.self, from: payload) else { return nil }
        switch message.action {
        case .request:
            if let page = message.page, page >= UInt(WindowPickerState.maxPages) { return nil }
            if let offer = message.offer, !isLowercaseUUID(offer) { return nil }
            if message.allApps != nil && (message.offer != nil || (message.page ?? 0) != 0) { return nil }
            if let query = message.query, message.offer == nil || !isValidQuery(query) { return nil }
            if message.previews != nil && (message.offer != nil || message.allApps == true || (message.page ?? 0) != 0) { return nil }
            if let windowPreviews = message.windowPreviews, !windowPreviews || message.previews != true { return nil }
            if let offscreen = message.offscreenPreviews, !offscreen || message.windowPreviews != true { return nil }
            return message
        case .choose:
            guard message.reopenLast == nil, message.allApps == nil, message.query == nil, message.previews == nil,
                  message.windowPreviews == nil, message.offscreenPreviews == nil,
                  let offer = message.offer, let id = message.id,
                  isLowercaseUUID(offer), isLowercaseUUID(id) else { return nil }
            return message
        case .cancelPreviews:
            guard message == Self(action: .cancelPreviews) else { return nil }
            return message
        }
    }

    public static func isValidQuery(_ query: String) -> Bool {
        query.utf8.count <= maxQueryBytes && query.pickerBounded(maxQueryBytes) == query
    }

    /// The exact-window choice of generation 2: `{"action":"choose","offer":R,"id":chosenID}` and
    /// nothing else, one scalar each. No page, icons, previews or filter rides it.
    public static func parseExactChoice(_ payload: Data) -> WindowPickerMessage? {
        guard payload.count <= maxPayloadBytes,
              payload.filter({ $0 == 58 }).count == 3,
              let message = parse(payload), message.action == .choose,
              message.icons == nil, message.page == nil,
              let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              Set(object.keys) == ["action", "offer", "id"] else { return nil }
        return message
    }

    /// Only the dedicated v2 link understands this action. The rotated generation witnesses
    /// receipt of the frozen list; the offer alone is known before enumeration.
    public static func parseExactIcons(_ payload: Data) -> (offer: String, generation: String)? {
        guard payload.count <= maxPayloadBytes, payload.filter({ $0 == 58 }).count == 4,
              let fields = try? JSONSerialization.jsonObject(with: payload) as? [String: String],
              fields.count == 4, fields["action"] == "artwork", fields["kind"] == "icon",
              let offer = fields["offer"], let generation = fields["generation"], offer != generation,
              ViewerMirrorState.isDisplayID(offer), ViewerMirrorState.isDisplayID(generation) else { return nil }
        return (offer, generation)
    }

    /// The still ask for one drawn row: `{"action":"artwork","kind":"still","offer":O,"generation":G,
    /// "choice":C}`, exactly five string keys, all canonical, distinct UUIDs. Whether C is a choice
    /// of the frozen list is the session's to know, not the wire's.
    public static func parseExactStill(_ payload: Data) -> (offer: String, generation: String, choice: String)? {
        guard payload.count <= maxPayloadBytes, payload.filter({ $0 == 58 }).count == 5,
              let fields = try? JSONSerialization.jsonObject(with: payload) as? [String: String],
              fields.count == 5, fields["action"] == "artwork", fields["kind"] == "still",
              let offer = fields["offer"], let generation = fields["generation"], let choice = fields["choice"],
              offer != generation, choice != offer, choice != generation,
              ViewerMirrorState.isDisplayID(offer), ViewerMirrorState.isDisplayID(generation),
              ViewerMirrorState.isDisplayID(choice) else { return nil }
        return (offer, generation, choice)
    }

    public static func isLowercaseUUID(_ text: String) -> Bool {
        guard text.count == 36, let uuid = UUID(uuidString: text) else { return false }
        return uuid.uuidString.lowercased() == text
    }
}

/// Dedicated v2 kind 215. The ordinary picker's JPEG codec is deliberately separate.
public enum ExactWindowIcon {
    public static let pixels = 96
    public static let maxPNGBytes = 16_384
    /// Every artwork payload of one list together, icons and stills.
    public static let maxTotalBytes = 262_144

    public static func encode(offer: String, choice: String, png: Data) -> Data? {
        guard ViewerMirrorState.isDisplayID(offer), ViewerMirrorState.isDisplayID(choice), offer != choice,
              png.count <= maxPNGBytes, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        return Data((offer + choice).utf8) + png
    }
}

/// Dedicated v2 kind 215 for a still: the same 72 ASCII id bytes, then a bounded JPEG. The magic
/// decides the kind (PNG is an icon, JPEG a still), so no new kind number or length field is needed.
public enum ExactWindowStill {
    /// The icon's per-image cap: a 208x132 picture is a few KiB.
    public static let maxJPEGBytes = 16_384

    public static func encode(offer: String, choice: String, jpeg: Data) -> Data? {
        guard ViewerMirrorState.isDisplayID(offer), ViewerMirrorState.isDisplayID(choice), offer != choice,
              jpeg.count <= maxJPEGBytes, jpeg.starts(with: [0xff, 0xd8, 0xff]) else { return nil }
        return Data((offer + choice).utf8) + jpeg
    }
}

extension String {
    /// A privacy-safe picker label: at most `limit` Unicode code points, without control characters, line or paragraph separators, or the
    /// bidirectional embeddings, overrides and isolates (U+202A–U+202E, U+2066–U+2069) that could reorder
    /// what the device shows. Other text, right-to-left scripts, marks and emoji included, is kept; a cut
    /// falls between whole characters and ends in "…".
    package func pickerBounded(_ limit: Int) -> String {
        let clean = String(String.UnicodeScalarView(unicodeScalars.filter {
            $0.properties.generalCategory != .control && !(0x2028...0x202E).contains($0.value)
                && !(0x2066...0x2069).contains($0.value)
        }))
        guard limit > 0 else { return "" }
        guard clean.unicodeScalars.count > limit else { return clean }
        var out = "", used = 0
        for character in clean {
            let size = character.unicodeScalars.count
            guard used + size <= limit - 1 else { break }
            out.append(character)
            used += size
        }
        return out + "…"
    }
}

extension WindowPickerState.Choice {
    public static func bounded(id: UUID, app: String, title: String, kind: String? = nil, appID: UUID? = nil,
                               detail: String? = nil, bundleID: String? = nil) -> Self {
        .init(id: id.uuidString.lowercased(), app: app.pickerBounded(WindowPickerState.maxApp),
              title: title.pickerBounded(WindowPickerState.maxTitle), kind: kind,
              appID: appID?.uuidString.lowercased(),
              detail: detail.map { $0.pickerBounded(WindowPickerState.maxDetail) },
              bundleID: bundleID)
    }
}

/// Kind 215: two lowercase UUIDs (offer, choice) followed by a bounded JPEG.
public struct PickerPreview: Sendable {
    public static let maxBytes = 65_536
    /// Overall traffic budget for a viewer's one fresh preview request.
    public static let maxOfferBytes = 96 * maxBytes
    public let offer: String
    public let choice: String
    public let jpeg: Data

    public static func encode(offer: UUID, choice: UUID, jpeg: Data) -> Data? {
        guard jpeg.count <= maxBytes - 72, jpeg.starts(with: [0xff, 0xd8]) else { return nil }
        var payload = Data((offer.uuidString.lowercased() + choice.uuidString.lowercased()).utf8)
        payload.append(jpeg)
        return payload
    }

    public static func decode(_ payload: Data) -> Self? {
        guard (74...maxBytes).contains(payload.count),
              let offer = String(data: payload.prefix(36), encoding: .ascii),
              let choice = String(data: payload.dropFirst(36).prefix(36), encoding: .ascii),
              WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(choice),
              payload.dropFirst(72).starts(with: [0xff, 0xd8]) else { return nil }
        return .init(offer: offer, choice: choice, jpeg: Data(payload.dropFirst(72)))
    }
}

extension WindowPickerState {
    /// A note bounded like a label.
    public static func boundedNote(_ text: String) -> String { text.pickerBounded(maxNote) }
}

/// Negotiated in the live primary display list, without widening the marked Hello.
public struct MirrorAudioState: Codable, Sendable {
    public enum Phase: String, Codable, Sendable { case off, pending, on, denied, unavailable }
    /// Sent once to the phone that just lost the microphone; no other value exists.
    public enum MicNotice: String, Codable, Sendable { case replaced }
    public var version = 1
    public var scope: String
    public var sound: Phase = .off
    public var mic: Phase = .off
    public var soundRequest: String?
    public var micRequest: String?
    public var micNotice: MicNotice?

    public init(scope: String) { self.scope = scope }
}

public struct MirrorAudioRequest: Decodable, Sendable {
    public enum Feature: String, Decodable, Sendable {
        case sound, mic
        /// The session mic button's exact commands, carried by this same control.
        case microphoneArm = "microphone.arm"
        case microphoneDisarm = "microphone.disarm"
    }
    public let scope: String
    public let request: String
    public let feature: Feature
    public let enabled: Bool
}
