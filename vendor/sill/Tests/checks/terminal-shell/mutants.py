"""Mutants of the shell choice (Sources/SillHost/MacTerminalShell.swift), the TCC EPERM detector
(Sources/StreamProtocol/MacTerminalAccessHint.swift) and the panes it opens
(Sources/SillMenuBar/PermissionChecklist.swift): each changes one place, is compiled with the check
by ../module.py and must make it fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
SHELL = "Sources/SillHost/MacTerminalShell.swift"
HINT = "Sources/StreamProtocol/MacTerminalAccessHint.swift"
PANES = "Sources/SillMenuBar/PermissionChecklist.swift"
M = [
    ("SHELL before the passwd shell", SHELL,
     "for candidate in [passwd, environment]", "for candidate in [environment, passwd]"),
    ("a relative or missing shell taken", SHELL,
     'guard let candidate, candidate.hasPrefix("/"), isExecutable(candidate) else { continue }',
     "guard let candidate else { continue }"),
    ("no fallback", SHELL, "return fallback", 'return ""'),
    ("not a login shell", SHELL, 'arguments: [name, "-l", "-i"]', 'arguments: [name, "-i"]'),
    ("not an interactive shell", SHELL, 'arguments: [name, "-l", "-i"]', 'arguments: [name, "-l"]'),
    ("argv0 not the shell's own name", SHELL, 'arguments: [name, "-l", "-i"]', 'arguments: ["zsh", "-l", "-i"]'),

    ("the phrase is case-sensitive", HINT, "text.range(of: Self.phrase, options: .caseInsensitive)",
     "text.range(of: Self.phrase)"),
    ("a line cut by the chunk boundary maps its prefix", HINT,
     'guard rest.contains("\\n") || window.count >= Self.maxWindowBytes else { return nil }', ""),
    ("a pathless refusal maps to Full Disk Access", HINT,
     "guard let path else { return .filesAndFolders }", "guard let path else { return .fullDiskAccess }"),
    ("Downloads is not a Files & Folders row", HINT,
     'private static let guardedHome = ["Downloads", "Desktop", "Documents"]',
     'private static let guardedHome = ["Desktop", "Documents"]'),
    ("everything is Files & Folders", HINT,
     "return guardedHome.contains(String(first)) ? .filesAndFolders : .fullDiskAccess", "return .filesAndFolders"),
    ("everything is Full Disk Access", HINT,
     "return guardedHome.contains(String(first)) ? .filesAndFolders : .fullDiskAccess", "return .fullDiskAccess"),
    ("a volume is not Files & Folders", HINT,
     'if path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") { return .filesAndFolders }', ""),
    ("the path after the message is not read", HINT,
     "let path = Self.path(after: phrase.upperBound, in: text) ?? Self.lastPath(before: phrase.lowerBound, in: text)",
     "let path = Self.lastPath(before: phrase.lowerBound, in: text)"),
    ("the path before the message is not read", HINT,
     "let path = Self.path(after: phrase.upperBound, in: text) ?? Self.lastPath(before: phrase.lowerBound, in: text)",
     "let path = Self.path(after: phrase.upperBound, in: text)"),
    ("a trailing colon kept in the path", HINT,
     '            while let last = value.last, last == ":" || last == "." {\n                value.removeLast()\n            }', ""),
    ("the detector's Files & Folders anchor drifts", HINT,
     'case filesAndFolders = "Privacy_FilesAndFolders"', 'case filesAndFolders = "Privacy_Pasteboard"'),
    ("the detector's Full Disk Access anchor drifts", HINT,
     'case fullDiskAccess = "Privacy_AllFiles"', 'case fullDiskAccess = "Privacy_AllFilesX"'),

    ("the two panes swapped", PANES,
     '    case filesAndFolders = "Privacy_FilesAndFolders"\n    /// The pane for guarded data outside the home folders\' three: `~/Library`, Mail, Messages…\n    case fullDiskAccess = "Privacy_AllFiles"',
     '    case filesAndFolders = "Privacy_AllFiles"\n    /// The pane for guarded data outside the home folders\' three: `~/Library`, Mail, Messages…\n    case fullDiskAccess = "Privacy_FilesAndFolders"'),
]
sys.exit(0 if module.mutate("terminal-shell", M, sys.argv[1]) else 1)
