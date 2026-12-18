# `popout-policy`

**Checks:** An ask is claimed only by the window whose activation carries its id. Two asks close together each keep their own picture whichever window starts first, a failure ends only its own ask, and a window with no id (the system's New Window, a restored scene) claims nothing and leaves every ask for its own window. An ask answers one window once, within the claim window; a late, unknown or answered id claims nothing. A fresh window starts undecided only while an ask waits. What the pop-out shows, and when it takes a new picture.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/popout-policy/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `PopOutPolicy.swift` from `iOSClient`.
