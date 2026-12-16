import * as NodeModule from "node:module";
import { expect, it } from "vite-plus/test";

import type { RootStackParamList } from "../../Stack";

// The root stack's own router, resolved without loading @react-navigation/native (it pulls in
// react-native). Same pattern as useTerminalExitNavigation.test.tsx.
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

it("reaches the license detail from a fresh Connections launch and backs out to it", () => {
  const router = StackRouter({ initialRouteName: "Connections" });
  let state = router.getInitialState(options);
  const names = () => state.routes.map((route) => route.name);
  const apply = (action: Parameters<typeof router.getStateForAction>[1]) => {
    const next = router.getStateForAction(state, action, options);
    if (!next) throw new Error(`Rejected ${action.type}`);
    state = router.getRehydratedState(next, options);
  };

  // Fresh launch: Connections is the only route, so the settings action is the only way in.
  expect(names()).toEqual(["Connections"]);

  apply(CommonActions.navigate("SettingsAppearance"));
  expect(names()).toEqual(["Connections", "SettingsAppearance"]);

  // The Language picker is a Settings page of its own, opened from the Settings list.
  apply(CommonActions.navigate("SettingsLanguage"));
  expect(names()).toEqual(["Connections", "SettingsAppearance", "SettingsLanguage"]);
  apply(CommonActions.goBack());
  expect(names()).toEqual(["Connections", "SettingsAppearance"]);

  // The AppShare Network page is a sibling Settings page, reached the same way.
  apply(CommonActions.navigate("SettingsAppShareNetwork"));
  expect(names()).toEqual(["Connections", "SettingsAppearance", "SettingsAppShareNetwork"]);
  apply(CommonActions.goBack());
  expect(names()).toEqual(["Connections", "SettingsAppearance"]);

  apply(CommonActions.navigate("SettingsOpenSourceLicenses"));
  expect(names()).toEqual(["Connections", "SettingsAppearance", "SettingsOpenSourceLicenses"]);

  apply(CommonActions.navigate("SettingsOpenSourceLicense", { entryKey: "license-key" }));
  expect(names()).toEqual([
    "Connections",
    "SettingsAppearance",
    "SettingsOpenSourceLicenses",
    "SettingsOpenSourceLicense",
  ]);
  expect(state.routes.at(-1)?.params).toEqual({ entryKey: "license-key" });

  // Back walks the same chain down to the fresh Connections screen.
  for (const expected of [
    ["Connections", "SettingsAppearance", "SettingsOpenSourceLicenses"],
    ["Connections", "SettingsAppearance"],
    ["Connections"],
  ]) {
    apply(CommonActions.goBack());
    expect(names()).toEqual(expected);
  }
});
