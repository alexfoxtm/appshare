# `mirror-handover`

**Checks:** Who takes the Mac's one Mirror slot. A newer connection replaces the older
Mirror owner only for the same verified pairing key (never a device name, never an
unpaired or non-mirroring connection, never itself). Stop Control carries to a
same-device replacement and never from a departing owner to a survivor. The waiting
device that moves up is paired, encrypted, local, already mirroring, able to be offered
control and not on automatic control; the newest ask wins, and the departing owner is
never a candidate.

**Compiles:** `SillHost/MirrorHandoverPolicy.swift`.

`run.sh --mutants` changes one decision at a time (pairing key ignored, self replacement,
mirroring ignored, pairing ignored, Stop carried on departure, unpaired / consentless /
automatic spectators promoted, oldest ask wins, the departing owner promoted) and
requires the check to fail for each.
