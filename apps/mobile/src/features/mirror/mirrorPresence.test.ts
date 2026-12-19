import { expect, it } from "vite-plus/test";

import {
  MIRROR_BACKGROUND_GRACE_MS,
  mirrorBackgroundSettled,
  mirrorPresence,
  retiresMirrorOnAppState,
} from "./mirrorPresence";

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

it("holds an iOS background as an interruption until the posture grace runs out", () => {
  // A fold can hand the scene over and report background for a moment. Inside
  // the grace it is an interruption like `inactive`: no controls, session kept.
  expect(mirrorPresence("background", true, "ios", true)).toEqual({
    interactive: false,
    foreground: true,
  });
  // Once settled it is the real leave.
  expect(mirrorPresence("background", true, "ios", false)).toEqual({
    interactive: false,
    foreground: false,
  });
  // An unfocused pending background still ends the route's foreground.
  expect(mirrorPresence("background", false, "ios", true)).toEqual({
    interactive: false,
    foreground: false,
  });
  // The pending hold only softens a state that would otherwise leave.
  expect(mirrorPresence("active", true, "ios", true)).toEqual({
    interactive: true,
    foreground: true,
  });
  // Only time settles it: a fresh background is not a leave, an old one is.
  expect(mirrorBackgroundSettled(1_000, 1_000 + MIRROR_BACKGROUND_GRACE_MS - 1)).toBe(false);
  expect(mirrorBackgroundSettled(1_000, 1_000 + MIRROR_BACKGROUND_GRACE_MS)).toBe(true);
  // No background, no leave.
  expect(mirrorBackgroundSettled(null, 1_000_000)).toBe(false);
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
