# A late Space overview

The Space switch stays off in this release. When a Mission Control overview is left opening, AppShare closes the one it opened.

## What changed

- **A late overview is dismissed.** If Mission Control is still opening when a Space switch ends, AppShare looks for the overview again, bounded, and dismisses it once.
- **Only an overview the switch opened is ever closed.** One you opened yourself on the Mac is left alone.
- **Stop Control is kept if the Space changes.** A stop you made survives the Mac's Space changing.

## The Space switch

The phone's Space switch is off: the Mac offers it to no device and accepts nothing, so nothing switches your Mac's Spaces. Desktop switching is off too and is a separate feature. The late-overview handling matters when a switch has run; with the switch off there is usually nothing to dismiss.

See also [Stop Control](./stop-control.md).
