/**
 * Vectors for `reduceChrome`: a held dialog, focus or popover never tucks, an
 * old release cannot clear the hold that replaced it, and the last release
 * restarts the full idle wait. Pure rules with an injected clock; no React,
 * no timers, no source-text assertions.
 */

import { expect, test } from "vite-plus/test";

import {
  INITIAL_CHROME_STATE,
  autoTuckAllowed,
  newCapsuleHoldOwner,
  reduceChrome,
  type ChromeEnv,
  type ChromeHoldKey,
  type ChromeState,
} from "./mirrorChromePolicy.ts";

const floating: ChromeEnv = {
  active: true,
  floating: true,
  laptop: false,
  idleMs: 4000,
  tuck: true,
};

const holdKeys: ChromeHoldKey[] = [
  "confirm",
  "routeConfirm",
  "popover",
  "disconnecting",
  "screenReader",
  "keyboard",
];

function at(deadline: number | null): ChromeState {
  return { ...INITIAL_CHROME_STATE, visible: true, deadline };
}

test("a hold never tucks, an old release cannot clear its successor, and the last release gives a full fresh wait", () => {
  for (const key of holdKeys) {
    let state = at(4000);
    state = reduceChrome(state, { type: "hold", key, on: true }, floating, 3900);
    expect(state).toMatchObject({ visible: true, deadline: null });
    state = reduceChrome(state, { type: "tick" }, floating, 4000);
    state = reduceChrome(state, { type: "tick" }, floating, 60_000);
    expect(state).toMatchObject({ visible: true, deadline: null });
    state = reduceChrome(state, { type: "hold", key, on: false }, floating, 60_000);
    expect(state).toMatchObject({ visible: true, deadline: 64_000 });
    state = reduceChrome(state, { type: "tick" }, floating, 63_999);
    expect(state).toMatchObject({ visible: true, deadline: 64_000 });
    state = reduceChrome(state, { type: "tick" }, floating, 64_000);
    expect(state).toMatchObject({ visible: false, deadline: null });
  }

  let twoHolds = reduceChrome(at(4000), { type: "hold", key: "popover", on: true }, floating, 1000);
  twoHolds = reduceChrome(
    twoHolds,
    { type: "hold", key: "screenReader", on: true },
    floating,
    1100,
  );
  twoHolds = reduceChrome(twoHolds, { type: "hold", key: "popover", on: false }, floating, 2000);
  expect(twoHolds).toMatchObject({ visible: true, deadline: null });
  twoHolds = reduceChrome(
    twoHolds,
    { type: "hold", key: "screenReader", on: false },
    floating,
    3000,
  );
  expect(twoHolds).toMatchObject({ visible: true, deadline: 7000 });

  // The replacement capsule mounts while an old confirmation is still held.
  // Both mounts and both confirm openings allocate from the same sequence.
  newCapsuleHoldOwner();
  const firstConfirm = newCapsuleHoldOwner();
  let overlapping = reduceChrome(
    at(4000),
    { type: "hold", key: "confirm", on: true, owner: firstConfirm },
    floating,
    1000,
  );
  newCapsuleHoldOwner();
  const secondConfirm = newCapsuleHoldOwner();
  overlapping = reduceChrome(
    overlapping,
    { type: "hold", key: "confirm", on: true, owner: secondConfirm },
    floating,
    1100,
  );
  overlapping = reduceChrome(
    overlapping,
    { type: "hold", key: "confirm", on: false, owner: firstConfirm },
    floating,
    2000,
  );
  expect(overlapping).toMatchObject({ visible: true, deadline: null });
  overlapping = reduceChrome(overlapping, { type: "tick" }, floating, 60_000);
  expect(overlapping).toMatchObject({ visible: true, deadline: null });
  overlapping = reduceChrome(
    overlapping,
    { type: "hold", key: "confirm", on: false, owner: secondConfirm },
    floating,
    61_000,
  );
  expect(overlapping).toMatchObject({ visible: true, deadline: 65_000 });
});

test("a missed or stale release, docked chrome and an offscreen route all stay visible", () => {
  // A hold nobody released keeps the controls up forever; time never wins.
  let stuck = reduceChrome(
    at(4000),
    { type: "hold", key: "confirm", on: true, owner: 1 },
    floating,
    100,
  );
  stuck = reduceChrome(stuck, { type: "hold", key: "confirm", on: false, owner: 2 }, floating, 200);
  stuck = reduceChrome(stuck, { type: "tick" }, floating, 1_000_000);
  expect(stuck).toMatchObject({ visible: true, deadline: null });

  // Docked: even a stale deadline or an empty hold set cannot hide the only
  // Disconnect controls (there is no handle in the docked branch).
  let docked: ChromeState = { ...INITIAL_CHROME_STATE, visible: false, deadline: 500 };
  docked = reduceChrome(docked, { type: "tick" }, { ...floating, floating: false }, 600);
  expect(docked).toMatchObject({ visible: true, deadline: null });
  expect(autoTuckAllowed(docked, { ...floating, floating: false })).toBe(false);

  // Offscreen route: no timer is kept, and returning starts a full wait.
  let offscreen = reduceChrome(at(4000), { type: "env" }, { ...floating, active: false }, 5000);
  expect(offscreen).toMatchObject({ visible: true, deadline: null });
  offscreen = reduceChrome(offscreen, { type: "env" }, floating, 9000);
  expect(offscreen).toMatchObject({ visible: true, deadline: 13_000 });
});

test("controls stay visible by default: without the opt-in no wait arms or hides", () => {
  const noTuck: ChromeEnv = { ...floating, tuck: false };
  let state = reduceChrome(INITIAL_CHROME_STATE, { type: "interact" }, noTuck, 1_000);
  expect(state).toMatchObject({ visible: true, deadline: null });
  state = reduceChrome(state, { type: "tick" }, noTuck, 1_000_000);
  expect(state).toMatchObject({ visible: true, deadline: null });
  // A hold and its release never arm a deadline either.
  state = reduceChrome(state, { type: "hold", key: "popover", on: true }, noTuck, 2_000);
  state = reduceChrome(state, { type: "hold", key: "popover", on: false }, noTuck, 3_000);
  expect(state).toMatchObject({ visible: true, deadline: null });
  expect(autoTuckAllowed(state, noTuck)).toBe(false);
});
