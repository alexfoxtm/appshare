"""The home card's refusal path (AppShare issue 195, 2026-12-18). Reads the viewer's source files.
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
    """Drop `//` comments so a rule checks code, not the prose around it."""
    return "\n".join(re.sub(r"//.*$", "", line) for line in text.split("\n"))


def function(text, signature):
    """The complete function starting at `signature`, matching braces outside comments and strings."""
    start = text.index(signature)
    opening = text.index("{", start)
    depth = 0
    i = opening
    string = False
    while i < len(text):
        c = text[i]
        if string:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                string = False
        elif c == '"':
            string = True
        elif c == "/" and i + 1 < len(text) and text[i + 1] == "/":
            newline = text.find("\n", i)
            if newline == -1:
                break
            i = newline
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return text[start:i + 1]
        i += 1
    raise ValueError(f"{signature} has no closing brace")


home = code(read("iOSClient/StreamClient+Home.swift"))
remote = code(read("iOSClient/StreamClient+Remote.swift"))
connect = code(read("iOSClient/ContentView.swift"))
card = code(read("iOSClient/AddMacCard.swift"))

# MARK: StreamClient: refusals route through one helper that keeps wrong codes and folds the rest.

helper = function(home, "private func homeCardFailed(")
rule("pairing = .failed(problem)" in helper,
     "a home refusal still records the pairing failure")
guard_line = re.search(r"guard\s+!overlay,\s*homeAsk\s*!=\s*nil\s+else\s*\{\s*return\s*\}", helper)
rule(guard_line is not None,
     "only an open home card folds; an over-stream refusal keeps the overlay")
rule("cancelHomeAsk(idleStatus: false)" in helper and "status = problem.text" in helper,
     "a folded refusal clears the ask and leaves its words as the status line",
     "the rows must show the line above the Mac's row")
fold_branch = helper.split("switch problem {", 1)[1].split("default:", 1)[0] if "switch problem {" in helper else ""
fold_cases = [".homeStopped", ".homeExpired", ".homeClosed", ".homeProofFailed", ".homeNoAnswer"]
rule(all(c in fold_branch for c in fold_cases) and "cancelHomeAsk(idleStatus: false)" in fold_branch,
     "stopped, expired, closed, proof-failed and unanswered refusals fold the card",
     "the words tell the person to tap the Mac's row, which the card hides")
rule(".wrongCode" not in fold_branch and ".codeLength" not in fold_branch and ".codeTypo" not in fold_branch,
     "a wrong code or typed-code error is not folded away",
     "a wrong code still stays on the card under the code field")

proved = function(home, "private func proved(")
rule(proved.count("homeCardFailed(proofFailed, overlay: overlay)") >= 2,
     "proof failures at the home card use the refusal helper",
     "both no answer and an invalid Mac proof must fold the card")
rule(re.search(r"homeCardFailed\(Self\.homeProblem\(for: r, mac: name, overStream: overlay\), overlay: overlay\)", proved) is not None,
     "a Mac refusal at the home card goes through the helper",
     "expired, closed and stopped must use the same folding path")
rule(".proofFailedOverStream" in proved,
     "over a stream the proof failure still uses the overlay's own words")

proof = function(home, "private func homeProof(")
rule("homeCardFailed(overlay ? .noAnswerOverStream(name) : .homeNoAnswer(name), overlay: overlay)" in proof,
     "an unanswered proof at the home card goes through the refusal helper")

problem = function(home, "static func homeProblem(")
rule("case .wrongCode(let left): return .wrongCode(triesLeft: left)" in problem
     and "case .stopped: return .homeStopped(mac)" in problem
     and "case .expired: return .homeExpired(mac)" in problem
     and "case .closed: return .homeClosed(mac)" in problem,
     "homeProblem still maps every home refusal reason to its problem")

# MARK: ConnectScreen: the card folds on a failed ask, the status line is above the rows, spoken.

rule("case .idle, .failed: foldHome()" in connect and "case .working, .paired: break" in connect,
     "ConnectScreen folds the home card when the ask ends in a failure")
fold_home = function(connect, "private func foldHome(")
rule("homeCard = nil" in fold_home,
     "foldHome clears the home card state")
column = function(connect, "private func column(")
home_branch = column.split("else if let mac = homeCard", 1)[1] if "else if let mac = homeCard" in column else ""
rule("AddMacCard(" in home_branch and "home: mac" in home_branch and re.search(r"else\s*\{\s*rows\(layout\)", home_branch) is not None,
     "the column swaps the home card for the rows when homeCard is nil")
rows = function(connect, "private func rows(")
status_at = rows.find("Text(client.status)")
sections_at = rows.find("if !sections.isEmpty")
rule(status_at != -1 and sections_at != -1 and status_at < sections_at,
     "the status line is drawn above the Mac rows",
     "a folded refusal must stay visible above the Mac's row")
rule(".onChange(of: client.status) { _, line in announce(line) }" in connect,
     "a changed status line is announced")
announce = function(connect, "private func announce(")
rule("AccessibilityNotification.Announcement(line).post()" in announce,
     "VoiceOver hears the folded refusal's status line")

# MARK: Wrong code stays on the card under the code field, announced.

fields = function(card, "private var fields:")
rule(re.search(r"if let problem,\s*problem\.field == \.code\s*\{\s*ProblemLine\(text: problem\.text\)\s*\}", fields) is not None,
     "a wrong code is shown on the card under the code field")
progress = function(card, "private var progress:")
rule(re.search(r"case \.failed\(let p\) where p\.field == \.card \|\| !typed:\s*ProblemLine\(text: p\.text\)", progress) is not None,
     "a typed wrong code is kept out of the card's progress line so it stays under the field")
problem_line = function(card, "struct ProblemLine:")
rule("AccessibilityNotification.Announcement(text).post()" in problem_line
     and ".onChange(of: text)" in problem_line,
     "the card's problem line is announced to VoiceOver")
field = function(remote, "var field: Field {")
rule(".wrongCode" in field.split("\n")[2] or re.search(r"case [^:]*\.wrongCode[^:]*:\s*return \.code", field) is not None,
     "a wrong code belongs to the code field")
rule("if home == nil {" in fields and "if let problem, problem.field == .code" in fields.split("if home == nil {", 1)[1],
     "the home card has no address field and still shows the code problem under its code field")

print(f"home-refusal: {passed} of {passed + failed} rules hold")
sys.exit(1 if failed else 0)
