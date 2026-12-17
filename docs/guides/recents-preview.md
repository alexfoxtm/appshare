# The Recents preview on Android

While AppShare is showing your Mac, Android's Recents (task switcher) does not show a picture of the Mac. AppShare hides its own Recents preview, and 0.7.0 makes the hold behave.

## What changed in 0.7.0

- **The protection is taken again when Mirror comes to the front.** Android can re-take the preview when you return to the app, so AppShare re-applies the hold on window focus.
- **A held frame is dropped when the window leaves the front.** Leaving never keeps an old picture held.
- **An attach with no activity takes no hold.** If there is nothing to protect yet, nothing is held by accident.

You do not have to do anything. On Android 13 and later AppShare hides only the Recents picture, so your own screenshots still work. Older Android versions use the secure-window flag.

## Privacy

The hold covers AppShare's own preview. It does not record your Mac, and it does not change what the Mac itself shows in its own screen sharing.
