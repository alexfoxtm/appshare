# `mirror-handover`

**Checks:** Who takes the Mac's one Mirror slot. A newer connection replaces the older
Mirror owner only for the same verified pairing key (never a device name, never an
unpaired or non-mirroring connection, never itself). The waiting device that moves up is
paired, encrypted, local, already mirroring, able to be offered control, not on automatic
control and not stopped; the newest ask wins, and the departing owner is never a candidate.
A stopped waiter is never moved into a slot: the slot stays empty and its Allow Control
puts it back when nobody holds one.

The device touched last takes control: a claim from a watching device needs every rule of a
normal grant, its exact list, no Stop on its device and a second since it last took control.
Two live devices run against the real session, publication and policy: a minute of idle lists
moves nothing, a touch moves control once, the old scope is refused, the other device keeps its
picture, a Stop is named to its device, a reconnect of it stays stopped with no offer and no
ask, its touch takes nothing, and Allow Control works. A stopped device is offered Mirror only:
its open App Windows or Terminal closes with the usual note, its held keys go up, and its
connection stays so Allow brings the offers back. The Stop is saved by pairing key, so a quit
or restart keeps it, and a stopped device that is connected without a picture still has its
Allow Control row. What needs a real injector (held and repeating keys, the open drag) is the
coordinator's order, read as text.

Stop during an approved Space switch is read the same way: a promoted viewer's Stop is routed
to the owner's path, whose running-switch check comes before the suspended scope, and a Stop
row is identified by the consent request (which a switch keeps) rather than its dead scope.
Only a Mission Control overview the switch opened is closed, and when it is not readable yet
it is looked for again, bounded, before one Escape. The Mac's off switch is read there too:
with `offersSpaceSwitch` false, no marker is sent and no switch request is accepted.

**Compiles:** the files in `module.txt`; reads `SillHost/StreamCoordinator.swift` as text.

`run.sh --mutants` changes one decision at a time (pairing key ignored, self replacement,
mirroring ignored, pairing ignored, unpaired / consentless / automatic / stopped spectators
promoted, oldest ask wins, the departing owner promoted) and requires the check to fail for
each. The takeover's mutants do the same for its policy, the session, the wire and the
coordinator's order, including the Stop kept by pairing key, a stopped device offered App
Windows, its held keys and Terminal left open, the Stop not saved, the owner-without-a-picture
departure, the double-failure recovery, the promoted viewer's Stop during a switch, the running
switch before the scope, and the switching row's consent request.
