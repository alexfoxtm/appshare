import { expect, it } from "vite-plus/test";

import {
  ANDROID_WINDOW_HEIGHT_BREAKPOINTS,
  ANDROID_WINDOW_WIDTH_BREAKPOINTS,
  deriveWindowSizeClass,
  heightSizeClass,
  widthSizeClass,
} from "./window-size-class";

it("classifies width at the Android breakpoints", () => {
  expect(widthSizeClass(0)).toBe("compact");
  expect(widthSizeClass(360)).toBe("compact");
  expect(widthSizeClass(ANDROID_WINDOW_WIDTH_BREAKPOINTS.medium - 1)).toBe("compact");
  expect(widthSizeClass(ANDROID_WINDOW_WIDTH_BREAKPOINTS.medium)).toBe("medium");
  expect(widthSizeClass(712)).toBe("medium");
  expect(widthSizeClass(ANDROID_WINDOW_WIDTH_BREAKPOINTS.expanded - 1)).toBe("medium");
  expect(widthSizeClass(ANDROID_WINDOW_WIDTH_BREAKPOINTS.expanded)).toBe("expanded");
  expect(widthSizeClass(1600)).toBe("expanded");
});

it("classifies height at the Android breakpoints", () => {
  expect(heightSizeClass(0)).toBe("compact");
  expect(heightSizeClass(360)).toBe("compact");
  expect(heightSizeClass(ANDROID_WINDOW_HEIGHT_BREAKPOINTS.medium - 1)).toBe("compact");
  expect(heightSizeClass(ANDROID_WINDOW_HEIGHT_BREAKPOINTS.medium)).toBe("medium");
  expect(heightSizeClass(844)).toBe("medium");
  expect(heightSizeClass(ANDROID_WINDOW_HEIGHT_BREAKPOINTS.expanded - 1)).toBe("medium");
  expect(heightSizeClass(ANDROID_WINDOW_HEIGHT_BREAKPOINTS.expanded)).toBe("expanded");
});

it("treats a missing or nonsense measurement as compact", () => {
  expect(widthSizeClass(Number.NaN)).toBe("compact");
  expect(widthSizeClass(Number.POSITIVE_INFINITY)).toBe("compact");
  expect(heightSizeClass(-1)).toBe("compact");
});

it("follows the window: fold, split screen and rotation change the class", () => {
  // Folded cover, then unfolded, then rotated, then a split-screen half.
  expect(deriveWindowSizeClass({ width: 360, height: 840 })).toEqual({
    width: "compact",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 712, height: 844 })).toEqual({
    width: "medium",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 844, height: 712 })).toEqual({
    width: "expanded",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 500, height: 400 })).toEqual({
    width: "compact",
    height: "compact",
  });
});

it("classifies the Galaxy reference windows", () => {
  // Cover screen, split-screen half, tablet landscape, Fold inner 4:3 and 1:1.
  expect(deriveWindowSizeClass({ width: 360, height: 800 })).toEqual({
    width: "compact",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 600, height: 800 })).toEqual({
    width: "medium",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 840, height: 700 })).toEqual({
    width: "expanded",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 1024, height: 768 })).toEqual({
    width: "expanded",
    height: "medium",
  });
  expect(deriveWindowSizeClass({ width: 802, height: 802 })).toEqual({
    width: "medium",
    height: "medium",
  });
});
