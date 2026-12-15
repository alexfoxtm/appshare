import { expect, test } from "vite-plus/test";

import {
  isMirrorKeyStroke,
  isMirrorKeyUsage,
  MIRROR_KEY_ROW,
  MIRROR_MODIFIER_MASK,
  MIRROR_MODIFIERS,
  MIRROR_SHORTCUT_KEYS,
  mirrorKeyRowState,
  mirrorModifierMask,
} from "./mirrorKeys.ts";

test("modifiers use the wire's UIKeyModifierFlags bits in the Mac's order", () => {
  expect(MIRROR_MODIFIERS.map((entry) => [entry.name, entry.flag])).toEqual([
    ["control", 1 << 18],
    ["option", 1 << 19],
    ["shift", 1 << 17],
    ["command", 1 << 20],
  ]);
  expect(MIRROR_MODIFIERS.reduce((mask, entry) => mask | entry.flag, 0)).toBe(MIRROR_MODIFIER_MASK);
  expect(mirrorModifierMask(new Set())).toBe(0);
  expect(mirrorModifierMask(new Set(["command", "shift"]))).toBe((1 << 20) | (1 << 17));
});

test("shortcut keys are HID letters and the space bar, and need a modifier", () => {
  const byLabel = Object.fromEntries(
    MIRROR_SHORTCUT_KEYS.map((entry) => [entry.label, entry.usage]),
  );
  // USB HID: a = 4 ... z = 29, space = 44.
  expect(byLabel).toMatchObject({ A: 4, C: 6, V: 25, X: 27, Z: 29, Space: 44 });
  const command = 1 << 20;
  for (const entry of MIRROR_SHORTCUT_KEYS) {
    expect(isMirrorKeyStroke(entry.usage, command)).toBe(true);
    expect(isMirrorKeyStroke(entry.usage, 0)).toBe(false);
  }
  for (const entry of MIRROR_KEY_ROW) {
    expect(isMirrorKeyStroke(entry.usage, 0)).toBe(true);
    expect(isMirrorKeyStroke(entry.usage, MIRROR_MODIFIER_MASK)).toBe(true);
  }
  // Digits, Backspace and bits outside 17..20 stay out.
  expect(isMirrorKeyStroke(30, command)).toBe(false);
  expect(isMirrorKeyStroke(42, command)).toBe(false);
  expect(isMirrorKeyStroke(43, 1)).toBe(false);
  expect(isMirrorKeyStroke(43, 1 << 21)).toBe(false);
  expect(isMirrorKeyStroke(43, -1)).toBe(false);
  expect(isMirrorKeyStroke(6.5, command)).toBe(false);
});

test("the row carries the exact HID usages the native key path sends", () => {
  // MirrorHID (iOS) and MirrorHid (Android): Esc 41, Tab 43, ← 80, ↓ 81,
  // ↑ 82, → 79, Return 40. The Mac translates the usage; order is reading order.
  expect(MIRROR_KEY_ROW.map((entry) => [entry.name, entry.usage])).toEqual([
    ["escape", 41],
    ["tab", 43],
    ["left", 80],
    ["down", 81],
    ["up", 82],
    ["right", 79],
    ["return", 40],
  ]);
  expect(new Set(MIRROR_KEY_ROW.map((entry) => entry.usage)).size).toBe(MIRROR_KEY_ROW.length);
  for (const entry of MIRROR_KEY_ROW) expect(isMirrorKeyUsage(entry.usage)).toBe(true);
  // Outside the fixed set: no arbitrary HID usage can ride the row.
  for (const usage of [0, 4, 42, 44, 76, 78, 83, 255, 1.5, Number.NaN]) {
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
