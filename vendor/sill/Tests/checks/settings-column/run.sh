#!/bin/bash
# Settings column (iOSClient/HostSettingsPanel.swift) read as text: the section rows,
# footnotes, dividers, Away from home label and version line use the shared layout gutter,
# the Disconnect foot keeps its own 14 pt inset with the header buttons, and Send File to Mac…
# is a row in its own Rows group with rowFrame().
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 - "$root/iOSClient/HostSettingsPanel.swift" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()
failures = []


def block(marker):
    start = source.find(marker)
    if start < 0:
        failures.append(f"could not find {marker!r}")
        return ""
    brace = source.find("{", start)
    depth = 0
    for index in range(brace, len(source)):
        character = source[index]
        if character == "{":
            depth += 1
        elif character == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    failures.append(f"unclosed block for {marker!r}")
    return ""


def section(start_marker, end_marker):
    start = source.find(start_marker)
    if start < 0:
        failures.append(f"could not find {start_marker!r}")
        return ""
    end = source.find(end_marker, start)
    if end < 0:
        failures.append(f"could not find {end_marker!r} after {start_marker!r}")
        return ""
    return source[start:end + len(end_marker)]


hard_14 = re.compile(r"\.padding\(\.(?:horizontal|leading),\s*14\s*\)")
gutter = "AppShareDesign.Layout.gutter"

checks = [
    ("rowFrame", block("func rowFrame() -> some View {"), f".padding(.horizontal, {gutter})"),
    ("Footnote", block("private struct Footnote: View {"), f".padding(.horizontal, {gutter})"),
    ("RowDivider", block("private struct RowDivider: View {"), f".padding(.leading, {gutter})"),
    ("Away from home heading", section('Text("Away from home")', ".accessibilityAddTraits(.isHeader)"),
     f".padding(.horizontal, {gutter})"),
    ("versionLine", block("private var versionLine: some View {"), f".padding(.horizontal, {gutter})"),
]
for name, body, expected in checks:
    if not body:
        continue
    if expected not in body:
        failures.append(f"{name} does not use {expected}")
    if hard_14.search(body):
        failures.append(f"{name} still hard-codes a 14 pt inset")

foot = block("private var foot: some View {")
if foot:
    if ".padding(.horizontal, 14)" not in foot:
        failures.append("Disconnect foot no longer keeps its own 14 pt inset")
    if gutter in foot:
        failures.append("Disconnect foot uses the layout gutter instead of its own 14 pt inset")

# Send File to Mac… (issue 185) is a row in its own Rows group with rowFrame(), not a bare button
# left reading as part of Audio & Microphone.
part = block("private var devicePart: some View {")
if part:
    send = part.find('"Send File to Mac…"')
    if send < 0:
        failures.append("devicePart has no Send File to Mac… button")
    else:
        rows = part.rfind("Rows {", 0, send)
        end = None
        if rows >= 0:
            depth = 0
            for index in range(rows + len("Rows "), len(part)):
                character = part[index]
                if character == "{":
                    depth += 1
                elif character == "}":
                    depth -= 1
                    if depth == 0:
                        end = index
                        break
        if end is None or send > end:
            failures.append("Send File to Mac… is not inside a Rows group")
        elif ".rowFrame()" not in part[send:end]:
            failures.append("Send File to Mac… does not use rowFrame()")


if failures:
    for failure in failures:
        print(f"FAIL settings-column: {failure}")
    sys.exit(1)
print("ok   settings column: five sites use AppShareDesign.Layout.gutter; Disconnect foot keeps its own 14; Send File to Mac… is a Rows row with rowFrame")
PY
