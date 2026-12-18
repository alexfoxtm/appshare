"""ConnectScreen.macTile (iOSClient/ContentView.swift): the words under a Mac's picture.

At ordinary text sizes the Mac name is 14 pt and the route 12 pt, one line each. At an
accessibility text size they take that size (a scalable text style, never a fixed size) and wrap,
so the whole Mac name shows on the Duo cover (#169). The band stays 92 pt, the tile keeps the
row's VoiceOver label, and the file still parses.
"""
import re
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
source = (root / "iOSClient/ContentView.swift").read_text()

failures = 0


def check(ok, what):
    global failures
    if ok:
        print(f"ok   {what}")
    else:
        failures += 1
        print(f"FAIL {what}")


def member(marker):
    """The source of one member, from its signature to the closing brace at member indent."""
    start = source.index(marker)
    end = source.index("\n    }\n", start) + len("\n    }\n")
    return source[start:end]


tile = member("private func macTile(_ mac: FoundMac) -> some View {")
approval = member("private var phoneApprovalSheet: Binding<PhoneApprovalRequest?> {")

# The picture band keeps its size; the words, not it, take the extra room.
check(".frame(height: 92)" in tile, "the picture band stays 92 pt")

# The text size is read, the words follow it, and nothing caps it.
check("typeSize.isAccessibilitySize" in tile, "the tile asks whether the text size is an accessibility one")
check(".dynamicTypeSize(" not in tile, "the tile caps no text size")

# One line at ordinary sizes; at an accessibility size no limit, so the name wraps in full.
check(tile.count("lineLimit(largeText ? nil : 1)") == 2,
      "the name and the route: one line ordinarily, no limit at an accessibility size")
check(not re.search(r"lineLimit\(\s*1\s*\)", tile), "neither word keeps an unconditional one-line limit")
check(tile.count(".fixedSize(horizontal: false, vertical: true)") == 2,
      "both words keep their width and grow in height, so wrapping shows every line")

# The ordinary size is 14 and 12; the accessibility branch is a text style, which scales.
name = re.search(r"let nameFont: Font = largeText \? ([^:]+) : \.system\(size: 14", tile)
word = re.search(r"let wordFont: Font = largeText \? ([^:]+) : \.system\(size: 12", tile)
check(name is not None and not name.group(1).strip().startswith(".system(size:"),
      "the Mac name is 14 pt ordinarily and a scalable style at an accessibility size")
check(word is not None and not word.group(1).strip().startswith(".system(size:"),
      "the route is 12 pt ordinarily and a scalable style at an accessibility size")
check(".font(nameFont)" in tile and ".font(wordFont)" in tile, "both words use those fonts")

# VoiceOver hears the row it always did, and the other sheet is not this change.
check(".accessibilityLabel(rowLabel(mac))" in tile, "the tile keeps the row's VoiceOver label")
check(not any(marker in approval for marker in ["largeText", "nameFont", "wordFont"]),
      "the phone approval sheet does not take the tile's change")

# Swift parses the file, so the edit is not just the words this check looks for.
parsed = subprocess.run(["swiftc", "-parse", str(root / "iOSClient/ContentView.swift")],
                        capture_output=True, text=True)
check(parsed.returncode == 0, "ContentView.swift parses" + (f": {parsed.stderr.strip()}" if parsed.stderr.strip() else ""))

sys.exit(1 if failures else 0)
