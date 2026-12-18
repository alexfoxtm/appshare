#!/bin/bash
# The scoped field editor's pure rules (Sources/SillHost/ScopedFieldEditor.swift, ScopedAXPath.swift
# and the StreamProtocol request, receipt and tap helpers): a click binds one exact editor through
# an approved window path, a kind 201 edit inserts verified printable text once, uncertain writes do
# not retry, and invalid or foreign targets, scopes and tokens cannot write.
#   Tests/checks/scoped-field/run.sh
#   Tests/checks/scoped-field/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
