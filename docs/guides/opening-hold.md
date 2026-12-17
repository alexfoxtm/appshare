# The opening hold

While a window is opening, AppShare holds the last picture it had. The hold is bounded, and 0.7.0 makes sure it ends in every case.

## When the hold ends

- **When the new picture arrives.** The first frame of the new window replaces the held one.
- **When the app resigns.** If AppShare goes to the background, the hold ends instead of keeping a picture on screen.
- **On Android, with its frame and its deadline.** The hold also ends when its frame goes away or when its deadline passes, so a window that never opens cannot leave the old picture up.

## Why it matters

A held picture is an old picture. Ending the hold promptly means you are never shown an old window as if it were live, and the controls you see always belong to the window that is actually open.

See also [The picture while the next window opens](./picture-while-opening.md).
