import { expect, it } from "vite-plus/test";

import { mirrorPresence, retiresMirrorOnAppState } from "./mirrorPresence";

it("keeps the session through a foreground interruption but stops interaction", () => {
  // iOS reports `inactive` for the notification panel, Control Centre, the
  // app-switcher preview and a call banner; the app never left the foreground.
  expect(mirrorPresence("inactive", true)).toEqual({ interactive: false, foreground: true });
  expect(retiresMirrorOnAppState("inactive")).toBe(false);
});

it("keeps the session interactive only while the app is active and focused", () => {
  expect(mirrorPresence("active", true)).toEqual({ interactive: true, foreground: true });
  expect(mirrorPresence("active", false)).toEqual({ interactive: false, foreground: false });
  expect(mirrorPresence("inactive", false)).toEqual({ interactive: false, foreground: false });
});

it("still ends the route on a real background", () => {
  expect(mirrorPresence("background", true)).toEqual({ interactive: false, foreground: false });
  expect(retiresMirrorOnAppState("background")).toBe(true);
});

it("treats the brief Android start-up value as foreground, not as a leave", () => {
  expect(mirrorPresence("unknown", true)).toEqual({ interactive: false, foreground: true });
  expect(retiresMirrorOnAppState("unknown")).toBe(false);
});

it("ends the route on an extension state, which is never a Mirror host", () => {
  expect(mirrorPresence("extension", true)).toEqual({ interactive: false, foreground: false });
  expect(retiresMirrorOnAppState("extension")).toBe(true);
});

it("keeps a missing AppState as foreground: only a real leave ends the route", () => {
  expect(mirrorPresence(null, true)).toEqual({ interactive: false, foreground: true });
  expect(mirrorPresence(undefined, true)).toEqual({ interactive: false, foreground: true });
  expect(retiresMirrorOnAppState(null)).toBe(false);
  expect(retiresMirrorOnAppState(undefined)).toBe(false);
});
