# AppShare design system

One set of tokens, read by every AppShare screen on the Mac, iPhone/iPad and Galaxy. Native controls throughout; AppShare supplies colour, spacing, alignment and a few shared components. True OLED black and graphite, with one brand hue, **Tide** (cyan, about 189°), for the single primary action, focus, selection and links. Status has its own hues, but words and glyphs carry the meaning; hue only reinforces it. Dark only. The logo is the existing two-window mark (`assets/appshare-logo.svg`, `StatusGlyph` on the Mac, `OffsetWindowMark` on Android). Do not redraw or tint it.

Untitled UI's public docs were a structural reference only (role names, size steps, button hierarchy, badge and featured-icon anatomy). No Untitled source, classes, CSS values, SVG, icons, Figma or package is used, and its purple brand scale is not. Every value here is AppShare's own.

## Source and enforcement

| What | Where |
| --- | --- |
| Token source, the only place to change a value | `design/tokens.json` (version 2) |
| Generator and drift gate | `python3 scripts/design_tokens.py` writes the sources. `--check` fails on stale output, a raw colour literal or system hue in an owned file, or a status hue outside the shared components. `--report` also lists literals elsewhere |
| Swift, Mac + iPhone/iPad | `vendor/sill/Sources/StreamProtocol/DesignTokens.swift` → `AppShareDesign.*` (generated, pure, no UI import) |
| Kotlin, Galaxy | `vendor/sill-android/protocol/src/main/kotlin/sill/protocol/DesignTokens.kt` → `DesignTokens.*` (generated) |
| Shared iPhone/iPad components | `vendor/sill/iOSClient/AppShareStyles.swift` |
| Rule checks | `vendor/sill/Tests/checks/design-tokens` (Swift) and `protocol/src/test/.../DesignTokensTest.kt` (JVM) |

The script rejects: hue outside the `rules.chroma` scales (`brand`, `success`, `warning`, `error`), a raw hue literal anywhere in the roles, a v1 name that is not an opaque neutral, a canvas other than `#000000`, a pair below its contrast floor (`rules.contrast`), spacing off the scale, a radius or geometry value off the 4-pt grid, a `textRail` that doesn't equal its parts, a target below its platform floor, component, motion or type steps that don't grow. The Swift check asserts the same on the generated values.

Owned files may not contain `Color(white:)`, `Color(hex: 0x…)`, `NSColor(white:)`, `0xAARRGGBB` or `Color.BLACK/WHITE`, nor a system hue (`.red`, `.blue`, `Color.RED`, `.accentColor`…). Each one wraps or reads tokens instead. If a line really needs a literal (a template glyph drawn in black), end it with `// design-literal-ok`. To bring a screen into the system, add its file to `OWNED` in the script.

**Status needs a word.** `text.{success,warning,error}`, `bg.*Subtle`, `border.error` and the status scale steps may be read only in the shared component files (`STATUS_HOMES` in the script). Each status component there requires a label: a badge's text, a featured icon's accessibility label, a code-cell error message.

## Tokens

| Group | Swift / Kotlin | Notes |
| --- | --- | --- |
| `scale.gray` 25–950 | `Gray.s300` / `Gray.S300` | Graphite. Keeps every v1 neutral |
| `scale.brand` 25–950 | `Brand` | Tide: `#2EC4DE` at 400 |
| `scale.success/warning/error` | `Success`, `Warning`, `Error` | Dark UI uses 200, 300, 400, 800, 950 |
| `role.bg/text/border/fg/action` | `Bg.surface`, `Text.tertiary`, `Action.primary` … | What code reads. Translucent roles add `…Alpha` (Swift) or carry alpha (Kotlin) |
| `color` (v1) | `Neutral.*` | v1 names, aliases of their roles. `action` stays white until the screen lanes move each primary to `action.primary` |
| `state` | `State.*` | `pressOverlay` white 14 %, `selectionText` Tide 35 %, v1 `actionPressed` |
| `space` | `Space.xs…xxxl` | 4 8 12 16 24 32 48 |
| `radius` | `Radius.xs…xl, full` | 4 8 12 16 24, `full` 999 (capsule) |
| `layout`, `minTarget` | unchanged from v1 | `controlRadius` = `radius.sm`, `cardRadius` = `radius.md` |
| `component` | `Component.Button.lg` … | Button, focus, icon, badge, featured icon, chip, code cell, progress, segment, empty state |
| `motion` | `Motion.fast` (Swift seconds, Kotlin `FAST_MS`) | 120 / 200 / 300 ms, modal scale-in 0.96. Reduce Motion: cross-fade |
| `type` | `TypeRole` (Swift enum, Kotlin sp + weight) | iOS maps each to a Dynamic Type style in `Font.appShare(_:)` |

## Native wrappers (the only colour entry points)

