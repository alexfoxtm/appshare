/**
 * Issue 459: the window chooser's pure model beyond the rows. The app chips
 * count each app once in the Mac's own order, the column plan widens with the
 * list but never past three and narrows as text grows, and the count line says
 * what was narrowed before it admits the silent cap.
 */

import { describe, expect, test } from "vite-plus/test";

import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";
import {
  WINDOW_LIST_CAP,
  windowAppFilters,
  windowChooserColumns,
  windowCountLine,
} from "./mirrorWindowFilter.ts";

function win(app: string, title = "Window"): WindowChoice {
  return { id: `${app}:${title}`, app, title, kind: "window" };
}

function columns(width: number, fontScale = 1): number {
  return windowChooserColumns({ width, fontScale });
}

describe("windowAppFilters", () => {
  test("counts each app, keeping first-appearance order", () => {
    expect(
      windowAppFilters([
        win("Xcode"),
        win("Safari"),
        win("Xcode"),
        win("Terminal"),
        win("Safari"),
        win("Xcode"),
      ]),
    ).toEqual([
      { app: "Xcode", count: 3 },
      { app: "Safari", count: 2 },
      { app: "Terminal", count: 1 },
    ]);
  });

  test("trims an app name before counting it", () => {
    expect(windowAppFilters([win("Safari"), win(" Safari ")])).toEqual([
      { app: "Safari", count: 2 },
    ]);
  });

  test("skips a blank or whitespace-only app", () => {
    expect(windowAppFilters([win(""), win("   "), win("Xcode")])).toEqual([
      { app: "Xcode", count: 1 },
    ]);
  });
});

describe("windowChooserColumns", () => {
  test("never draws fewer than one column", () => {
    expect(columns(0)).toBe(1);
    expect(columns(-320)).toBe(1);
    expect(columns(Number.NaN)).toBe(1);
    expect(columns(100)).toBe(1);
  });

  test("adds a column per 332 pt plus the gap, capped at three", () => {
    expect(columns(332)).toBe(1);
    expect(columns(676)).toBe(2);
    expect(columns(1020)).toBe(3);
    expect(columns(2000)).toBe(3);
  });

  test("raises the minimum column with the text size, clamped at 1.5", () => {
    expect(columns(676, 1.5)).toBe(1);
    expect(columns(1020, 1.5)).toBe(2);
    expect(columns(676, 2)).toBe(1);
  });
});

describe("windowCountLine", () => {
  test("reports the plain total under the cap", () => {
    expect(windowCountLine({ total: 3, shown: 3 })).toEqual({ kind: "total", count: 3 });
    expect(windowCountLine({ total: WINDOW_LIST_CAP - 1, shown: WINDOW_LIST_CAP - 1 })).toEqual({
      kind: "total",
      count: WINDOW_LIST_CAP - 1,
    });
  });

  test("admits the cap from the last window the Mac publishes", () => {
    expect(windowCountLine({ total: WINDOW_LIST_CAP, shown: WINDOW_LIST_CAP })).toEqual({
      kind: "capped",
      count: WINDOW_LIST_CAP,
    });
  });

  test("names what a filter or search narrowed before the cap", () => {
    expect(windowCountLine({ total: 10, shown: 4 })).toEqual({
      kind: "narrowed",
      shown: 4,
      total: 10,
    });
    expect(windowCountLine({ total: WINDOW_LIST_CAP, shown: 2 })).toEqual({
      kind: "narrowed",
      shown: 2,
      total: WINDOW_LIST_CAP,
    });
  });
});
