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
