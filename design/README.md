# AppShare design system

One small set of tokens, read by every AppShare screen on the Mac, iPhone/iPad and Galaxy. Native controls throughout; AppShare supplies only colour, spacing and alignment. True OLED black, graphite and white, no colour accent. The logo is the existing two-window mark (`assets/appshare-logo.svg`, `StatusGlyph` on the Mac, `OffsetWindowMark` on Android). Do not redraw it.

## Source and enforcement

| What | Where |
| --- | --- |
| Token source, the only place to change a value | `design/tokens.json` |
| Generator and drift gate | `python3 scripts/design_tokens.py` writes the sources. `--check` fails on stale output or on a raw colour literal in an owned file. `--report` also lists literals elsewhere |
| Swift, Mac + iPhone/iPad | `vendor/sill/Sources/StreamProtocol/DesignTokens.swift` → `AppShareDesign.*` (generated, pure, no UI import) |
| Kotlin, Galaxy | `vendor/sill-android/protocol/src/main/kotlin/sill/protocol/DesignTokens.kt` → `DesignTokens.*` (generated) |
| Rule checks | `vendor/sill/Tests/checks/design-tokens` (Swift) and `protocol/src/test/.../DesignTokensTest.kt` (JVM) |

The script and both tests reject the same things: a non-neutral colour, a canvas other than `#000000`, a pair below its contrast floor, spacing off the scale, a geometry value off the 4-pt grid, a `textRail` that doesn't equal its parts, and a target below its platform floor.

Owned files may not contain `Color(white:)`, `Color(hex: 0x…)`, `NSColor(white:)`, `0xAARRGGBB` or `Color.BLACK/WHITE`. Each one wraps or reads tokens instead. If a line really needs a literal (a template glyph drawn in black), end it with `// design-literal-ok`. To bring a screen into the system, add its file to `OWNED` in the script.

## Native wrappers (the only colour entry points)

| Platform | Wrapper | Notes |
| --- | --- | --- |
| Mac | `AppShareAppearance` in `Sources/SillMenuBar/StatusGlyph.swift` | `canvas surface control outline(divider) secondary(supporting) ink(text) action onAction`, `divider` view, `apply(to:)`, `.appSharePrimaryAction()`, `.appShareSecondaryAction()`, `VerticalAlignment.appShareControlCenter`, `checkboxTextInset` |
| iPhone/iPad, workspace | `WorkspacePalette` in `iOSClient/EmbeddedNetworkSection.swift` | `canvas surface control divider supporting text action onAction` (old names `accent actionInk rule muted` alias them), `rowSeparator` (one pixel), `MacWorkspaceRow` |
| iPhone/iPad, live viewer | `Palette` in `iOSClient/StreamScreen.swift` | Viewer roles mapped to the same neutrals |
| Galaxy | `GalaxyChrome`, `DiscoveryStyle.palette` | Native Android Views with the shared neutral roles |

Lengths are not wrapped. Read `AppShareDesign.Space/Layout/MinTarget` or `DesignTokens.Space/Layout/MinTarget` at the call site, and never copy the number.

## Colour, by role

| Token | Value | Use | Never |
| --- | --- | --- | --- |
| canvas | `#000000` | Window and screen background | Grey backgrounds behind content |
| surface | `#202020` | Cards, grouped lists, bars, panels | Text colour |
| control | `#303030` | Custom control or field fill, checkbox/toggle tint | Large areas |
| divider | `#464646` | Hairlines, card outlines, the open/pressed step of a control | Text |
| supporting | `#BDBDBD` | Secondary text, captions, field labels, disabled-but-legible | Primary labels |
| text | `#FFFFFF` | Primary text and glyphs | — |
| action | `#FFFFFF` | The one primary action fill, focus ring, selection mark | More than one primary per view |
| onAction | `#000000` | Label on an action fill | — |
| state.actionPressed / pressOverlay | `#DCDCDC` / white 14 % | Android only, where views draw no pressed state | Apple platforms (the system draws it) |

Contrast floors: text ≥ 7:1 and supporting ≥ 4.5:1 on canvas, surface and control. onAction ≥ 7:1 on action. Divider ≥ 1.5:1. Status is carried by words and glyphs, never by hue. There is no red, green or blue state.

## Spacing and alignment

