import { expect, test } from "vite-plus/test";

import {
  chooseZoomSwitchMode,
  initialZoomSwitchState,
  readZoomSwitch,
  type ZoomSwitchReading,
  type ZoomSwitchState,
} from "./mirrorZoomMode.ts";

/** One viewport of a sequence; zoom and cover move, the base reading does not. */
function reading(over: Partial<ZoomSwitchReading> = {}): ZoomSwitchReading {
  return {
    zoom: 1,
    coverZoom: 2,
    isFit: true,
    isCover: false,
    gesture: "idle",
    picture: { width: 900, height: 600 },
    ...over,
  };
}

function run(
  readings: readonly ZoomSwitchReading[],
  from: ZoomSwitchState = initialZoomSwitchState,
) {
  return readings.reduce(readZoomSwitch, from);
}

test("a pinch from Fit never flips the switch, even past the cover", () => {
  const pinch = [
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 1.3, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.4, isFit: false, gesture: "pinching" }),
    // The old native reports the cover equality; the base must not follow it.
    reading({ zoom: 2, isFit: false, isCover: true }),
  ];
  for (const [index, step] of pinch.entries()) {
    expect(run(pinch.slice(0, index + 1)).mode, `step ${index}`).toBe("fit");
  }
});

test("a pinch from Fill stays Fill", () => {
  const filled = chooseZoomSwitchMode(initialZoomSwitchState, "fill");
  const pinch = [
    reading({ zoom: 2, isFit: false, isCover: true }),
    reading({ zoom: 3, isFit: false, isCover: true, gesture: "pinching" }),
    // Inward, the momentary zoom can leave the cover; the base does not.
    reading({ zoom: 1.4, isFit: false, isCover: false, gesture: "pinching" }),
    reading({ zoom: 2, isFit: false, isCover: true }),
  ];
  for (const [index, step] of pinch.entries()) {
    expect(run(pinch.slice(0, index + 1), filled).mode, `step ${index}`).toBe("fill");
  }
});

test("a gesture never decides the base, whichever way it moves", () => {
  const fromFit = run([
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 2.6, isFit: false, isCover: false, gesture: "pinching" }),
    reading({ zoom: 2.6, isFit: false, isCover: false }),
  ]);
  expect(fromFit.mode).toBe("fit");
  const fromFill = run(
    [
      reading({ zoom: 2, isFit: false, isCover: true }),
      reading({ zoom: 1.2, isFit: false, isCover: false, gesture: "pinching" }),
      reading({ zoom: 1.2, isFit: false, isCover: false }),
    ],
    chooseZoomSwitchMode(initialZoomSwitchState, "fill"),
  );
  expect(fromFill.mode).toBe("fill");
});

test("a mid-pinch cover reading does not select Fill", () => {
  const state = run([reading({ zoom: 2.4, isFit: false, isCover: true, gesture: "pinching" })]);
  expect(state.mode).toBe("fit");
  expect(state.held).toBe(true);
});

test("choosing a mode replaces a held one", () => {
  const held = run([
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 2.6, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.6, isFit: false }),
  ]);
  expect(held).toMatchObject({ mode: "fit", held: true });
  // A broken choose that only returned Fit would pass a mode-only check.
  expect(chooseZoomSwitchMode(held, "fit")).toMatchObject({ mode: "fit", held: false });
  expect(chooseZoomSwitchMode(held, "fill")).toMatchObject({ mode: "fill", held: false });
});

test("a new share drops the hold and reads its own base", () => {
  const held = run([
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 2.6, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.6, isFit: false }),
  ]);
  expect(held.held).toBe(true);
  // The share ends: the viewport goes empty.
  const empty = run(
    [reading({ picture: { width: 0, height: 0 }, zoom: 1, isFit: false, isCover: false })],
    held,
  );
  expect(empty.held).toBe(false);
  // A new screen share starts at the cover: the switch follows it.
  const cover = run([reading({ zoom: 2, isFit: false, isCover: true })], empty);
  expect(cover.mode).toBe("fill");
  // A new picture without an empty reading in between also drops the hold.
  const next = run(
    [reading({ picture: { width: 1440, height: 900 }, isFit: false, isCover: false })],
    held,
  );
  expect(next.held).toBe(false);
  expect(next.mode).toBe("fit");
});

test("between gestures the native base reading decides", () => {
  expect(run([reading({ zoom: 2, isFit: false, isCover: true })]).mode).toBe("fill");
  expect(run([reading({ zoom: 1, isFit: true, isCover: false })]).mode).toBe("fit");
  // A same-shape picture: cover and fit are the same state, Fit wins the tie.
  expect(run([reading({ zoom: 1, coverZoom: 1, isFit: true, isCover: true })]).mode).toBe("fit");
});

test("an unchanged viewport returns the same state", () => {
  const state = run([reading({ zoom: 2, isFit: false, isCover: true })]);
  expect(readZoomSwitch(state, reading({ zoom: 2, isFit: false, isCover: true }))).toBe(state);
});
