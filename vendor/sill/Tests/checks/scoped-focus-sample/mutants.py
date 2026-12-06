"""ScopedFocusSampler mutants: each must compile and make scoped-focus-sample/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedFocusSample.swift"
BUDGET = "            access = io.budget(min(verified + Self.readBudget, expiry))"
EARLY = "            access = io.budget(io.now() + Self.readBudget)\n            window = io.target()\n"
ADMIT = "        guard io.admits(current.state) else { return nil }\n"
LATE = "        guard ScopedTapDeadline.allows(expiry, at: io.now()) else { return nil }\n"
M = [
    ("editor reads budgeted from the sample's start, before the window check (e88e6aab)", F, BUDGET,
     "            access = io.budget(min(now + Self.readBudget, expiry))"),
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
    ("samples with no tap waiting budgeted after the window check (4d52f7a6)", F, EARLY,
     "            window = io.target()\n            access = io.budget(io.now() + Self.readBudget)\n"),
]
sys.exit(0 if module.mutate("scoped-focus-sample", M, sys.argv[1]) else 1)