- Scale: **4 · 8 · 12 · 16 · 24** (`xs sm md lg xl`). Every gap and inset uses one of these values. Fixed native metrics (`checkboxTextInset` 20) are named constants, not literals.
- **Gutter 16**: leading and trailing inset of rows, cards and touch screens. **Window padding 24**: content inset of a Mac AppShare window.
- **Row anatomy**: `gutter 16 | iconSlot 28 | iconGap 12 | text … | iconGap 12 | accessorySlot 28 | gutter 16`. The accessory slot is reserved even when a row has no chevron or check, so text and accessories line up from row to row.
- **Text rail 56** (= gutter + iconSlot + iconGap): the leading edge of row text. Row dividers inset to it. Labels, helper text and buttons that belong to a list (sign-in, pair, “Paired Macs…”) start on it too, so their text lines up with the device names above them.
- **lineGap 4** between a title and its detail, or a field label and its field. A label sits above its field and shares the field's leading edge.
- **Adjacent controls share a centre line.** In an action row, give every button one control size (Mac: `.controlSize(.large)` on the row). When a pop-up has a label above it and sits beside a glyph or button, align on the control's centre with `.appShareControlCenter`, not on the centre of the label-plus-control stack.
- Radii: **controlRadius 8** for custom buttons and fields, **cardRadius 12** for cards. Native controls keep their system shape.
- **Hairline 1**: 1 pt on the Mac, one device pixel on iOS (`1 / displayScale`), at least 1 px on Android.

## Targets and type

| Platform | Minimum control height | How |
| --- | --- | --- |
| Mac | 28 pt (`MinTarget.mac`) | Native push buttons and pop-ups at `.controlSize(.large)` in action rows. Regular size is fine inside forms |
| iPhone/iPad | 44 pt (`MinTarget.ios`) | Hit area ≥ 44 × 44. List rows ≥ `rowMinHeight` 64 for two lines |
| Galaxy | 48 dp (`MinTarget.android`) | `minHeight`/`minWidth` ≥ 48 dp. Rows ≥ 64 dp |

Type uses the platform's own scaling: SwiftUI text styles (`.body`, `.subheadline`, `.headline`, `.caption`) and Android `sp`. Sizes are not tokens. When controls don't fit at large Dynamic Type or font scale, reflow rather than truncate or shrink. Use `ViewThatFits` from row to column on iOS, `fixedSize(horizontal: false, vertical: true)` for wrapping captions, and wrapping `LinearLayout`/scrolling on Android. Minimum heights stay minimums, so content may grow beyond them.

## Primary action

One per view, always the trailing button of the action row:
- Mac: `.appSharePrimaryAction()` plus `.keyboardShortcut(.defaultAction)`. This gives a white fill with a black label instead of the system blue.
- iOS: `.buttonStyle(.borderedProminent).tint(WorkspacePalette.action).foregroundStyle(WorkspacePalette.onAction)`.
- Android: `DiscoveryStyle.styleAction(view, primary = true)`.

Secondary actions are native bordered or plain buttons at the same control size.

## Galaxy presentation

