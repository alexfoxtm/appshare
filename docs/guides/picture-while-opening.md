# The picture while the next window opens

When you switch from one shared window to another, the last picture stays up while the next window opens. You keep seeing the window you came from instead of an empty frame, and the new picture replaces it as soon as it arrives.

## What changed in 0.7.0

- The last picture is held for the opening only. It is not left up forever.
- The hold ends when the app resigns, so a picture does not survive AppShare going to the background.
- On Android the hold also ends with its frame and its deadline: if no new picture arrives in time, the hold ends by itself.

## If the new window does not open

Wait for the opening to finish. If it does not, AppShare reports the problem and you can pick the window again. Reopen the chooser to choose another window.

See also [The opening hold](./opening-hold.md).
