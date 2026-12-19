import { expect, test } from "vite-plus/test";

import {
  EMPTY_MIRROR_SCREEN_STATE,
  keepMirrorScreenState,
  readMirrorScreenState,
} from "./mirrorScreenState.ts";

test("an unknown press reads the empty record", () => {
  expect(readMirrorScreenState("state-test-unknown")).toEqual(EMPTY_MIRROR_SCREEN_STATE);
});

test("one field at a time merges into the press's record", () => {
  const key = "state-test-merge";
  keepMirrorScreenState(key, { zoom: "fill" });
  keepMirrorScreenState(key, { input: "touchpad" });
  keepMirrorScreenState(key, { keyboard: true });
  expect(readMirrorScreenState(key)).toEqual({
    zoom: "fill",
    input: "touchpad",
    keyboard: true,
  });
  // A later answer for one field replaces only that field.
  keepMirrorScreenState(key, { zoom: "fit" });
  expect(readMirrorScreenState(key)).toEqual({
    zoom: "fit",
    input: "touchpad",
    keyboard: true,
  });
});

test("presses never read each other's record", () => {
  keepMirrorScreenState("state-test-a", { zoom: "fill" });
  keepMirrorScreenState("state-test-b", { zoom: "fit" });
  expect(readMirrorScreenState("state-test-a").zoom).toBe("fill");
  expect(readMirrorScreenState("state-test-b").zoom).toBe("fit");
});

test("the oldest press goes when the map is full, so a run cannot leak", () => {
  const prefix = "state-test-bound";
  // One past the eight records the map keeps.
  for (let index = 0; index < 9; index++) {
    keepMirrorScreenState(`${prefix}-${index}`, { zoom: "fill" });
  }
  expect(readMirrorScreenState(`${prefix}-0`)).toEqual(EMPTY_MIRROR_SCREEN_STATE);
  expect(readMirrorScreenState(`${prefix}-1`).zoom).toBe("fill");
  expect(readMirrorScreenState(`${prefix}-8`).zoom).toBe("fill");
});
