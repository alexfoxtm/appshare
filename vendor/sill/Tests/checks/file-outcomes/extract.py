"""Extracts, verbatim, the native menu's pure pieces so the check can compile them without the
app around them. Usage: extract.py ROOT DST.

- StatusItemController.swift: MenuEntry, LoginState and MenuBuilder's entries, then its rows
  (incoming, outgoing, discovery) and dump. The live entries(for:) and the AppKit classes that
  need the running app are left out; the check reads the file for the handler that uses the rules.
- StatusText.swift: IncomingFileSummary, DiscoveryStatus, shortName and statusLineHelp.
- FileTransferSender.swift: FileTransferStatus.
- HostFileReceiver.swift: IncomingFileStatus.
"""
import os
import sys

root, dst = sys.argv[1], sys.argv[2]


def between(text, start, end):
    i = text.index(start)
    j = text.index(end, i)
    return text[i:j]


def function(text, start):
    i = text.index(start)
    j = text.index("\n    }\n", i) + len("\n    }\n")
    return text[i:j]


menu = open(os.path.join(root, "Sources/SillMenuBar/StatusItemController.swift")).read()
words = open(os.path.join(root, "Sources/SillMenuBar/StatusText.swift")).read()
sender = open(os.path.join(root, "Sources/SillHost/FileTransferSender.swift")).read()
receiver = open(os.path.join(root, "Sources/SillHost/HostFileReceiver.swift")).read()

parts = [
    "import AppKit\nimport Foundation\n\n",
    between(menu, "struct MenuEntry: Equatable {",
            "    /// The live menu for `model` as it would open now"),
    between(menu, "    /// Discovery's row:", "/// The first item of the status menu:"),
    between(words, "/// One incoming file as the menu shows it.", "/// Everything the status item"),
    "enum StatusText {\n",
    function(words, "    static func shortName"),
    function(words, "    static func statusLineHelp"),
    "}\n",
    between(sender, "package struct FileTransferStatus", "/// Mac host controller"),
    between(receiver, "package enum IncomingFileStatus", "@MainActor"),
]
open(dst, "w").write("".join(parts))
