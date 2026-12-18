import { expect, test } from "vite-plus/test";

import {
  isMirrorKeyUsage,
  MIRROR_KEY_ROW,
  mirrorKeyRowState,
  mirrorKeysShown,
} from "./mirrorKeys.ts";

test("the row carries the exact HID usages the native key path sends", () => {
  // MirrorHID (iOS) and MirrorHid (Android): Esc 41, Tab 43, ← 80, ↓ 81,
  // ↑ 82, → 79, Return 40, forward Delete 76, Home 74, End 77, Page Up 75,
  // Page Down 78. The Mac translates the usage; order is reading order.
  expect(MIRROR_KEY_ROW.map((entry) => [entry.name, entry.usage])).toEqual([
    ["escape", 41],
    ["tab", 43],
    ["left", 80],
    ["down", 81],
    ["up", 82],
    ["right", 79],
    ["return", 40],
    ["forwardDelete", 76],
    ["home", 74],
    ["end", 77],
    ["pageUp", 75],
    ["pageDown", 78],
  ]);
  expect(new Set(MIRROR_KEY_ROW.map((entry) => entry.usage)).size).toBe(MIRROR_KEY_ROW.length);
  for (const entry of MIRROR_KEY_ROW) expect(isMirrorKeyUsage(entry.usage)).toBe(true);
  // Outside the fixed set: no arbitrary HID usage can ride the row.
  for (const usage of [0, 4, 42, 44, 45, 73, 83, 255, 1.5, Number.NaN]) {
    expect(isMirrorKeyUsage(usage)).toBe(false);
  }
});

test("the row exists only on an active whole-display grant with the native path", () => {
  const base = {
    screenShare: true,
    nativePath: true,
    acting: false,
    disconnecting: false,
    controlStopping: false,
  };
  expect(mirrorKeyRowState({ ...base, consent: undefined })).toBeNull();
  expect(mirrorKeyRowState({ ...base, consent: "available" })).toBeNull();
  expect(mirrorKeyRowState({ ...base, consent: "pending" })).toBeNull();
  expect(mirrorKeyRowState({ ...base, consent: "active" })).toEqual({ disabled: false });
  // No native implementation: the row is absent, never a dead button.
  expect(mirrorKeyRowState({ ...base, consent: "active", nativePath: false })).toBeNull();
  // A window share is single-window: an armed lease does not admit the row.
  expect(mirrorKeyRowState({ ...base, consent: "active", screenShare: false })).toBeNull();
});

test("in-flight work disables the row instead of removing it", () => {
  const active = {
    consent: "active" as const,
    screenShare: true,
    nativePath: true,
    acting: false,
    disconnecting: false,
    controlStopping: false,
  };
  expect(mirrorKeyRowState({ ...active, acting: true })).toEqual({ disabled: true });
  expect(mirrorKeyRowState({ ...active, disconnecting: true })).toEqual({ disabled: true });
  expect(mirrorKeyRowState({ ...active, controlStopping: true })).toEqual({ disabled: true });
});

test("one drawn state for the menu row, the bar toggle and the strip", () => {
  // The menu's own toggle draws the row.
  expect(mirrorKeysShown({ keysOpen: true, keyboardReservedHeight: 0 })).toBe(true);
  // The IME's band draws it too, through its reserved height - the value the
  // strip lays out from, kept through the hide animation while the height
  // itself already reads zero. The menu may not say Off over a drawn row.
  expect(mirrorKeysShown({ keysOpen: false, keyboardReservedHeight: 336 })).toBe(true);
  // Nothing drawn: no row, no band.
  expect(mirrorKeysShown({ keysOpen: false, keyboardReservedHeight: 0 })).toBe(false);
});