| Platform | Wrapper | Notes |
| --- | --- | --- |
| Mac | `AppShareAppearance` in `Sources/SillMenuBar/StatusGlyph.swift` | `canvas surface control outline secondary ink action onAction`, plus `tertiary actionPrimary focusRing`; `divider` view, `apply(to:)`, `.appSharePrimaryAction()`, `.appShareSecondaryAction()`, `VerticalAlignment.appShareControlCenter`, `checkboxTextInset` |
| iPhone/iPad, workspace | `WorkspacePalette` in `iOSClient/EmbeddedNetworkSection.swift` | v1 names (old `accent actionInk rule muted` alias them) and the v2 roles (`controlOpen scrim brandSubtle textTertiary textDisabled textBrand borderSecondary borderBrand focusRing fgSecondary fgBrand actionPrimary actionPrimaryPressed pressOverlay`), `rowSeparator`, `MacWorkspaceRow` |
| iPhone/iPad, live viewer | `Palette` in `iOSClient/StreamScreen.swift` | Viewer roles; `accent` and `muted` stay white until the stream lane moves them to `actionPrimary` and `textSecondary` |
| iPhone/iPad, components | `iOSClient/AppShareStyles.swift` | `Font.appShare(_:)`, `AppShareButtonStyle` + `AppShareButtonLabel`, `AppShareBadge`, `AppShareFeaturedIcon`, `AppShareEmptyState`, `AppShareChip`, `AppShareCodeCells` (+ `AppShareCodeEntry`) |
| Galaxy | `GalaxyChrome`, `DiscoveryStyle.palette` | Native Android Views with the shared roles |

Lengths are not wrapped. Read `AppShareDesign.Space/Radius/Layout/MinTarget/Component` or `DesignTokens.…` at the call site, and never copy the number.

## Colour, by role

| Role | Value | Use |
| --- | --- | --- |
| `bg.canvas` / `surface` / `control` / `controlOpen` | gray 950 / 900 / 800 / 700 | Screens; cards, bars, sheets; fields, secondary buttons, key caps; pressed or open step |
| `bg.scrim` | black 60 % | Behind sheets, cover fade, locked shade |
| `bg.brandSubtle`, `bg.{status}Subtle` | brand / status 950 | Selected row or tile, active bar toggle, Live badge; status badges and banners |
| `text.primary` / `secondary` / `tertiary` / `disabled` | white / gray 300 / 400 / 500 | Body; captions and labels; timestamps and placeholders; non-interactive labels only |
| `text.brand` | brand 300 | Links, inline actions |
| `text.onAction` | black | Label on a brand or status fill |
| `text.{status}` | status 300 | Inline status words |
| `border.primary` / `secondary` / `secondaryOnVideo` | gray 700 / 800 / white 12 % | Card and field outline, hairlines; tile outline, bar top edge; the same over video |
| `border.focus` / `brand` / `error` | brand 400 / brand 800 / error 400 | Focus ring 2 pt/dp; selected tile at rest; field error |
| `fg.primary` / `secondary` / `disabled` / `brand` | white / gray 300 / 500 / brand 400 | Glyphs; selection check, active indicator, toggle on, progress fill |
| `action.primary` / `primaryPressed` | brand 400 / 300 | **One** primary fill per view |
| `action.destructive` / `destructivePressed` | error 400 / 300 | Destructive primary (End Session, Unpair) |
| `action.linkPressed` | brand 200 | Pressed link label |

Contrast floors (all checked): text 7:1 on canvas, surface and control; secondary and tertiary 4.5:1; `text.onAction` 7:1 on every solid fill; brand text 7:1 on canvas and surface, 4.5:1 on control; status words 4.5:1 on surface; badge labels 7:1 on their subtle fill; focus ring 3:1; outlines 1.5:1. Never put a brand fill on more than one action in a view, on tabs or segmented controls, or on the logo.

## Spacing and alignment

- Scale: **4 · 8 · 12 · 16 · 24 · 32 · 48** (`xs sm md lg xl xxl xxxl`). Every gap and inset uses one of these values. Fixed native metrics (`checkboxTextInset` 20) are named constants, not literals.
- **Gutter 16**: leading and trailing inset of rows, cards and touch screens. **Window padding 24**: content inset of a Mac AppShare window.
- **Row anatomy**: `gutter 16 | iconSlot 28 | iconGap 12 | text … | iconGap 12 | accessorySlot 28 | gutter 16`. The accessory slot is reserved even when a row has no chevron or check, so text and accessories line up from row to row.
- **Text rail 56** (= gutter + iconSlot + iconGap): the leading edge of row text. Row dividers inset to it. Labels, helper text and buttons that belong to a list (sign-in, pair, “Paired Macs…”) start on it too, so their text lines up with the device names above them.
- **lineGap 4** between a title and its detail, or a field label and its field. A label sits above its field and shares the field's leading edge.
- **Adjacent controls share a centre line.** In an action row, give every button one control size (Mac: `.controlSize(.large)` on the row). When a pop-up has a label above it and sits beside a glyph or button, align on the control's centre with `.appShareControlCenter`, not on the centre of the label-plus-control stack.
- **Radii**: `xs 4` dense key caps and small badges, `sm 8` buttons, fields, segmented, code cells, `md 12` cards, thumbnails, Dock tiles, `lg 16` custom sheets, stream bar panel, PiP frame, `xl 24` Dock shelf and floating bar, `full` badges, chips, toggles, progress. Native controls keep their system shape.
- **Hairline 1**: 1 pt on the Mac, one device pixel on iOS (`1 / displayScale`), at least 1 px on Android.
- **Elevation**: no drop shadows on OLED. Depth comes from canvas → surface → control plus `border.primary`; over live video, bars use surface at 92 % with material and a `border.secondaryOnVideo` top edge.

