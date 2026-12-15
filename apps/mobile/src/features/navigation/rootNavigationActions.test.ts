import { expect, it } from "vite-plus/test";

import { openConnections, openSettings } from "./rootNavigationActions";

function recorder(routes: readonly string[] = ["Connections"]) {
  const actions: unknown[] = [];
  return {
    actions,
    navigation: {
      getState: () => ({
        index: routes.length - 1,
        routes: routes.map((name) => ({ name })),
      }),
      dispatch: (action: unknown) => {
        actions.push(action);
      },
    } as never,
  };
}

it("pops back to an existing Connections route instead of pushing another", () => {
  const { actions, navigation } = recorder(["Connections", "SettingsAppearance"]);
  openConnections(navigation, { compose: 42 });
  expect(actions).toEqual([
    { type: "POP_TO", payload: { name: "Connections", params: { compose: 42 } } },
  ]);
});

it("pushes Connections only when it is absent", () => {
  const { actions, navigation } = recorder(["SettingsAppearance"]);
  openConnections(navigation);
  expect(actions).toEqual([
    { type: "NAVIGATE", payload: { name: "Connections", params: undefined } },
  ]);
});

it("reuses an existing Settings route and pushes it once when absent", () => {
  const existing = recorder(["Connections", "SettingsAppearance"]);
  openSettings(existing.navigation);
  expect(existing.actions).toEqual([
    { type: "POP_TO", payload: { name: "SettingsAppearance", params: undefined } },
  ]);

  const missing = recorder(["Connections"]);
  openSettings(missing.navigation);
  expect(missing.actions).toEqual([
    { type: "NAVIGATE", payload: { name: "SettingsAppearance", params: undefined } },
  ]);
});
