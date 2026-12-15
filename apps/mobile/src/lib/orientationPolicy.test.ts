/**
 * Vectors for `resolveOrientation`: owners grant at once, leaving holds the
 * grant until the transition settles, duplicates never churn the revision, and
 * a cancelled gesture lands back on the held owner. Pure rules only: no React,
 * no navigation, no source-text assertions.
 */

import { expect, test } from "vite-plus/test";

import {
  INITIAL_ORIENTATION_STATE,
  ROTATION_ROUTES,
  encodeOrientationSnapshot,
  isRotationRoute,
  resolveOrientation,
  type OrientationEvent,
  type OrientationSnapshot,
  type OrientationState,
} from "./orientationPolicy.ts";

const MIRROR_KEY = "Mirror-1";
const HOME_TERMINAL_KEY = "HomeTerminal-1";
const SETTINGS_KEY = "SettingsAppearance-1";
const CONNECTIONS_KEY = "Connections-1";

type Expected = {
  readonly heldKey: string;
  readonly revision: number;
  /** Omit when the resolution must be a duplicate with no snapshot. */
  readonly snapshot?: OrientationSnapshot;
};

type Step = {
  readonly event: OrientationEvent;
  readonly expected: Expected;
};

function focus(routeName: string, routeKey: string): OrientationEvent {
  return { routeName, routeKey, settled: false };
}

function settle(routeName: string, routeKey: string): OrientationEvent {
  return { routeName, routeKey, settled: true };
}

/**
 * Walks a sequence of events and checks the state table row by row. A row
 * without a snapshot must also return the previous state object unchanged.
 */
function drive(
  steps: readonly Step[],
  from: OrientationState = INITIAL_ORIENTATION_STATE,
): OrientationState {
  let state = from;
  for (const { event, expected } of steps) {
    const result = resolveOrientation(state, event);
    expect(result.state).toEqual({ heldKey: expected.heldKey, revision: expected.revision });
    expect(result.snapshot).toEqual(expected.snapshot);
    if (expected.snapshot === undefined) expect(result.state).toBe(state);
    state = result.state;
  }
  return state;
}

test("only Mirror and HomeTerminal own rotation", () => {
  expect([...ROTATION_ROUTES]).toEqual(["Mirror", "HomeTerminal"]);
  for (const name of ROTATION_ROUTES) expect(isRotationRoute(name)).toBe(true);
  for (const name of [
    "Connections",
    "SettingsAppearance",
    "SettingsAppShareNetwork",
    "",
    undefined,
  ]) {
    expect(isRotationRoute(name)).toBe(false);
  }
});

test("entering Mirror grants at revision 1; settle and repeated focus are duplicates", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
    { event: focus("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
  ]);
});

test("entering HomeTerminal grants its own key", () => {
  drive([
    {
      event: focus("HomeTerminal", HOME_TERMINAL_KEY),
      expected: {
        heldKey: HOME_TERMINAL_KEY,
        revision: 1,
        snapshot: { revision: 1, key: HOME_TERMINAL_KEY },
      },
    },
    {
      event: settle("HomeTerminal", HOME_TERMINAL_KEY),
      expected: { heldKey: HOME_TERMINAL_KEY, revision: 1 },
    },
  ]);
});

test("switching owners replaces the held key with one new revision", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("HomeTerminal", HOME_TERMINAL_KEY),
      expected: {
        heldKey: HOME_TERMINAL_KEY,
        revision: 2,
        snapshot: { revision: 2, key: HOME_TERMINAL_KEY },
      },
    },
    {
      event: settle("HomeTerminal", HOME_TERMINAL_KEY),
      expected: { heldKey: HOME_TERMINAL_KEY, revision: 2 },
    },
  ]);
});

test("pushing Settings over Mirror holds until settle, then releases once", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    {
      event: focus("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    {
      event: settle("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: "", revision: 2, snapshot: { revision: 2, key: "" } },
    },
    { event: settle("SettingsAppearance", SETTINGS_KEY), expected: { heldKey: "", revision: 2 } },
    { event: settle("Connections", CONNECTIONS_KEY), expected: { heldKey: "", revision: 2 } },
  ]);
});

