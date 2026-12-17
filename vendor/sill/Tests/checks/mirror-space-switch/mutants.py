"""Mutants of the approved Space switch: the wire marker, the strict request, the start and the
resume rule, and the session's suspension. Each is one rule the old checks never see."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

W = "Sources/StreamProtocol/Switcher.swift"
S = "Sources/SillHost/MirrorSpaceSwitchPolicy.swift"
H = "Sources/SillHost/HostViewerModeSession.swift"

MUTANTS = [
    # The offer's marker.
    ("any consent marker is valid", W,
     "(consentSwitch == nil || consentSwitch == 1)", "(consentSwitch == nil || consentSwitch != nil)"),
    ("the marker without a grant is valid", W,
     "&& (spaces?.consentSwitch == nil || (controlConsent?.phase == .granted && controlScope != nil))", ""),
    ("the marker is always written", W,
     "public func withConsentSwitch(_ value: Int?) -> Spaces {\n            Spaces(revision: revision, current: current, ids: ids, consentSwitch: value)",
     "public func withConsentSwitch(_ value: Int?) -> Spaces {\n            Spaces(revision: revision, current: current, ids: ids, consentSwitch: value ?? 1)"),
    # The exact request.
    ("an oversized request is taken", S,
     "guard payload.count <= maxPayloadBytes,", "guard payload.count <= maxPayloadBytes || true,"),
    ("extra request keys are taken", S,
     'Set(object.keys) == ["gesture", "space", "spaceRevision", "scopedWindowSwitch"]',
     'Set(object.keys).isSuperset(of: ["gesture", "space", "spaceRevision", "scopedWindowSwitch"])'),
    ("any gesture is the request", S,
     'object["gesture"] as? String == TrackpadGesture.selectSpace', 'object["gesture"] as? String != nil'),
    ("a non-canonical space is taken", S,
     "UInt64(space).map({ $0 > 0 && String($0) == space }) == true", "UInt64(space) != nil"),
    ("any revision is taken", S,
     "WindowPickerMessage.isLowercaseUUID(revision)", "!revision.isEmpty"),
    ("any scope is taken", S,
     'object["scopedWindowSwitch"] as? String == scope', 'object["scopedWindowSwitch"] != nil'),
    # May it start.
    ("the start skips the live grant", S,
     "if !start.authorized { return .notAuthorized }", "if !start.authorized, false { return .notAuthorized }"),
    ("the start skips the revision", S,
     "if start.spaceRevision == nil || start.spaceRevision != start.offerRevision { return .staleRevision }",
     "if start.spaceRevision != nil, start.spaceRevision != start.offerRevision { return .staleRevision }"),
    ("the start skips the list", S,
     "if !start.listed { return .unlistedDesktop }", "if !start.listed, false { return .unlistedDesktop }"),
    ("the start takes the current desktop", S,
     "if start.current { return .currentDesktop }", "if start.current, false { return .currentDesktop }"),
    ("the start runs a second switch", S,
     "if start.running { return .alreadySwitching }", "if start.running, false { return .alreadySwitching }"),
    # May it resume.
    ("a late result resumes", S,
     "if !resume.withinDeadline { return .timedOut }", "if !resume.withinDeadline, false { return .timedOut }"),
    ("a failed switch resumes", S,
     "if !resume.switched { return .switchFailed }", "if !resume.switched, false { return .switchFailed }"),
    ("a stopped switch resumes", S,
     "if !resume.requestStillSuspended { return .requestChanged }",
     "if !resume.requestStillSuspended, false { return .requestChanged }"),
    ("a scope present resumes", S,
     "if !resume.scopeGone { return .scopePresent }", "if !resume.scopeGone, false { return .scopePresent }"),
    ("another connection resumes", S,
     "if !resume.sameConnection { return .connectionChanged }",
     "if !resume.sameConnection, false { return .connectionChanged }"),
    ("another picture resumes", S,
     "if !resume.sameEpoch { return .pictureChanged }", "if !resume.sameEpoch, false { return .pictureChanged }"),
    ("another display resumes", S,
     "if !resume.sameDisplay || !resume.sameBounds { return .displayChanged }",
     "if !resume.sameDisplay || !resume.sameBounds, false { return .displayChanged }"),
    ("another lock resumes", S,
     "if !resume.sameLock { return .lockChanged }", "if !resume.sameLock, false { return .lockChanged }"),
    ("a background view resumes", S,
     "if !resume.foreground { return .backgrounded }", "if !resume.foreground, false { return .backgrounded }"),
    ("an unpaired view resumes", S,
     "if !resume.paired { return .unpaired }", "if !resume.paired, false { return .unpaired }"),
    ("a view without Accessibility resumes", S,
     "if !resume.accessibility { return .noAccessibility }", "if !resume.accessibility, false { return .noAccessibility }"),
    ("a view without capture resumes", S,
     "if !resume.captureAllowed { return .captureLost }", "if !resume.captureAllowed, false { return .captureLost }"),
    ("a replaced owner resumes", S,
     "if !resume.ownerCurrent { return .ownerChanged }", "if !resume.ownerCurrent, false { return .ownerChanged }"),
    ("a prompt up resumes", S,
     "if !resume.noLocalPrompt { return .promptShowing }", "if !resume.noLocalPrompt, false { return .promptShowing }"),
    ("an unread desktop resumes", S,
     "guard let wanted = resume.wanted, let fresh = resume.fresh else { return .desktopUnreadable }",
     "guard let wanted = resume.wanted, let fresh = resume.fresh ?? resume.wanted else { return .desktopUnreadable }"),
    ("another desktop resumes", S,
     "if fresh != wanted { return .wrongDesktop }", "if fresh != wanted, false { return .wrongDesktop }"),
    ("a changed desktop list resumes", S,
     "if resume.desktopsAfter != resume.desktopsBefore { return .desktopListChanged }",
     "if resume.desktopsAfter != resume.desktopsBefore, false { return .desktopListChanged }"),
    ("a second transition resumes", S,
     "if resume.transitionsSinceStart != 1 { return .secondTransition }",
     "if resume.transitionsSinceStart < 1 { return .secondTransition }"),
    # The session's suspension.
    ("a pending consent is suspended too", H,
     "guard let current = mirrorControl, current.phase == .granted,",
     "guard let current = mirrorControl,"),
    ("the suspension is published as a grant", H,
     "mirrorControlSuspend.map { MirrorControlConsent(phase: .pending, request: $0) } ?? mirrorControl",
     "mirrorControl"),
    ("another request resumes", H,
     "guard mirrorControlSuspend == request, mirrorControl?.phase == .granted else { return false }",
     "guard mirrorControlSuspend != nil, mirrorControl?.phase == .granted else { return false }"),
    ("a cleared consent keeps its suspension", H,
     "        mirrorControl = nil\n        mirrorControlSuspend = nil\n",
     "        mirrorControl = nil\n"),
    ("two suspensions at once", H,
     "let request = current.request, mirrorControlSuspend == nil else { return nil }",
     "let request = current.request else { return nil }"),
]

sys.exit(0 if module.mutate("mirror-space-switch", MUTANTS, sys.argv[1]) else 1)
