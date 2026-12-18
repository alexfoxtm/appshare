"""PairingOverlay.linkActions (iOSClient/PairingOverlay.swift): the pairing path toggle.

While the pairing overlay shows Pairing with…, Enter Code Instead and Scan Code Instead cannot be
activated by touch, keyboard or VoiceOver. After a failure, or once the pairing is cancelled, the
toggle works as before, and Cancel still stops the pairing at any time (#194).
"""
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
source_path = root / "iOSClient/PairingOverlay.swift"
source = source_path.read_text()

failures = 0


def check(ok, what):
    global failures
    if ok:
        print(f"ok   {what}")
    else:
        failures += 1
        print(f"FAIL {what}")


def member(marker, text=source):
    """The source of one member, from its signature to the closing brace at member indent."""
    start = text.index(marker)
    end = text.index("\n    }\n", start) + len("\n    }\n")
    return text[start:end]


def call_block(text, start):
    """The brace-delimited block starting at the first `{` after start, and the text after it."""
    brace = text.index("{", start)
    depth = 0
    for index in range(brace, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[brace:index + 1], text[index + 1:]
    return "", ""


working = member("private var working: Bool {")
check("if case .working = client.pairing { return true }; return false" in working,
      "working is true only while the pairing is .working, so failure and idle leave it enabled")

links = member("private var links: some View {")
check(".disabled(working)" not in links, "the links row does not disable Cancel with the toggle")

actions = member("@ViewBuilder private var linkActions: some View {")
label = 'secondaryButton(typed ? "Scan Code Instead" : "Enter Code Instead")'
check(label in actions, "linkActions carries both Enter Code Instead and Scan Code Instead")

if label in actions:
    block, after = call_block(actions, actions.index(label))
    check(after.lstrip().startswith(".disabled(working)"),
          "Enter Code Instead / Scan Code Instead is .disabled(working) while pairing")
    check("client.pairing = .idle" in block and "typed.toggle()" in block,
          "the toggle still clears a failed pairing and switches the path when enabled")
else:
    check(False, "Enter Code Instead / Scan Code Instead is .disabled(working) while pairing")

check(actions.count(".disabled(working)") == 1,
      "only the path toggle carries .disabled(working), not the Cancel button")
check("cancelButton" in actions, "Cancel remains available in linkActions")

cancel = member("private var cancelButton: some View {")
check("secondaryButton(\"Cancel\", action: cancel)" in cancel
      and ".disabled" not in cancel,
      "Cancel is not disabled while a pairing is working")

cancel_fn = member("private func cancel() {")
check("client.cancelPairing()" in cancel_fn,
      "Cancel still calls client.cancelPairing() to stop the pairing")

parsed = subprocess.run(["swiftc", "-parse", str(source_path)],
                        capture_output=True, text=True)
check(parsed.returncode == 0,
      "PairingOverlay.swift parses" + (f": {parsed.stderr.strip()}" if parsed.stderr.strip() else ""))

sys.exit(1 if failures else 0)
