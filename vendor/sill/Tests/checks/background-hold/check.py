#!/usr/bin/env python3
"""The reconnect hold in StreamCoordinator's claimBackgroundHold (issue #146), read from the
source text: the hold is not canceled before the window lookup; a miss and a refused grant keep it
and tell the device; a grant clears it; and an expired or replaced hold cannot publish.

usage: check.py [ROOT | StreamCoordinator.swift]
"""
import os
import re
import sys

argument = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "..", ".."))
path = argument if argument.endswith(".swift") else os.path.join(
    argument, "Sources", "SillHost", "StreamCoordinator.swift")
source = open(path).read()

start = source.index("    private func claimBackgroundHold(")
end = source.index("\n    private func closeScopedLockedRecipient", start)
body = source[start:end]

failures = []
checks = 0


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        failures.append(what)


def at(text):
    found = body.find(text)
    if found < 0:
        failures.append(f"missing from claimBackgroundHold: {text!r}")
        return len(body)
    return found


# 1. After the owner guard, the hold is kept until the window is proven too.
owner_guard = at("guard !hold.owner.isTerminated")
owner_end = body.index("\n        }\n", owner_guard) + len("\n        }\n")
after_owner = body[owner_end : at("bg.holdClaim win=")]
check("cancelBackgroundHold()" not in after_owner,
      "the hold is canceled before the window lookup")

# 2. Inside the claim, nothing cancels the hold before the grant attempt.
claim_task = at("Task { @MainActor")
grant = at("performScopedGrant")
check("cancelBackgroundHold()" not in body[claim_task:grant],
      "the hold is canceled inside the claim before the grant")

# 3. A missing or not-yet-listed window says so to the device and returns.
miss = at("bg.holdClaim.missingWindow")
miss_return = body.find("return", miss)
check("sendScopedList(to: connection, switchFailed: true)" in body[miss:miss_return],
      "a missing window is not reported to the device")

# 4. A successful grant clears the hold; a refused one keeps it and reports.
after_grant = body[grant : at("bg.holdClaim.done")]
check(re.search(r"if ok \{\s*if self\.backgroundHold\?\.generation == hold\.generation "
                r"\{ self\.cancelBackgroundHold\(\) \}", after_grant) is not None,
      "a successful grant does not clear the hold")
check(re.search(r"\} else if current\(\) \{\s*"
                r"self\.sendScopedList\(to: connection, switchFailed: true\)", after_grant) is not None,
      "a refused grant keeps the hold but does not report to the device")

# 5. The claim checks the hold it started under, so an expired or replaced one publishes nothing.
current = body[at("@MainActor func current()") : at("guard current()")]
check("self.backgroundHold?.generation == hold.generation" in current,
      "the claim does not check that its hold is still the live one")

if failures:
    for failure in failures:
        print(f"FAIL: {failure}")
    sys.exit(1)
print(f"claimBackgroundHold keeps its hold through a miss and a refusal, reports both, "
      f"clears it on a grant, and checks it is live: {checks} checks passed.")