test("a pending leave that returns to the owner keeps the same grant", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    { event: focus("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
    { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
  ]);
});

test("popping back to Mirror grants on focus; settle is a duplicate", () => {
  const released = drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    {
      event: settle("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: "", revision: 2, snapshot: { revision: 2, key: "" } },
    },
  ]);
  drive(
    [
      {
        event: focus("Mirror", MIRROR_KEY),
        expected: { heldKey: MIRROR_KEY, revision: 3, snapshot: { revision: 3, key: MIRROR_KEY } },
      },
      { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 3 } },
    ],
    released,
  );
});

test("a cancelled gesture returns to the held owner without a new revision", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("Connections", CONNECTIONS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
    { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 1 } },
  ]);
});

test("an initial deep link to an owner grants at revision 1", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
  ]);
  drive([
    {
      event: settle("HomeTerminal", HOME_TERMINAL_KEY),
      expected: {
        heldKey: HOME_TERMINAL_KEY,
        revision: 1,
        snapshot: { revision: 1, key: HOME_TERMINAL_KEY },
      },
    },
  ]);
});

test("an initial non-owner route stays at revision 0", () => {
  drive([
    { event: focus("Connections", CONNECTIONS_KEY), expected: { heldKey: "", revision: 0 } },
    { event: settle("SettingsAppearance", SETTINGS_KEY), expected: { heldKey: "", revision: 0 } },
    { event: { routeName: undefined, settled: true }, expected: { heldKey: "", revision: 0 } },
  ]);
});

test("an unready navigator holds a live grant instead of releasing it", () => {
  const granted = drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
  ]);
  drive(
    [
      {
        event: { routeName: undefined, settled: true },
        expected: { heldKey: MIRROR_KEY, revision: 1 },
      },
      {
        event: { routeName: "Mirror", settled: true },
        expected: { heldKey: MIRROR_KEY, revision: 1 },
      },
    ],
    granted,
  );
});

test("snapshots encode as revision:key and release as revision:", () => {
  expect(encodeOrientationSnapshot({ revision: 0, key: "" })).toBe("0:");
  expect(encodeOrientationSnapshot({ revision: 1, key: MIRROR_KEY })).toBe("1:Mirror-1");
  expect(encodeOrientationSnapshot({ revision: 2, key: "" })).toBe("2:");
});

test("a full journey emits one snapshot per real change with monotonic revisions", () => {
  drive([
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1, snapshot: { revision: 1, key: MIRROR_KEY } },
    },
    {
      event: focus("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 1 },
    },
    {
      event: settle("SettingsAppearance", SETTINGS_KEY),
      expected: { heldKey: "", revision: 2, snapshot: { revision: 2, key: "" } },
    },
    {
      event: focus("Mirror", MIRROR_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 3, snapshot: { revision: 3, key: MIRROR_KEY } },
    },
    { event: settle("Mirror", MIRROR_KEY), expected: { heldKey: MIRROR_KEY, revision: 3 } },
    {
      event: focus("Connections", CONNECTIONS_KEY),
      expected: { heldKey: MIRROR_KEY, revision: 3 },
    },
    {
      event: settle("Connections", CONNECTIONS_KEY),
      expected: { heldKey: "", revision: 4, snapshot: { revision: 4, key: "" } },
    },
    { event: settle("Connections", CONNECTIONS_KEY), expected: { heldKey: "", revision: 4 } },
    {
      event: focus("HomeTerminal", HOME_TERMINAL_KEY),
      expected: {
        heldKey: HOME_TERMINAL_KEY,
        revision: 5,
        snapshot: { revision: 5, key: HOME_TERMINAL_KEY },
      },
    },
    {
      event: settle("HomeTerminal", HOME_TERMINAL_KEY),
      expected: { heldKey: HOME_TERMINAL_KEY, revision: 5 },
    },
  ]);
});
