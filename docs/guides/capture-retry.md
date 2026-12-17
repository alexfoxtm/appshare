# When a capture start never answers

Starting a share means asking the Mac for a capture. In 0.7.0 that ask cannot hang silently, and a running window share recovers sooner.

## What changed

- **A capture start that never answers says so.** The start is bounded, so instead of waiting forever you get a message that it stalled.
- **A running window share retries three times.** Recovery now stays near half a minute instead of about a minute.
- **The message after a failed start is the right one.** You are told what happened, not a generic error from an earlier step.

## What to do

Wait for the retries to finish. If the share still does not start, check that the Mac is awake and unlocked, that AppShare is running on it, and that Screen Recording is allowed in **System Settings → Privacy & Security**. Then try the window again.
