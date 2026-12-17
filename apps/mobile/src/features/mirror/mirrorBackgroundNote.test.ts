/**
 * Vectors for `mirrorBackgroundNote`: the warning exists only between a live
 * share and the real background, and `inactive` alone is a warning, not a
 * claim that sharing already stopped (the session survives it).
 */

import { expect, it } from "vite-plus/test";

import { mirrorBackgroundNote } from "./mirrorBackgroundNote.ts";

const NOTE = "Sharing stops when AppShare goes to the background.";

it("warns while a live share is about to leave the foreground", () => {
  expect(mirrorBackgroundNote({ appState: "inactive", sharing: true })).toBe(NOTE);
});

it("says nothing while the app is active or already gone", () => {
  expect(mirrorBackgroundNote({ appState: "active", sharing: true })).toBeNull();
  // `background` is already gone: the route retires the share there.
  expect(mirrorBackgroundNote({ appState: "background", sharing: true })).toBeNull();
  expect(mirrorBackgroundNote({ appState: "extension", sharing: true })).toBeNull();
  // The brief Android start-up value is not a leave.
  expect(mirrorBackgroundNote({ appState: "unknown", sharing: true })).toBeNull();
  expect(mirrorBackgroundNote({ appState: null, sharing: true })).toBeNull();
});

it("says nothing when no share is live", () => {
  for (const appState of ["inactive", "background", "active"]) {
    expect(mirrorBackgroundNote({ appState, sharing: false })).toBeNull();
  }
});
