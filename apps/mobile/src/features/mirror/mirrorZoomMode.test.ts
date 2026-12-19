import { expect, test } from "vite-plus/test";

import {
  autoStartMode,
  chooseZoomSwitchMode,
  initialZoomSwitchState,
  readZoomSwitch,
  rememberedZoomCommand,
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
    pictureReady: true,
    ...over,
  };
}

function run(
  readings: readonly ZoomSwitchReading[],
  from: ZoomSwitchState = initialZoomSwitchState,
) {
  return readings.reduce(readZoomSwitch, from);
}

/** A pinch from Fit: the switch is left held on Fit. */
function heldFromFit(): ZoomSwitchState {
  return run([
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 1.3, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.4, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.4, isFit: false }),
  ]);
}

test("a pinch from Fit never flips the switch, even past the cover", () => {
  const pinch = [
    reading({ zoom: 1, isFit: true }),
    reading({ zoom: 1.3, isFit: false, gesture: "pinching" }),
    reading({ zoom: 2.4, isFit: false, gesture: "pinching" }),
    // The old native reports the cover equality; the base must not follow it.
    reading({ zoom: 2, isFit: false, isCover: true }),
  ];
  for (const [index] of pinch.entries()) {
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
  for (const [index] of pinch.entries()) {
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

test("a same-share cover reading keeps the held mode", () => {
  // A resize can move the momentary zoom onto the cover; nobody chose Fill.
  const held = heldFromFit();
  expect(held.held).toBe(true);
  expect(run([reading({ zoom: 2.1, isFit: false, isCover: true })], held).mode).toBe("fit");
});

test("choosing a mode replaces a held one", () => {
  const held = heldFromFit();
  expect(held).toMatchObject({ mode: "fit", held: true });
  // A broken choose that only returned Fit would pass a mode-only check.
  expect(chooseZoomSwitchMode(held, "fit")).toMatchObject({ mode: "fit", held: false });
  expect(chooseZoomSwitchMode(held, "fill")).toMatchObject({ mode: "fill", held: false });
});

test("the hold ends with its share and a new cover share reads Fill", () => {
  const held = heldFromFit();
  // The picture goes away between shares.
  const empty = run([reading({ pictureReady: false, isFit: false, isCover: false })], held);
  expect(empty.held).toBe(false);
  expect(run([reading({ zoom: 2, isFit: false, isCover: true })], empty).mode).toBe("fill");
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

test("a remembered mode commands only the base it is not in", () => {
  // Nothing remembered: the native start stands.
  expect(rememberedZoomCommand(undefined, reading(), false)).toBeNull();
  // A remembered Fill is the live cover, even from a pinch's 1.4x reading.
  expect(rememberedZoomCommand("fill", reading({ zoom: 1.4 }), false)).toBe("fill");
  expect(rememberedZoomCommand("fill", reading({ isFit: false, isCover: true }), false)).toBeNull();
  // A remembered Fit returns from an auto-started cover.
  expect(rememberedZoomCommand("fit", reading({ isFit: false, isCover: true }), false)).toBe("fit");
  expect(rememberedZoomCommand("fit", reading(), false)).toBeNull();
  // A window share always fits: a remembered Fill never crops one.
  expect(rememberedZoomCommand("fill", reading({ isFit: false, isCover: false }), true)).toBe(
    "fit",
  );
  expect(rememberedZoomCommand("fill", reading(), true)).toBeNull();
});

test("a large cover crop starts at Fit, a sliver at Fill", () => {
  // The 1.5× cover in the Duo hunt hides the Mac's sidebar and menu bar.
  expect(autoStartMode({ coverZoom: 1.5 }, false)).toBe("fit");
  // The iOS first-frame threshold: at or under 1.12 is a sliver.
  expect(autoStartMode({ coverZoom: 1.12 }, false)).toBe("fill");
  expect(autoStartMode({ coverZoom: 1.13 }, false)).toBe("fit");
  // A shared window always fits, whatever its shape.
  expect(autoStartMode({ coverZoom: 1.01 }, true)).toBe("fit");
});

test("the Galaxy fills its near-square inner screen past the sliver", () => {
  // 752×800 pane, 1440×900 Mac picture: cover 1.70, a side-only crop. The
  // Android view starts filled, so its re-choice must agree.
  const inner = {
    coverZoom: 1.7021,
    pane: { width: 752, height: 800 },
    picture: { width: 1440, height: 900 },
  };
  expect(autoStartMode(inner, false, true)).toBe("fill");
  // iOS keeps its own sliver rule: no galaxy, no fill.
  expect(autoStartMode(inner, false)).toBe("fit");
  // The cover display would lose most of the Mac's width: it fits.
  const cover = {
    coverZoom: 2.8889,
    pane: { width: 360, height: 650 },
    picture: { width: 1440, height: 900 },
  };
  expect(autoStartMode(cover, false, true)).toBe("fit");
  // A pane wider than the picture crops the menu bar and Dock: the
  // conservative limit still holds.
  const wide = {
    coverZoom: 1.25,
    pane: { width: 1600, height: 800 },
    picture: { width: 1440, height: 900 },
  };
  expect(autoStartMode(wide, false, true)).toBe("fit");
});
