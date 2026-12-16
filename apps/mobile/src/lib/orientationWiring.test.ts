/**
 * Wiring contract for `AppContent.reconcileOrientation`: a real root-stack
 * router sequence mapped to orientation events exactly as App.tsx does
 * (`routeName`/`routeKey` from the current route, `settled` only on
 * transitionEnd/gestureCancel), resolved functionally so duplicates keep the
 * same state object (React bails out: no native churn) and the encoded
 * snapshot stays `revision:key`.
 *
 * A React render test for App itself is impractical here: it needs
 * NavigationContainer plus the T3NativeControls MirrorOrientation native
 * view. The actual OS rotation lock lives in that native module and is
 * device-only. This covers the whole JS side of the wiring instead.
 */

import * as NodeModule from "node:module";
import { expect, test } from "vite-plus/test";

import type { RootStackParamList } from "../Stack";
import {
  INITIAL_ORIENTATION_STATE,
  encodeOrientationSnapshot,
  resolveOrientation,
  type OrientationEvent,
  type OrientationState,
} from "./orientationPolicy.ts";

// The root stack's own router, resolved without loading @react-navigation/native (it pulls in
// react-native). Same pattern as settingsReachability.test.ts.
const requireNavigation = NodeModule.createRequire(
  NodeModule.createRequire(import.meta.url).resolve("@react-navigation/native/package.json"),
);
const { CommonActions, StackRouter } = requireNavigation("@react-navigation/routers") as {
  CommonActions: typeof import("@react-navigation/native").CommonActions;
  StackRouter: typeof import("@react-navigation/native").StackRouter;
};

// Every route in RootStackParamList. The `satisfies` check fails typecheck if a name is not a
// real root route, and the router rejects names it was not given.
const routeNames = [
  "Connections",
  "Mirror",
  "HomeTerminal",
  "SettingsAppearance",
  "SettingsLanguage",
  "SettingsAppShareNetwork",
  "SettingsOpenSourceLicenses",
  "SettingsOpenSourceLicense",
] as const satisfies ReadonlyArray<keyof RootStackParamList>;

const options = {
  routeNames: [...routeNames],
  routeParamList: {},
  routeGetIdList: {},
};

type RouterState = ReturnType<ReturnType<typeof StackRouter>["getInitialState"]>;

function topEvent(state: RouterState, settled: boolean): OrientationEvent {
  const route = state.routes[state.index];
  return { routeName: route?.name, routeKey: route?.key, settled };
}

/** The native `snapshot` prop App.tsx renders for this state. */
function nativeProp(state: OrientationState): string {
  return encodeOrientationSnapshot({ revision: state.revision, key: state.heldKey });
}

test("router sequence grants, holds mid-transition, and releases with no duplicate churn", () => {
  const router = StackRouter({ initialRouteName: "Connections" });
  let navigation = router.getInitialState(options);
  const apply = (action: Parameters<typeof router.getStateForAction>[1]) => {
    const next = router.getStateForAction(navigation, action, options);
    if (!next) throw new Error(`Rejected ${action.type}`);
    navigation = router.getRehydratedState(next, options);
  };

  let orientation = INITIAL_ORIENTATION_STATE;
  // Exactly what AppContent.reconcileOrientation does: a functional update so a
  // duplicate (same state object back) bails out without touching native.
  const reconcile = (settled = false) => {
    orientation = resolveOrientation(orientation, topEvent(navigation, settled)).state;
  };
  const reconcileExpectingDuplicate = (settled = false) => {
    const before = orientation;
    const resolution = resolveOrientation(before, topEvent(navigation, settled));
    expect(resolution.state).toBe(before);
    expect(resolution.snapshot).toBeUndefined();
    reconcile(settled);
    expect(orientation).toBe(before);
  };

  // Fresh launch: onReady reports Connections, which owns nothing.
  reconcile();
  expect(orientation).toEqual({ heldKey: "", revision: 0 });
  expect(nativeProp(orientation)).toBe("0:");

  // Push Mirror: onStateChange + focus grant at once; transitionEnd is a duplicate.
  apply(CommonActions.navigate("Mirror", { selection: { id: "mac-1" } }));
  const mirrorKey = navigation.routes[navigation.index]?.key ?? "";
  expect(mirrorKey).toContain("Mirror");
  reconcile();
  expect(orientation).toEqual({ heldKey: mirrorKey, revision: 1 });
  expect(nativeProp(orientation)).toBe(`1:${mirrorKey}`);
  reconcileExpectingDuplicate(false);
  reconcileExpectingDuplicate(true);

  // Push Settings over Mirror: leaving holds mid-transition, settle releases once.
  apply(CommonActions.navigate("SettingsAppearance"));
  reconcile();
  expect(orientation).toEqual({ heldKey: mirrorKey, revision: 1 });
  expect(nativeProp(orientation)).toBe(`1:${mirrorKey}`);
  reconcileExpectingDuplicate(false);
  reconcile(true);
  expect(orientation).toEqual({ heldKey: "", revision: 2 });
  expect(nativeProp(orientation)).toBe("2:");
  reconcileExpectingDuplicate(true);

  // Pop back to Mirror: focus grants a new revision; settling it is a duplicate.
  apply(CommonActions.goBack());
  expect(navigation.routes[navigation.index]?.name).toBe("Mirror");
  reconcile();
  expect(orientation).toEqual({ heldKey: mirrorKey, revision: 3 });
  expect(nativeProp(orientation)).toBe(`3:${mirrorKey}`);
  reconcileExpectingDuplicate(true);

  // A cancelled gesture back onto the held owner lands without a new revision.
  apply(CommonActions.navigate("SettingsAppearance"));
  reconcile();
  expect(orientation).toEqual({ heldKey: mirrorKey, revision: 3 });
  apply(CommonActions.goBack());
  reconcile(true);
  expect(orientation).toEqual({ heldKey: mirrorKey, revision: 3 });
  expect(nativeProp(orientation)).toBe(`3:${mirrorKey}`);

  // Switching owners replaces the held key with one new revision.
  apply(CommonActions.navigate("HomeTerminal", { selection: { terminalId: "t-1" } }));
  const terminalKey = navigation.routes[navigation.index]?.key ?? "";
  expect(terminalKey).toContain("HomeTerminal");
  reconcile();
  expect(orientation).toEqual({ heldKey: terminalKey, revision: 4 });
  expect(nativeProp(orientation)).toBe(`4:${terminalKey}`);
  reconcileExpectingDuplicate(true);

  // Leaving the terminal settles back to a release, then stays quiet.
  apply(CommonActions.navigate("Connections"));
  reconcile();
  expect(orientation).toEqual({ heldKey: terminalKey, revision: 4 });
  reconcile(true);
  expect(orientation).toEqual({ heldKey: "", revision: 5 });
  expect(nativeProp(orientation)).toBe("5:");
  reconcileExpectingDuplicate(true);
  reconcileExpectingDuplicate(false);
});
