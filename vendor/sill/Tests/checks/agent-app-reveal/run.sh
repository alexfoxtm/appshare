#!/bin/bash
# The agent-app-reveal policy (Sources/SillHost/AgentAppReveal.swift and the files in module.txt)
# against scripted observations and actions: an explicit app pick attempts reopen, verifies the
# resulting window, then tries a unique enabled, unmarked Open/Show window command from the
# selected app's status menus.
#   Tests/checks/agent-app-reveal/run.sh             compile and run the check
#   Tests/checks/agent-app-reveal/run.sh --mutants   one-behavior mutants of the checked sources; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
