# Mobile navigation

Home and thread routes share the [root native stack](../../apps/mobile/src/Stack.tsx) so UIKit
animates headers within one navigation controller; the iPad sidebar has its own stack. See
[Mobile layout](./11_mobile-layout.md) for how the stack maps to columns, sheets, and panes.

## Selecting versus drilling in

Opening a page has two intents:

- **Select** replaces the workspace's active detail page via
  [`selectWorkspaceDetail`](../../apps/mobile/src/features/layout/workspace/workspace-detail-selection.ts),
  preserving route keys when updating in place across phones and splits.
- **Drill in** pushes a page onto the stack with `StackActions.push` so Back returns.

Lint rejects `navigate` to `Thread` or `PullRequest` because its behavior depends on what happens to
be on top. Never infer navigation intent from transition events (UIKit emits them for sidebar
appearances too). Settings pages beside the list share one native screen whose content swaps so
navigating between settings does not pop/push the column or unmount its header.

## UIKit and `react-native-screens` fork constraints

The [react-native-screens fork](../../apps/mobile/deps/README.md#react-native-screens) preserves native header
behavior that is easy to break:

- Keep the brand in `headerTitle` (UIKit on iOS 26.5 morphs a background-free leading toolbar item
  into the next screen's back button).
- Keep the empty native label supplying custom title geometry so UIKit's scroll-edge fade recognizes
  Fabric text views.
- Keep independent caches for leading, trailing, and center item groups (and header config) so
  rebuilding an unchanged group does not pull buttons out of an active UIKit animation.
- Horizontal `ScrollView`s at their leading edge must yield to the full-screen back gesture.
- Register header scroll views only through
  [`NativeScrollViewMarker`](../../apps/mobile/src/native/NativeScrollViewMarker.tsx) or
  `NativeScrollView` (lint enforces this): shifting via bounds origin rather than content offset
  avoids React Native layout passes resetting scroll position under the side bar.

## The paired-Mac Terminal outlives its route

A pushed screen detaches the covered screen's native subtree (Android drops lower fragments, iOS
sets the window to nil), and a detached `HomeTerminal` view treats that as final. So the native
Terminal is not owned by its route: [`HomeTerminalHost`](../../apps/mobile/src/features/terminal/HomeTerminalHost.tsx)
renders it as the first sibling below the navigator, at the rect
[`HomeTerminalRouteScreen`](../../apps/mobile/src/features/terminal/HomeTerminalRouteScreen.tsx)
measures. The route keeps the whole session machine (admission, generation, input queue) and only
publishes the admitted selection, the measured frame, the theme and `viewerActive` to the host.
Blur or a covering screen never retires the owner: `viewerActive` gates input, IME and
accessibility on both natives, and only a real dismiss, the explicit end, a cancellation or a
native final phase retires it. The route card is transparent (`contentStyle` plus no body
background) so the host shows through; do not give it an opaque background while a session is
live.

Touch-through to the native view below the navigator still depends on the react-native-screens
fork exposing per-screen pass-through; the JS side keeps the content area pointer-transparent for
that.

A transparent route card with `box-none` content is not enough on its own. The screen's own
content wrapper never receives `pointerEvents` — `ScreenStackItem` forwards only
style/contentStyle to `DebugContainer`/`ScreenContentWrapper` — and the native containers around
it are hit-testable by default: `RNSStackHostComponentView`, the `UINavigationController` view,
and `RNSStackScreenComponentView` on iOS; the screen view and its fragment container
(`ScreensFrameLayout` in legacy `ScreenFragment`, `StackHeaderCoordinatorLayout` in
`StackScreenFragment`) on Android. The new-arch `StackHost`/`StackContainer` views also always
hit-test. So the card still eats every touch even when its JS subtree opts out.

The pnpm patch on `@react-navigation/native-stack` covers only React Navigation's wrapper, not the
individual `react-native-screens` screens. The pass-through therefore belongs in the
[react-native-screens fork](../../apps/mobile/deps/README.md#react-native-screens), versioned as
a new `5.0.0-t3.N` tarball: a per-screen opt-in that propagates
`pointerEvents="box-none"`/`"none"` from the screen item to the screen content wrapper natively —
iOS `RNSScreenContentWrapper` plus the screen view, navigation-controller view and stack host;
Android the screen view plus its fragment container — while interactive children keep their own
hit-testing. Do not implement this as a pnpm patch: `.pnpmfile.cjs` fails the install when
`patchedDependencies` names a `file:deps/` fork, since the next tarball would drop the patch
without a trace.

There is no JS seam to unit-test here (`@react-navigation/native-stack` renders
`ScreenStackItem` internally and `contentStyle` carries style only), so verification is
device-only: with the rebuilt tarball, taps in the transparent terminal area must reach the
hoisted native view on iOS and Android while header buttons and in-card controls still respond.

## Native media presentations

- iOS uses AVKit for full-screen video, Quick Look for documents, and our own
  [image viewer](../../apps/mobile/modules/t3-native-controls/ios/T3NativeImageViewer.swift) for
  images (Quick Look drags images during swipe/dismiss). Do not layer a custom UIKit zoom transition
  over AVKit or Quick Look—it breaks AVKit's Close action and Quick Look's interactive dismiss.
- Thumbnail registrations hold weak references and resolve promises only after dismissal so callers
  keep local file leases alive. Treat dismissal as pending until UIKit finishes its transition;
  video cleanup must restore the prior audio configuration without deactivating the shared audio
  session.
- Pin the initial signed asset URL for a video preview's lifetime (reacting to token refreshes
  restarts playback), and copy Quick Look inputs into a temporary directory so preview/sharing
  cannot mutate workspace files.