The Galaxy viewer uses [Material 3 patterns for Android Views](https://github.com/material-components/material-components-android/blob/master/docs/getting-started.md) with AppShare's neutral tokens. Use `GalaxyChrome` for action states and app-owned sheets. The cover screen uses a single-column Mac list at narrow widths. The app chooser keeps catalog tabs and search together and reserves a disclosure indicator for entries that open another list. Use the current unobstructed pane for sheets when the hinge divides the window. [Samsung large-screen and foldable layout guidance](https://developer.samsung.com/one-ui/largescreen-and-foldable/large_screen_layout.html)

File and update downloads show progress above the system or keyboard inset without taking focus from the app chooser or viewer. An update identifies its version and build. The **Install Update** action hands off to Android's package confirmation.

| Galaxy surface | Where to verify it |
| --- | --- |
| Your Macs, empty and paired states, list and tiles, AppShare Network | `ChooserScreen` and `DiscoveryScaffold` |
| Add a Mac, pairing code, permissions, and pairing QR scanner | `MainActivity` and `NetworkPairScanner` |
| Running and All Apps, search, app window list, and the active-session chooser | `WindowChoiceDialog` |
| Viewer toolbar, menus, connection states, session controls, Settings, and device microphone | `StreamView`, `MainActivity`, and `MicUi` |
| Full-screen Terminal and its text, keyboard, link, and end-session controls | `MacTerminalPane` |
| Incoming file consent, progress, and save, plus Galaxy update check, download, verification, and install | `FileTransferHost` and `GalaxyUpdate` |

For rendered acceptance, exercise the cover and open screen plus book and tabletop postures. Check larger text, TalkBack focus, keyboard-visible sheets, pairing without camera access, an update across a posture change, and Lock or Disconnect during a transfer.

## Surface parity

Tokens make the screens look alike; `design/surfaces.json` makes them *say and offer* the same things in the same order. It lists, for each shared screen, the slots a person sees (heading, text, row, primary, secondary, toggle, menu, menu item, destructive), their exact words and the capabilities that show them. **The iPad is canonical.** iPhone and Galaxy produce the same slot sequence for the same state; anything else is drift, even when it looks useful (an extra Android footer action, a second primary, "Controls" where the iPad says "Session controls", a different header or menu order on the same grant).

| Surface | What it covers |
| --- | --- |
| `chooser` | Your Macs: title, list/tile switch, status, platform permission guidance when available, Mac rows, AppShare Network card (status, Sign In / Sign Out / Cancel, hint, peer rows, Cancel Connection), Search Nearby, Add a Mac… |
| `session.header` | Over a shared window: identity heading, the app's menus, Compose, Session controls |
| `session.more` | Session controls grouped by app selection, view, settings and updates, and window actions. The standard sequence ends with Disconnect. |

On iPhone, Disconnect is the first action in the scoped Session controls menu at every viewport size. When the usable page is under 500 pt tall, including the Duo’s tabletop controls page, Settings stays at the top level and secondary actions use native submenus. The standard `session.more` sequence applies to iPad and Galaxy capture comparisons.

The Mac is the host, not a viewer, so its screens aren't compared slot by slot. Viewer text that points at a Mac control uses the Mac's own words (`host.terms`: AppShare Network, Pair Device, Stop Sharing). Native gestures, hit sizes, sheets and system menus stay native. The contract sets order, words and conditions, not rendering.

**Changing a screen** means changing the contract first: edit `surfaces.json` (iPad wording), run `python3 scripts/surface_parity.py bindings`, then make every viewer match. `AppShareSurfaces` (Swift, `StreamProtocol`) and `Surfaces` (Kotlin, `sill.protocol`) are generated tables of the same slots. A screen that builds its controls from `visible(slots, caps)` cannot drift in order or wording, and it styles only the slot whose role is `primary` as primary.

### Checking

```
python3 scripts/surface_parity.py check            # spec rules, binding freshness, every capture
python3 scripts/surface_parity.py check --strict   # also fails a state missing a required capture
python3 scripts/surface_parity.py expect chooser.one-paired-signed-out
python3 scripts/surface_parity.py compare session.more.scoped design/parity/captures/session.more.scoped/*.uia.xml
python3 scripts/surface_parity.py self-test         # the parser and matcher's own tests (not captures)
```

Spec rules: each state has at most one primary, no two actions share a label, every condition is a declared capability.

### Captures

The comparison runs on real accessibility trees from production builds, never hand-written ones. Save them as `design/parity/captures/<state>/<viewer>.ax.txt` or `<viewer>.uia.xml`, where `<viewer>` is `ipad`, `iphone` or `galaxy`. Use the synthetic Mac names and app from the state's `values` ("Parity Mac A", "Parity Notes"), a disposable test host and test identities.

- **iPad / iPhone**: launch a DEBUG build with `-SillAXDump 3` and keep the `ax:` lines it prints. For `session.more`, open Session controls before the dump fires.
- **Galaxy**: `adb shell uiautomator dump /sdcard/ui.xml && adb pull /sdcard/ui.xml galaxy.uia.xml`, with the popup open for `session.more`. A future DEBUG dump in the same `ax:` format is also accepted.
- **Provenance** is required: `# build: <git sha>`, `# device: <model, OS>` and `# captured: <date, who>` at the top of an `.ax.txt` file, or as `key: value` lines in `<viewer>.meta` beside the capture. The check refuses a capture without them.

Each capture is reduced to contract slots and compared with the contract and with the iPad capture of the same state. The check reports missing and extra elements, order, duplicates, changed words, and the action-or-text role. When a dump carries `traits button,header,primary`, it also catches a second or misplaced primary. States require iPad and Galaxy captures by default. Platform-specific states list their required viewers in `captureViewers`. A state missing a required capture is reported as PENDING.


## AppShare Network icon

The Apple and Galaxy account rows render the same template from [network.svg](../assets/icons/network.svg). Its 20-point/dp image sits in the shared 28-point/dp icon slot. Run `python3 scripts/network-icon.py` after changing its geometry and `python3 scripts/network-icon.py --check` to verify the shipped native resource copies. Do not substitute a platform-provided globe or a separate Canvas drawing.
