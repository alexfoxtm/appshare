"""HiddenWindowMarker mutants (iOSClient/HiddenWindowPill.swift): each changes the marker in one place, must
compile and make hidden-window-pill/main.swift fail. usage: mutants.py ROOT

Only HiddenWindowMarker is compiled (HIDDEN_PILL_CHECK), so the mutants are of its strings and rules; the capsule
view's are not, as main.swift reads the view's text from the repository's file, not the mutant's.
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "iOSClient/HiddenWindowPill.swift"
M = [
    # The capsule's word and the wire words it matches.
    ("the capsule's word is Minimized", F, 'static let title = "Hidden"', 'static let title = "Minimized"'),
    ("the window kind is the app kind", F, 'static let windowKind = "window"', 'static let windowKind = "app"'),
    ("the minimized detail is the off-screen one", F, 'static let minimizedDetail = "Minimized"',
     'static let minimizedDetail = "Off-screen"'),
    ("the off-screen detail is empty", F, 'static let offscreenDetail = "Off-screen"', 'static let offscreenDetail = ""'),
    # A window row.
    ("any detail shows on a window row", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)", "kind == windowKind"),
    ("any kind shows a hidden detail", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "detail == minimizedDetail || detail == offscreenDetail"),
    ("only a minimized window shows", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "kind == windowKind && detail == minimizedDetail"),
    ("only an off-screen window shows", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "kind == windowKind && detail == offscreenDetail"),
    ("nothing shows", F, "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)", "false"),
    ("everything shows", F, "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)", "true"),
    ("case ignored", F, "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "kind == windowKind && (detail?.lowercased() == minimizedDetail.lowercased() || detail?.lowercased() == offscreenDetail.lowercased())"),
    # The display string is not the wire detail (the Virtual Desktop suffix).
    ("a display string with Minimized counts", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "kind == windowKind && ((detail?.hasPrefix(minimizedDetail) ?? false) || detail == offscreenDetail)"),
    ("a display string with Off-screen counts", F,
     "kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)",
     "kind == windowKind && (detail == minimizedDetail || (detail?.hasPrefix(offscreenDetail) ?? false))"),
    # An app row: exactly one window.
    ("an app row with several windows shows Hidden", F,
     "guard windows.count == 1, let only = windows.first else { return false }",
     "guard let only = windows.first else { return false }"),
    ("an app row with no window shows Hidden", F,
     "guard windows.count == 1, let only = windows.first else { return false }",
     "guard windows.count != 0, let only = windows.first else { return true }"),
    ("an app row ignores the kind", F, "return shows(kind: only.kind, detail: only.detail)",
     "return shows(kind: nil, detail: only.detail)"),
    ("an app row ignores the detail", F, "return shows(kind: only.kind, detail: only.detail)",
     "return shows(kind: only.kind, detail: nil)"),
]
sys.exit(0 if module.mutate("hidden-window-pill", M, sys.argv[1]) else 1)
