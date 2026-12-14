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
  return { zoom: 1, coverZoom: 2, isFit: true, isCover: false, gesture: "idle", ...over };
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
  const filled = chooseZoomSwitchMode("fill");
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
    chooseZoomSwitchMode("fill"),
  );
  expect(fromFill.mode).toBe("fill");
});

test("choosing a mode on the switch replaces the held one", () => {
  const pinched = run([
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 2.6, isFit: false, gesture: "pinching" }),
  ]);
  expect(pinched.mode).toBe("fit");
  expect(
    run([reading({ zoom: 2, isFit: false, isCover: true })], chooseZoomSwitchMode("fill")).mode,
  ).toBe("fill");
  expect(run([reading({ zoom: 1, isFit: true })], chooseZoomSwitchMode("fit")).mode).toBe("fit");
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
