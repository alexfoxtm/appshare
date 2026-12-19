/**
 * The separate inset sources stay separate: every edge keeps its own value, the
 * cutout pads only the side it sits on, and the IME only raises the bottom.
 */

import { expect, test } from "vite-plus/test";

import {
  mirrorInsetSources,
  NO_EDGE_INSETS,
  resolveMirrorInsets,
  resolveMirrorInsetPlan,
  resolvedKeyboardTop,
} from "./mirrorInsets.ts";

const edges = (top: number, right: number, bottom: number, left: number) => ({
  top,
  right,
  bottom,
  left,
});

test("a left cutout pads the left edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: edges(24, 0, 16, 0),
      displayCutout: edges(0, 0, 0, 40),
    }),
  ).toEqual({ top: 24, bottom: 16, left: 40, right: 0 });
});

test("a right cutout pads the right edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: edges(24, 0, 16, 0),
      displayCutout: edges(0, 40, 0, 0),
    }),
  ).toEqual({ top: 24, bottom: 16, left: 0, right: 40 });
});

test("a top cutout pads the top edge only", () => {
  expect(
    resolveMirrorInsets({
      systemBars: edges(0, 12, 16, 8),
      displayCutout: edges(30, 0, 0, 0),
    }),
  ).toEqual({ top: 30, bottom: 16, left: 8, right: 12 });
});

test("an edge takes the largest source, never their sum", () => {
  expect(
    resolveMirrorInsets({
      systemBars: edges(24, 0, 16, 40),
      displayCutout: edges(8, 0, 0, 30),
    }),
  ).toEqual({ top: 24, bottom: 16, left: 40, right: 0 });
});

test("the plan keeps the IME out of the safe area and off the top", () => {
  const plan = resolveMirrorInsetPlan({
    windowHeight: 844,
    systemBars: edges(24, 7, 16, 5),
    displayCutout: edges(0, 0, 0, 40),
    ime: edges(500, 0, 300, 0),
  });
  expect(plan.safeArea).toEqual({ top: 24, bottom: 16, left: 40, right: 7 });
  expect(plan.ime).toEqual({ top: 500, bottom: 300, left: 0, right: 0 });
  // Only the bottom edge counts: the IME's reported top is not a top inset.
  expect(plan.keyboardTop).toBe(844 - 300);
});

test("the keyboard top is the bottom edge resolved from the bars and the IME", () => {
  const safeArea = edges(24, 0, 16, 0);
  // No IME: the navigation bar's room.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 0 })).toBe(844 - 16);
  // The IME owns the edge while it is taller than the bar.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 300 })).toBe(844 - 300);
  // A short IME never lifts the band above the navigation bar.
  expect(resolvedKeyboardTop({ windowHeight: 844, safeArea, keyboardHeight: 8 })).toBe(844 - 16);
  // The side and top insets play no part.
  expect(
    resolvedKeyboardTop({
      windowHeight: 844,
      safeArea: edges(60, 30, 16, 40),
      keyboardHeight: 300,
    }),
  ).toBe(844 - 300);
});

test("the stage reads a native report's cutout separately from its bars", () => {
  const sources = mirrorInsetSources({
    native: {
      systemBars: edges(24, 0, 16, 0),
      displayCutout: edges(0, 0, 0, 40),
      ime: edges(0, 0, 300, 0),
      imeVisible: true,
    },
    safeArea: edges(24, 0, 16, 40),
    keyboardHeight: 0,
  });
  // The bars are the native ones, not the merged hook, and the cutout is its own source.
  expect(sources.systemBars).toEqual(edges(24, 0, 16, 0));
  expect(sources.displayCutout).toEqual(edges(0, 0, 0, 40));
  expect(sources.ime).toEqual(edges(0, 0, 300, 0));
  expect(resolveMirrorInsets(sources)).toEqual({ top: 24, bottom: 16, left: 40, right: 0 });
});

test("a right cutout never pads the left, from the stage's sources", () => {
  const sources = mirrorInsetSources({
    native: {
      systemBars: edges(0, 0, 16, 0),
      displayCutout: edges(0, 40, 0, 0),
      ime: edges(0, 0, 0, 0),
      imeVisible: false,
    },
    safeArea: edges(0, 40, 16, 0),
    keyboardHeight: 0,
  });
  expect(resolveMirrorInsets(sources)).toEqual({ top: 0, bottom: 16, left: 0, right: 40 });
});

test("without a native report the merged safe area is the bars", () => {
  const sources = mirrorInsetSources({
    safeArea: edges(24, 0, 16, 40),
    keyboardHeight: 300,
  });
  expect(sources.systemBars).toEqual(edges(24, 0, 16, 40));
  expect(sources.displayCutout).toBeUndefined();
  expect(sources.ime).toEqual(edges(0, 0, 300, 0));
});

