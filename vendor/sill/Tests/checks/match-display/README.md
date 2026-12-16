# Match display

Run `Tests/checks/match-display/run.sh` offline. The check feeds Android 358 and iOS 360
Home Hello payloads through the raw and typed guards and tests the display list. It also
covers marked singleWindow 1, unmarked and Terminal profiles, an extra key, unavailable
host admission, duplicates and the 32-display limit.

The coordinator checks read source. They cover the offer, refusal before switching and
the creation check. The test opens no connection and creates no display.
