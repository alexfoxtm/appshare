# Stop Control

**Stop Control** in the Mac's menu holds control off for a device. In 0.7.0 the stop is remembered until you undo it.

## How it behaves

- After **Stop Control**, the device keeps watching but cannot control the Mac.
- The stop stays in place across AppShare quitting, an update, and a Mac restart. It ends only when you choose **Allow Control** on the Mac or remove the pairing.
- A stopped device is offered only Mirror. The Mac does not offer it Terminal or window control while it is stopped.
- The device shows that control is off: "Control is off on your Mac. Choose Allow Control there."

## Desktop switching

Desktop switching stays off. Even with control allowed, the phone does not switch the Mac's desktops; the Space switch is a separate feature and is also off.

## Undo it

On the Mac, choose **Allow Control** for that device, or remove the pairing in **Settings → Devices**. Removing the pairing also ends the stop.
