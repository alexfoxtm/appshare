import { expect, it, vi } from "vite-plus/test";

vi.mock("expo", () => ({
  requireNativeView: () => () => null,
}));

import { hingeFromNativeEvent } from "./AndroidHingeObserver.android";

it("maps both window axes for a horizontal crease at a nonzero origin", () => {
  // The Kotlin map for origin (40, 100) px, density 2, bounds (0, 1200, 1080, 1240) px.
  const { hinge, windowHinge } = hingeFromNativeEvent({
    orientation: "horizontal",
    x: -20,
    y: 550,
    windowX: 0,
    windowY: 600,
    width: 540,
    height: 20,
  });
  expect(hinge).toEqual({ orientation: "horizontal", x: -20, y: 550, width: 540, height: 20 });
  expect(windowHinge).toEqual({
    orientation: "horizontal",
    x: 0,
    y: 600,
    width: 540,
    height: 20,
  });
});

it("clears both hinges on an empty event", () => {
  expect(hingeFromNativeEvent({})).toEqual({ hinge: null, windowHinge: null });
});
