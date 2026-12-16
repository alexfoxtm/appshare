"""scoped-field-focus-delivery mutants: each must compile and make the check fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
SAMPLER = "Sources/SillHost/ScopedFocusSample.swift"
POPUP = "Sources/SillHost/ScopedPopupClick.swift"
TAP = "Sources/StreamProtocol/ScopedFieldTap.swift"
FOCUS = "Sources/StreamProtocol/ScopedFieldFocus.swift"
PUBLICATION = "Sources/SillHost/ScopedPublication.swift"
M = [
    ("a text hint does not echo its release's token", SAMPLER, "answered = tapToken", "answered = nil"),
    ("a tap's point need not be in the editor", SAMPLER,
     "let tappedEditor = tapIdentifiesEditor && pointInEditor && sameElement",
     "let tappedEditor = tapIdentifiesEditor && sameElement"),
    ("AppKit text-view markers do not block typing", POPUP,
     "selectedTextRanges != false || sharedTextUIElements != false", "false"),
    ("a press is tagged as its release", TAP,
     "guard case .pointer(.leftUp, _, _, _) = event, ScopedFieldEdit.isValidToken(fieldTap),",
     "guard case .pointer(.leftDown, _, _, _) = event, ScopedFieldEdit.isValidToken(fieldTap),"),
    ("input is not stamped with the hint's scope", FOCUS,
     "        object[ScopedWindowSwitch.scopeKey] = scope\n", ""),
    ("input accepts another hint's sequence", FOCUS,
     "stamp.scopedFieldFocusSeq == seq else { return false }",
     "stamp.scopedFieldFocusSeq != seq else { return false }"),
    ("a secure hint may carry a token", FOCUS,
     "hint.fieldTap.map({ hint.state == .text && WindowPickerMessage.isLowercaseUUID($0) }) ?? true",
     "hint.fieldTap.map({ WindowPickerMessage.isLowercaseUUID($0) }) ?? true"),
    ("a view-only share gets the field hint", PUBLICATION,
     "if kind == .scopedFieldFocus { return grant.generation == generation && mirrorInput != nil }",
     "if kind == .scopedFieldFocus { return grant.generation == generation }"),
]
sys.exit(0 if module.mutate("scoped-field-focus-delivery", M, sys.argv[1]) else 1)
