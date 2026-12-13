# Scoped field keyboard

## Round 1

The host advertises kind 207 to its paired control recipient after negotiating
the focused-field and scoped-window capabilities. Focus, window and app
activation notifications refresh the hint after 100 ms. The scoped window
watch also refreshes focus when the AX provider misses a notification. Repeated
reads of the same editor and state keep the same sequence.

The Galaxy and iPad open a native keyboard for ordinary text focus and offer a
keyboard button in the stream header. Existing tap-selected editors take
priority. Scoped focus changes retire the input and any local composition.
Normalized field geometry keeps the editor visible when the keyboard covers part
of the picture.

The host binds kind 8 typing to the live scope and hint sequence. It checks the
frontmost app, the shared window or its sheet, editor identity and protection
again immediately before posting a process-targeted Quartz keyboard event.
Text uses a neutral virtual key with a Unicode payload. Editing keys use the
HID mapping and allow Shift. Secure focus is metadata only, and Secure Event
Input closes the posting path regardless of which process owns it.

The Passwords unlock prompt, secure AX writes and secure-field posting probes
were not exercised. Plain-field event delivery across a live Mac and device
session still needs qualification.

### Verification

- `swift build -c release` and all 102 checks in `Tests/checks/run-all.sh`
  passed. The new focus check passed 31 assertions.
- `./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug` passed
  with 156 protocol tests and 29 app tests.
- The Release iPad simulator build passed with task-local DerivedData and
  `CODE_SIGNING_ALLOWED=NO`.
- `git diff --check` passed. The production diff adds no logging calls.


## Round 2

The coordinator measured the Passwords unlock field on macOS 27 on
2026-11-24. Passwords owned Secure Event Input and exposed an in-process
`AXSecureTextField` under its standard window. The Mac used the US layout.
Each route attempted three events and the field was cleared between runs.

| Posting route | Character count |
| --- | --- |
| Process-targeted, neutral keycode with Unicode | 0 → 0 |
| Process-targeted, real layout keycodes | 0 → 0 |
| HID tap, neutral keycode with Unicode | 0 → 0 |
| HID tap, real layout keycodes | 0 → 3 |
| HID tap, real layout keycodes with matching Unicode | 0 → 3 |
| Session tap, real layout keycodes | 0 → 3 |
| HID tap, Shift flag or explicit Shift down/up | 0 → 3 |
| Accessibility value replacement | 0 → 3 |

AppShare posts real layout keycodes at the HID tap with matching Unicode
and a Shift flag when needed. The host rechecks scope, control, frontmost
app, window or attached sheet, focus and modifiers before each key edge.
When Secure Event Input is active, the current console-session owner must
be the shared app or the focused element's process within the scoped AX
tree. Unknown owners, SecurityAgent and loginwindow are refused.

Generation 2 allows an exact text or secure hint to authorize typing.
The header button can explicitly open a keyboard while the hint is
`none`. Manual input carries the same scope and sequence and requires
that the live focused element belong to the shared window or sheet. A
new hint replaces the manual binding. Both clients use private keyboard
traits for secure and manual input.

### Disposable AppKit fixture

From `vendor/sill`, run `Tests/checks/scoped-field-focus/fixture/run.sh`
in the local desktop session from an Accessibility-authorized terminal.
Leave the Mac idle while the fixture is frontmost. It checks at least
three seconds of HID idle before each case and checks focus before each
event. The fixture uses the production posting source and prints equality
booleans. The test quits its app and removes the disposable bundle.

| Fixture result | Secure | Ordinary |
| --- | --- | --- |
| Lowercase equality | true | true |
| Uppercase equality | true | true |
| Digit equality | true | true |
| Shifted-symbol equality | true | true |
| Backspace equality | true | true |
| Character outside the layout | refused = true | equality = true |

The ordinary field also accepted HID posting for layout characters. Its
process-targeted Unicode fallback delivered the character outside the layout
while Secure Event Input was off. Secure and manual input use layout keycodes
throughout.

The round tested AppKit delivery and built both mobile clients. A live paired
session with the Passwords unlock window and device-specific keyboard behavior
remain to be verified.

### Verification

- The Mac release build and all 102 checks in `Tests/checks/run-all.sh`
  passed. The focused-field check passed 45 assertions. During the iTerm
  socket check, a disposable ordinary field was frontmost to keep Secure
  Event Input off for that check.
- Android protocol and app unit tests passed, with 156 and 30 tests.
  The debug APK assembled.
- The Release iPad simulator build passed for arm64 and x86_64 using
  task-local DerivedData and `CODE_SIGNING_ALLOWED=NO`.
- `git diff --check` passed, and the production diff adds no payload logging.

## Round 3: review fixes

Every press checks the layout, focus, modifiers and applicable Secure Event
Input gates before key-down. Once the host posts a key-down, it sends the
paired key-up on the same route with cleared flags, even if focus changes.

The host also checks that system-wide Accessibility reports the shared app
or focused element's process and the same focused element as the scoped AX
path. A failed or timed-out read refuses the press. Visible on-screen
windows at the pop-up menu level or higher block posting. The cursor layer
is excluded. While Secure Event Input is active, both the owner and focused
element must belong to the shared process. The executable check also
refuses system authentication agents.

The Galaxy keyboard button cancels an outstanding field tap and opens the
keyboard immediately when the scoped input is available. Automatic text
focus allows up to 900 ms from the tap for an inline or field grant. A grant
that arrives after the grace period can still take over within its original
lifetime. Secure focus keeps its existing behavior. The iPad already opens the
focused keyboard without waiting for a pending tap.

### Verification

- `swift build -c release` passed. All 102 checks in `Tests/checks/run-all.sh`
  passed, including 54 focused-field assertions. A disposable ordinary field
  took focus before the suite and kept Secure Event Input off for `iterm-input`.
- The live fixture passed all secure and ordinary delivery checks from Round 2.
  The idle desktop had two menu-bar windows at level 24 and one cursor window.
  No windows met the pop-up filter at rest. A context menu added one matching
  window. A second process's non-activating panel became key while the shared
  fixture stayed frontmost and kept its app-level AX focus. Both cases emitted
  zero events.
- `./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug` passed
  with 156 protocol tests and 32 app tests. The iPad source was inspected for
  the pending-tap gate. No iPad changes were needed.