test("the IME takes the larger of the native report and the keyboard hook", () => {
  const native = {
    systemBars: edges(0, 0, 16, 0),
    displayCutout: edges(0, 0, 0, 0),
    ime: edges(0, 0, 200, 0),
    imeVisible: true,
  };
  expect(
    mirrorInsetSources({ native, safeArea: edges(0, 0, 16, 0), keyboardHeight: 300 }).ime,
  ).toEqual(edges(0, 0, 300, 0));
  // A hidden native IME contributes nothing; the hook still owns the edge.
  expect(
    mirrorInsetSources({
      native: { ...native, imeVisible: false },
      safeArea: edges(0, 0, 16, 0),
      keyboardHeight: 120,
    }).ime,
  ).toEqual(edges(0, 0, 120, 0));
});

test("missing, negative and non-finite values fall back to zero", () => {
  expect(resolveMirrorInsets({})).toEqual(NO_EDGE_INSETS);
  expect(
    resolveMirrorInsets({
      systemBars: { top: Number.NaN, bottom: -20, left: Number.POSITIVE_INFINITY, right: 12 },
      displayCutout: { left: -5 },
    }),
  ).toEqual({ top: 0, bottom: 0, left: 0, right: 12 });
});

test("a missing edge on one source falls back to zero while the others stay", () => {
  expect(
    resolveMirrorInsets({
      systemBars: { top: 8 },
      displayCutout: { right: 20 },
    }),
  ).toEqual({ top: 8, right: 20, bottom: 0, left: 0 });
  expect(resolveMirrorInsets({ displayCutout: edges(0, 0, 0, 40) })).toEqual({
    top: 0,
    right: 0,
    bottom: 0,
    left: 40,
  });
});

test.each([
  {
    name: "no IME keeps the navigation bar's room",
    input: {
      windowHeight: 844,
      systemBars: edges(24, 0, 16, 0),
    },
    keyboardTop: 844 - 16,
    ime: NO_EDGE_INSETS,
  },
  {
    name: "an IME shorter than the navigation bar never lowers the top",
    input: {
      windowHeight: 844,
      systemBars: edges(24, 0, 16, 0),
      ime: edges(0, 0, 8, 0),
    },
    keyboardTop: 844 - 16,
    ime: edges(0, 0, 8, 0),
  },
  {
    name: "an IME taller than the window clamps the keyboard top to zero",
    input: {
      windowHeight: 200,
      systemBars: edges(0, 0, 16, 0),
      ime: edges(0, 0, 300, 0),
    },
    keyboardTop: 0,
    ime: edges(0, 0, 300, 0),
  },
])("resolveMirrorInsetPlan: $name", ({ input, keyboardTop, ime }) => {
  const plan = resolveMirrorInsetPlan(input);
  expect(plan.keyboardTop).toBe(keyboardTop);
  expect(plan.ime).toEqual(ime);
});

test.each([
  {
    name: "a keyboard taller than the window clamps to zero",
    input: { windowHeight: 844, safeArea: edges(24, 0, 16, 0), keyboardHeight: 900 },
    expected: 0,
  },
  {
    name: "a safe bottom taller than the window clamps to zero",
    input: { windowHeight: 300, safeArea: edges(0, 0, 500, 0), keyboardHeight: 0 },
    expected: 0,
  },
  {
    name: "a negative keyboard height falls back to the bars",
    input: { windowHeight: 844, safeArea: edges(0, 0, 16, 0), keyboardHeight: -50 },
    expected: 828,
  },
  {
    name: "a non-finite keyboard height falls back to the bars",
    input: {
      windowHeight: 844,
      safeArea: edges(0, 0, 16, 0),
      keyboardHeight: Number.POSITIVE_INFINITY,
    },
    expected: 828,
  },
])("resolvedKeyboardTop clamps and ignores: $name", ({ input, expected }) => {
  expect(resolvedKeyboardTop(input)).toBe(expected);
});

test("an explicit null native report falls back like no report", () => {
  const sources = mirrorInsetSources({
    native: null,
    safeArea: edges(24, 0, 16, 40),
    keyboardHeight: 120,
  });
  expect(sources).toEqual({
    systemBars: edges(24, 0, 16, 40),
    ime: edges(0, 0, 120, 0),
  });
});

test("a hidden native IME with no hook height reports all zeros", () => {
  const sources = mirrorInsetSources({
    native: {
      systemBars: edges(24, 0, 16, 0),
      displayCutout: edges(0, 0, 0, 0),
      ime: edges(30, 11, 300, 7),
      imeVisible: false,
    },
    safeArea: edges(24, 0, 16, 40),
    keyboardHeight: 0,
  });
  expect(sources.ime).toEqual(NO_EDGE_INSETS);
});

test("the native IME keeps its own edges and never pads the safe area", () => {
  const sources = mirrorInsetSources({
    native: {
      systemBars: edges(24, 0, 16, 0),
      displayCutout: edges(0, 0, 0, 40),
      ime: edges(30, 11, 300, 7),
      imeVisible: true,
    },
    safeArea: edges(24, 0, 16, 40),
    keyboardHeight: 0,
  });
  expect(sources.ime).toEqual(edges(30, 11, 300, 7));
  const plan = resolveMirrorInsetPlan({ windowHeight: 844, ...sources });
  expect(plan.safeArea).toEqual({ top: 24, right: 0, bottom: 16, left: 40 });
  expect(plan.keyboardTop).toBe(844 - 300);
  expect(plan.ime).toEqual({ top: 30, right: 11, bottom: 300, left: 7 });
});
