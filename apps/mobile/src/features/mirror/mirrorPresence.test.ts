import { expect, it } from "vite-plus/test";

import { mirrorPresence, retiresMirrorOnAppState } from "./mirrorPresence";

it("keeps the session through a foreground interruption but stops interaction", () => {
  // iOS reports `inactive` for the notification panel, Control Centre, the
  // app-switcher preview and a call banner; the app never left the foreground.
  expect(mirrorPresence("inactive", true, "ios")).toEqual({
    interactive: false,
    foreground: true,
  });
  expect(retiresMirrorOnAppState("inactive", "ios")).toBe(false);
});

it("keeps the session interactive only while the app is active and focused", () => {
  expect(mirrorPresence("active", true, "ios")).toEqual({ interactive: true, foreground: true });
  expect(mirrorPresence("active", false, "ios")).toEqual({
    interactive: false,
    foreground: false,
  });
  expect(mirrorPresence("inactive", false, "ios")).toEqual({
    interactive: false,
    foreground: false,
  });
});

it("still ends the route on a real background", () => {
  expect(mirrorPresence("background", true, "ios")).toEqual({
    interactive: false,
    foreground: false,
  });
  expect(retiresMirrorOnAppState("background", "ios")).toBe(true);
});

it("keeps an Android pause visible: split screen is not a leave", () => {
  // Android reports `background` on onPause, which also runs while the window
  // stays on screen in split screen, pop-up view or under the shade.
  expect(mirrorPresence("background", true, "android")).toEqual({
    interactive: true,
    foreground: true,
  });
  expect(retiresMirrorOnAppState("background", "android")).toBe(false);
  // The native onActivityStopped event is what retires the route there.
  expect(mirrorPresence("background", false, "android")).toEqual({
    interactive: false,
    foreground: false,
  });
});

it("treats the brief Android start-up value as foreground, not as a leave", () => {
  expect(mirrorPresence("unknown", true, "ios")).toEqual({
    interactive: false,
    foreground: true,
  });
  expect(retiresMirrorOnAppState("unknown", "ios")).toBe(false);
});

it("ends the route on an extension state, which is never a Mirror host", () => {
  expect(mirrorPresence("extension", true, "ios")).toEqual({
    interactive: false,
    foreground: false,
  });
  expect(retiresMirrorOnAppState("extension", "ios")).toBe(true);
  expect(retiresMirrorOnAppState("extension", "android")).toBe(true);
});

it("keeps a missing AppState as foreground: only a real leave ends the route", () => {
  expect(mirrorPresence(null, true, "ios")).toEqual({ interactive: false, foreground: true });
  expect(mirrorPresence(undefined, true, "ios")).toEqual({
    interactive: false,
    foreground: true,
  });
  expect(retiresMirrorOnAppState(null, "ios")).toBe(false);
  expect(retiresMirrorOnAppState(undefined, "ios")).toBe(false);
});
