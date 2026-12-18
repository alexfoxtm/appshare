/**
 * The separate inset sources stay separate: every edge keeps its own value, the
 * cutout pads only the side it sits on, and the IME only raises the bottom.
 */

import { expect, test } from "vite-plus/test";

import { NO_EDGE_INSETS, resolveMirrorInsets, resolvedKeyboardTop } from "./mirrorInsets.ts";

test("a left cutout pads the left edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: { top: 24, bottom: 16, left: 0, right: 0 },
      displayCutout: { top: 0, bottom: 0, left: 40, right: 0 },
    }),
  ).toEqual({ top: 24, bottom: 16, left: 40, right: 0 });
});

test("a right cutout pads the right edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: { top: 24, bottom: 16, left: 0, right: 0 },
      displayCutout: { top: 0, bottom: 0, left: 0, right: 40 },
    }),
  ).toEqual({ top: 24, bottom: 16, left: 0, right: 40 });
});

test("a top cutout pads the top edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: { top: 0, bottom: 16, left: 8, right: 12 },
      displayCutout: { top: 30, bottom: 0, left: 0, right: 0 },
    }),
  ).toEqual({ top: 30, bottom: 16, left: 8, right: 12 });
});

test("the IME pads the bottom and never the top", () => {
  const resolved = resolveMirrorInsets({
    systemBars: { top: 24, bottom: 16, left: 5, right: 7 },
    ime: { top: 500, bottom: 300, left: 0, right: 0 },
  });
  expect(resolved).toEqual({ top: 24, bottom: 300, left: 5, right: 7 });
});

test("an edge takes the largest source, never their sum", () => {
  expect(
    resolveMirrorInsets({
      systemBars: { top: 24, bottom: 16, left: 40, right: 0 },
      displayCutout: { top: 8, bottom: 0, left: 30, right: 0 },
      ime: { top: 0, bottom: 300, left: 0, right: 0 },
    }),
  ).toEqual({ top: 24, bottom: 300, left: 40, right: 0 });
});

test("the keyboard top is the bottom edge resolved from the bars and the IME", () => {
  const safeArea = { top: 24, bottom: 16, left: 0, right: 0 };
  // No IME: the navigation bar's room.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 0 })).toBe(844 - 16);
  // The IME owns the edge while it is taller than the bar.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 300 })).toBe(844 - 300);
  // A short IME never lifts the band above the navigation bar.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 8 })).toBe(844 - 16);
});

test("the keyboard top ignores the side and top insets", () => {
  expect(
    resolvedKeyboardTop({
      windowHeight: 844,
      safeArea: { top: 60, bottom: 16, left: 40, right: 0 },
      keyboardHeight: 300,
    }),
  ).toBe(844 - 300);
});

test("missing, negative and non-finite values fall back to zero", () => {
  expect(resolveMirrorInsets({})).toEqual(NO_EDGE_INSETS);
  expect(
    resolveMirrorInsets({
      systemBars: { top: Number.NaN, bottom: -20, left: Number.POSITIVE_INFINITY, right: 12 },
      displayCutout: { left: -5 },
      ime: { bottom: Number.NaN },
    }),
  ).toEqual({ top: 0, bottom: 0, left: 0, right: 12 });
});
