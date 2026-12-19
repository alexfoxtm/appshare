import { describe, expect, it } from "vite-plus/test";

import { resolveAndroidControlSizing } from "./androidControlSizing";
import {
  DEFAULT_BASE_FONT_SIZE,
  MAX_BASE_FONT_SIZE,
  MIN_BASE_FONT_SIZE,
} from "./appearancePreferences";

type ControlSizing = ReturnType<typeof resolveAndroidControlSizing>;

const minimumExpected: ControlSizing = {
  scale: 0.6875,
  iconSize: 17,
  smallIconSize: 11,
  mediumIconSize: 12,
  buttonSize: 48,
  fabSize: 48,
  largeFabSize: 66,
  menuWidth: 172,
  menuItemHeight: 48,
  fabClearance: 132,
};

const defaultExpected: ControlSizing = {
  scale: 1,
  iconSize: 24,
  smallIconSize: 16,
  mediumIconSize: 18,
  buttonSize: 48,
  fabSize: 56,
  largeFabSize: 96,
  menuWidth: 250,
  menuItemHeight: 48,
  fabClearance: 148,
};

const maximumExpected: ControlSizing = {
  scale: 1.375,
  iconSize: 33,
  smallIconSize: 22,
  mediumIconSize: 25,
  buttonSize: 66,
  fabSize: 77,
  largeFabSize: 132,
  menuWidth: 344,
  menuItemHeight: 66,
  fabClearance: 190,
};

const table: ReadonlyArray<readonly [number, ControlSizing]> = [
  [MIN_BASE_FONT_SIZE, minimumExpected],
  [DEFAULT_BASE_FONT_SIZE, defaultExpected],
  [MAX_BASE_FONT_SIZE, maximumExpected],
  [MIN_BASE_FONT_SIZE - 5, minimumExpected],
  [Number.NaN, defaultExpected],
];

describe("resolveAndroidControlSizing", () => {
  it.each(table)("resolves base font size %s", (baseFontSize, expected) => {
    expect(resolveAndroidControlSizing(baseFontSize)).toEqual(expected);
  });

  it.each(table)("keeps the 48 dp floor and FAB clearance at %s", (baseFontSize) => {
    const sizing = resolveAndroidControlSizing(baseFontSize);

    expect(sizing.buttonSize).toBeGreaterThanOrEqual(48);
    expect(sizing.fabSize).toBeGreaterThanOrEqual(48);
    expect(sizing.menuItemHeight).toBeGreaterThanOrEqual(48);
    expect(sizing.fabClearance).toBe(sizing.fabSize * 2 + 36);
  });

  it("grows every size from the default to the largest font size", () => {
    const atDefault = resolveAndroidControlSizing(DEFAULT_BASE_FONT_SIZE);
    const atMaximum = resolveAndroidControlSizing(MAX_BASE_FONT_SIZE);
    const scaledKeys = [
      "iconSize",
      "smallIconSize",
      "mediumIconSize",
      "buttonSize",
      "fabSize",
      "largeFabSize",
      "menuWidth",
      "menuItemHeight",
    ] as const;

    for (const key of scaledKeys) {
      expect(atMaximum[key]).toBeGreaterThan(atDefault[key]);
    }
  });

  it("clamps out-of-range and non-finite sizes to the allowed range", () => {
    expect(resolveAndroidControlSizing(MIN_BASE_FONT_SIZE - 5)).toEqual(
      resolveAndroidControlSizing(MIN_BASE_FONT_SIZE),
    );
    expect(resolveAndroidControlSizing(MAX_BASE_FONT_SIZE + 5)).toEqual(
      resolveAndroidControlSizing(MAX_BASE_FONT_SIZE),
    );
    expect(resolveAndroidControlSizing(Number.NaN)).toEqual(
      resolveAndroidControlSizing(DEFAULT_BASE_FONT_SIZE),
    );
    expect(resolveAndroidControlSizing(Number.POSITIVE_INFINITY)).toEqual(
      resolveAndroidControlSizing(DEFAULT_BASE_FONT_SIZE),
    );
  });
});