## Targets and type

| Platform | Minimum control height | How |
| --- | --- | --- |
| Mac | 28 pt (`MinTarget.mac`) | Native push buttons and pop-ups at `.controlSize(.large)` in action rows. Regular size is fine inside forms |
| iPhone/iPad | 44 pt (`MinTarget.ios`) | Hit area ≥ 44 × 44, even for a 36 pt `sm` button. List rows ≥ `rowMinHeight` 64 for two lines |
| Galaxy | 48 dp (`MinTarget.android`) | `minHeight`/`minWidth` ≥ 48 dp. Rows ≥ 64 dp |

Type uses the platform's own scaling through ten roles: `display` (codes, transfer %), `screenTitle`, `title`, `headline`, `body`, `callout`, `footnote`, `caption`, `barLabel`, `mono`. On iOS use `Font.appShare(.role)` (Dynamic Type styles; never `.system(size:)`), on Galaxy `DesignTokens.TypeRole.*_SP` and `*_WEIGHT`. When controls don't fit at large Dynamic Type or font scale, reflow rather than truncate or shrink. Use `ViewThatFits` from row to column on iOS, `fixedSize(horizontal: false, vertical: true)` for wrapping captions, and wrapping `LinearLayout`/scrolling on Android. Minimum heights stay minimums, so content may grow beyond them.

Icons: SF Symbols on iPhone (monochrome; 16 inline, 20 in rows and bars, 24 in the Dock and toolbars), `ViewerGlyph` drawings on Galaxy in the same slots.

## Shared components (iPhone/iPad)

| Component | Anatomy |
| --- | --- |
| `AppShareButtonStyle(.primary/.secondary/.tertiary/.link/.destructivePrimary/.destructiveSecondary, size: .sm/.md/.lg, fullWidth:)` | Fill, label, border and pressed step from the roles; `sm` 36, `md` 44, `lg` 52 pt; padding 12/16; `radius.sm`; disabled dims the label only; keyboard focus draws a 2 pt Tide ring 2 pt outside. `AppShareButtonLabel` puts a 20 pt symbol or, while loading, a native spinner before the words |
| `AppShareBadge("Live", tone: .brand, kind: .dot)` | Capsule, 20 or 24 pt, caption medium. Gray: control fill, primary border, secondary label. Brand and status: 950 fill, 800 border, 200 label, 400 dot |
| `AppShareFeaturedIcon(_, size: .sm/.md/.lg, emphasis:)` / `(…, status:, label:)` | Circle 40/48/56 with a 20/24/28 glyph. Gray: surface + secondary glyph; brand: brandSubtle + Tide glyph; status: 950 + 300 glyph, label required |
| `AppShareEmptyState(systemImage:title:message:) { actions }` | Featured icon lg, 32, title, 8, body secondary (3 lines, reflowing at accessibility sizes), 24, actions; at most 360 pt wide |
| `AppShareChip(systemImage:label:) { trailing }` | Capsule 36 pt, surface fill, primary border, secondary glyph, callout label, optional link |
| `AppShareCodeCells(text, phase:)` | Six 48 × 56 cells, 3 + 3 (gap 12 between groups, 8 within), `display` digits, focus ring on the next cell, error border and message, one 200 ms shake per error (none with Reduce Motion). Pair with one hidden `.oneTimeCode` text field |

## Primary action

One per view, always the trailing button of the action row (stacked first on a narrow width or at large type):
- iOS: `.buttonStyle(AppShareButtonStyle(.primary))`, Tide fill with a black label. Screens still on v1 use `.buttonStyle(.borderedProminent).tint(WorkspacePalette.action).foregroundStyle(WorkspacePalette.onAction)` (white) until their lane moves them.
- Mac: `.appSharePrimaryAction()` plus `.keyboardShortcut(.defaultAction)`. White fill with a black label until the pairing lane moves it to `AppShareAppearance.actionPrimary`.
- Android: `DiscoveryStyle.styleAction(view, primary = true)`.

Secondary actions use `.secondary` (or a native bordered button) at the same control size. Destructive choices confirm through a native `confirmationDialog`.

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
