# `mirror-handover`

**Checks:** Who takes the Mac's one Mirror slot. A newer connection replaces the older
Mirror owner only for the same verified pairing key (never a device name, never an
unpaired or non-mirroring connection, never itself). Stop Control carries to a
same-device replacement and never from a departing owner to a survivor. The waiting
device that moves up is paired, encrypted, local, already mirroring, able to be offered
control and not on automatic control; the newest ask wins, and the departing owner is
never a candidate.

The device touched last takes control: a claim from a watching device needs every rule of a
normal grant, its exact list, no Stop on its connection and a second since it last took
control. Two live devices run against the real session, publication and policy: a minute of
idle lists moves nothing, a touch moves control once, the old scope is refused, the other
device keeps its picture, and a Stop stays with its own connection. What needs a real
injector (held and repeating keys, the open drag) is the coordinator's order, read as text.

**Compiles:** the files in `module.txt`; reads `SillHost/StreamCoordinator.swift` as text.

`run.sh --mutants` changes one decision at a time (pairing key ignored, self replacement,
mirroring ignored, pairing ignored, Stop carried on departure, unpaired / consentless /
automatic spectators promoted, oldest ask wins, the departing owner promoted) and
requires the check to fail for each. The takeover's mutants do the same for its policy, the
session, the wire and the coordinator's order.
