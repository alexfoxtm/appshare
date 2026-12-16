"""ScopedFocusSampler mutants: each must compile and make scoped-focus-sample/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedFocusSample.swift"
BUDGET = "            access = io.budget(min(verified + Self.readBudget, expiry ?? .infinity))"
EARLY = "            access = io.budget(io.now() + Self.readBudget)\n            window = io.target()\n"
ADMIT = "        guard io.admits(current.state) else { return nil }\n"
LATE = "        guard ScopedTapDeadline.allows(expiry, at: io.now()) else { return nil }\n"
WITHDRAW = "        withdrawn = true\n        return true\n"
STALE = "guard hint?.seq == seq else { return false }"
M = [
    ("editor reads budgeted from the sample's start, before the window check (e88e6aab)", F, BUDGET,
     "            access = io.budget(min(now + Self.readBudget, expiry ?? .infinity))"),
    ("editor reads not cut at the tap deadline", F, BUDGET, "            access = io.budget(verified + Self.readBudget)"),
    ("editor reads after a window check that ended past the tap deadline", F,
     "            guard ScopedTapDeadline.allows(expiry, at: verified) else { return nil }\n", ""),
    ("a tap's answer sent after its deadline", F, LATE, ""),
    ("the tap deadline checked before the admission check (4d52f7a6)", F, ADMIT + LATE, LATE + ADMIT),
    ("hint sent without the share's current check", F, ADMIT, ""),
    ("hint seq not advanced", F, "seq: (hint?.seq ?? 0) + 1,", "seq: 1,"),
    ("a tap's hint handed out without its deadline", F, "return (next, expiry)", "return (next, nil)"),
    ("ScopedTapDeadline lets every hint through", F, "deadline.map { now < $0 } ?? true", "true"),
    ("a retry still samples after its tap expired", F, "        if retry, expiry == nil { return nil }\n", ""),
    ("a window share budgeted after its window check", F, EARLY,
     "            window = io.target()\n            access = io.budget(io.now() + Self.readBudget)\n"),
    ("Mirror focus notifications budgeted from the sample's start (29f33c5d)", F,
     "        if requiresTapForFocus {\n            // A Mirror sample", "        if expiry != nil {\n            // A Mirror sample"),
    ("a tap's deadline not 0.75 s after the tap", F, "        now + window\n", "        now + 1\n"),
    ("a text hint does not echo its release's token", F, "fieldTap: answered)", "fieldTap: nil)"),
    ("a later release keeps an earlier pending token", F, "tapToken = requiresTapForFocus ? fieldTap : nil",
     "tapToken = requiresTapForFocus ? (tapToken ?? fieldTap) : nil"),
    ("the send point drops a hint without reporting it (f30274d2)", F, "        dropped?()\n", ""),
    ("a dropped hint still counts as sent", F, WITHDRAW, "        return true\n"),
    ("a dropped hint still suppresses the same state", F, "current == focus, !withdrawn {", "current == focus {"),
    ("a drop reported after a later hint withdraws that one", F, STALE, "guard hint != nil else { return false }"),
    ("a new hint keeps the withdrawal", F, "        hint = next\n        withdrawn = false\n", "        hint = next\n"),
    ("a drop report asks the observer for no sample (2569eef4)", F, WITHDRAW,
     "        withdrawn = true\n        return false\n"),
    ("a drop reported after a later hint asks for a sample", F, STALE,
     "guard hint?.seq == seq else { return true }"),
]
RECONCILE = "        retry = false\n        guard !waiting else { return false }\n        waiting = true\n        return true\n"
M += [
    ("a drop report restarts a waiting sample, a newer tap's included (29f33c5d)", F, RECONCILE,
     "        retry = false\n        waiting = true\n        return true\n"),
    ("a drop report leaves a waiting retry a retry", F, RECONCILE,
     "        guard !waiting else { return false }\n        waiting = true\n        return true\n"),
    ("a drop report never asks for a sample", F, RECONCILE, "        retry = false\n        return false\n"),
    ("a focus notification keeps a waiting retry a retry", F,
     "        waiting = true\n        retry = false\n        return Self.delay\n", "        waiting = true\n        return Self.delay\n"),
    ("a retry replaces a waiting sample", F, "        guard !waiting else { return false }\n        waiting = true\n        retry = true\n",
     "        waiting = true\n        retry = true\n"),
    ("a sample that ran still counts as waiting", F, "        defer { retry = false }\n        waiting = false\n",
     "        defer { retry = false }\n"),
    ("every sample runs as an ordinary one", F, "        waiting = false\n        return retry\n", "        waiting = false\n        return false\n"),
    ("the kept window element validated twice per sample (29f33c5d)", F,
     "        if let element, valid(element) { return element }", "        if let element, valid(element), valid(element) { return element }"),
    ("the kept window element used without validation", F,
     "        if let element, valid(element) { return element }", "        if let element { return element }"),
    ("a new window proof kept without validation", F,
     "        element = prove().flatMap { valid($0) ? $0 : nil }", "        element = prove()"),
]
sys.exit(0 if module.mutate("scoped-focus-sample", M, sys.argv[1]) else 1)
