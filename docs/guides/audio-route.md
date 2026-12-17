# Sound and the Mac audio route

**Mac audio** in the **⋯** menu plays the Mac's sound on your device. The Mac asks before it starts. In 0.7.0 the sound follows the Mac's audio route more honestly.

## What changed

- **Sound stops when the Mac's audio route goes away.** If the output device the Mac was using disappears (headphones unplugged, an audio interface disconnected), the sound stops instead of moving somewhere you did not choose.
- **A format the phone cannot play does not end the live sound.** The share keeps running.
- **It also does not leave the sound on in silence.** If the phone cannot play what arrives, you are not left with a silent "on" state that looks like a working audio session.

## If you hear nothing

Check **Mac audio** in the **⋯** menu, the device's own volume and mute, and whether the Mac still has an output device. Turning **Mac audio** off and on again starts a fresh ask.
