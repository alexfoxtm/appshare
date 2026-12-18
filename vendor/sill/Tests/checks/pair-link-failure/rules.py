"""A malformed outside appshare://pair link: visible everywhere it can land, spoken, and never a
replacement for a running pairing (AppShare issue 193, 2026-12-18). Reads the viewer's source files.
Prints `ok` or `FAIL` per rule, exits 1 on any FAIL. usage: rules.py ROOT"""
import os
import re
import sys

root = sys.argv[1]
failed = passed = 0


def rule(ok, what, detail=""):
    global failed, passed
    if ok:
        passed += 1
        print(f"ok   {what}")
    else:
        failed += 1
        print(f"FAIL {what}" + (f": {detail}" if detail else ""))


def read(rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


def code(text):
    """The lines with their `//` comments taken off: a rule is about code, not about the words
    around it (a comment may name what the code must not do)."""
    return "\n".join(re.sub(r"//.*$", "", line) for line in text.split("\n"))


def function(text, signature):
    start = text.index(signature)
    opening = text.index("{", start)
    depth = 0
    for at in range(opening, len(text)):
        if text[at] == "{":
            depth += 1
        elif text[at] == "}":
            depth -= 1
            if depth == 0:
                return text[start:at + 1]
    raise ValueError(f"{signature} has no closing brace")


client = read("iOSClient/StreamClient.swift")
remote = read("iOSClient/StreamClient+Remote.swift")
connect = read("iOSClient/ContentView.swift")
stream = read("iOSClient/StreamScreen.swift")

rule("@Published var pairLinkProblem" in client,
     "StreamClient has a published pairLinkProblem",
     "the connect screen and the stream screen need one state to show")

handle = function(remote, "func handleOpenURL")
success = handle.split("case .success", 1)[1].split("case .failure", 1)[0]
failure = code(re.split(r"\n\s{8}\}", handle.split("case .failure", 1)[1], maxsplit=1)[0])

rule(re.search(r"\bpairLinkProblem\s*=", failure) is not None,
     "a pair link that does not parse sets pairLinkProblem",
     "the failure branch must record a visible failure, not only a console line")
rule(not re.search(r"\bpairing\s*=|cancelPairing|pair\(link", failure),
     "a pair link that does not parse never touches the pairing",
     "it must leave a running pairing and its progress line alone")
rule("pairLinkProblem = nil" in success and "pendingLink = link" in success,
     "a valid pair link clears the failure and waits in pendingLink",
     "LinkConfirmation reads pendingLink")

rule("client.pairLinkProblem" in connect and "problem.text" in connect,
     "the connect screen with its rows shows the pair link failure")
rule("client.pairLinkProblem" in stream and "problem.text" in stream
     and "AccessibilityNotification.Announcement(problem.text)" in stream,
     "the stream screen shows the pair link failure, spoken")
app = function(connect, "private var app: some View")
connected_problem = function(connect, "private var connectedPairLinkProblem")
rule(".overlay" in app and "connectedPairLinkProblem" in app,
     "the connected root carries the pair link failure",
     "Full Screen Mirror, a locked Mac and the landing render views other than StreamScreen")
rule("client.connected" in connected_problem and "client.pairLinkProblem" in connected_problem
     and "problem.text" in connected_problem,
     "a live session that is not StreamScreen shows the pair link failure")
rule("AccessibilityNotification.Announcement(problem.text)" in connected_problem,
     "the connected root speaks the pair link failure")
rule("streamScreenShown" in connected_problem,
     "the connected root leaves StreamScreen's own pair link failure to it",
     "one message, announced once")
rule("LinkConfirmation(link:" in connect and "LinkConfirmation(link:" in read("iOSClient/PairingOverlay.swift"),
     "a valid pair link still goes through LinkConfirmation")

print(f"pair-link-failure: {passed} of {passed + failed} rules hold")
sys.exit(1 if failed else 0)
