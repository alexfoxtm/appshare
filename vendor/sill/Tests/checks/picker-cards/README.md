# `picker-cards`

**Checks:** the Apple window picker grid keeps a 4 second refresh, a denser column count, window cards separate from compact app rows, a missing thumbnail as a compact row, a picture key that survives a new offer, and a reloaded Apps row whose app id changed still matches while Claude does not match Claude (2).

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the source (one
folder per mutant under `.build/checks/picker-cards/mutants/`, never the file itself) and requires
this check to fail on every one: the refresh cadence, every column threshold, each field of the
picture key, the segment filtering and grouping (window count, icon, sort order, the reopen row),
card placement, markers, titles and row details.

**Compiles:** `iOSClient/PickerCardModel.swift`
