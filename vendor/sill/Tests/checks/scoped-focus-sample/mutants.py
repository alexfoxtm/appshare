"""ScopedFocusSampler mutants: each must compile and make scoped-focus-sample/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedFocusSample.swift"
BUDGET = "        let access = io.budget(min(verified + Self.readBudget, expiry ?? .infinity))"
M = [
    ("editor reads budgeted from the sample's start, before the window check (e88e6aab)", F, BUDGET,
     "        let access = io.budget(min(now + Self.readBudget, expiry ?? .infinity))"),
    ("editor reads not cut at the tap deadline", F, BUDGET, "        let access = io.budget(verified + Self.readBudget)"),
    ("editor reads after a window check that ended past the tap deadline", F,
     "        if let expiry, verified >= expiry { return nil }\n", ""),
    ("a tap's answer sent after its deadline", F, "        if let expiry, io.now() >= expiry { return nil }\n", ""),
    ("hint sent without the share's current check", F, "        guard io.admits(current.state) else { return nil }\n", ""),
    ("hint seq not advanced", F, "seq: (hint?.seq ?? 0) + 1,", "seq: 1,"),
]
sys.exit(0 if module.mutate("scoped-focus-sample", M, sys.argv[1]) else 1)
