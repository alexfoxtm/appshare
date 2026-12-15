import { expect, test } from "vite-plus/test";

import {
  admitsMirrorCommandKey,
  admitsMirrorModifiers,
  isMirrorCommandUsage,
  isMirrorFunctionKeyUsage,
  isMirrorShortcutUsage,
  MIRROR_FUNCTION_KEYS,
  MIRROR_MODIFIER_KEYS,
  MIRROR_MODIFIER_MASK,
  MIRROR_NO_MODIFIERS,
  MIRROR_SHORTCUT_KEYS,
  mirrorCommandKeysState,
  takeMirrorModifiers,
  toggleMirrorModifier,
} from "./mirrorCommandKeys.ts";
import { MIRROR_KEY_ROW } from "./mirrorKeys.ts";

test("modifier usages and bits match the native key event schema", () => {
  // MirrorHID (iOS) and MirrorHid (Android): the left-hand HID usages and the
  // UIKeyModifierFlags/NSEvent bits the key event already carries.
  expect(MIRROR_MODIFIER_KEYS.map((entry) => [entry.name, entry.usage, entry.bit])).toEqual([
    ["command", 227, 1 << 20],
    ["option", 226, 1 << 19],
    ["shift", 225, 1 << 17],
    ["control", 224, 1 << 18],
  ]);
  expect(MIRROR_MODIFIER_MASK).toBe(0x1e0000);
});

test("a modifier latches, combines and releases", () => {
  let latched: number = MIRROR_NO_MODIFIERS;
  latched = toggleMirrorModifier(latched, "command");
  expect(latched).toBe(1 << 20);
  latched = toggleMirrorModifier(latched, "shift");
  expect(latched).toBe((1 << 20) | (1 << 17));
  // A second press of the same toggle releases it; the other stays armed.
  latched = toggleMirrorModifier(latched, "command");
  expect(latched).toBe(1 << 17);
});

test("the latch rides the next key once and then clears", () => {
  const first = takeMirrorModifiers((1 << 20) | (1 << 17));
  expect(first).toEqual({ modifiers: (1 << 20) | (1 << 17), latched: MIRROR_NO_MODIFIERS });
  expect(takeMirrorModifiers(first.latched)).toEqual({ modifiers: 0, latched: 0 });
  // Bits outside the schema never ride a send.
  expect(takeMirrorModifiers((1 << 20) | 1).modifiers).toBe(1 << 20);
});

test("the function row carries the exact HID usages F1 through F12", () => {
  expect(MIRROR_FUNCTION_KEYS.map((entry) => [entry.name, entry.usage])).toEqual([
    ["f1", 58],
    ["f2", 59],
    ["f3", 60],
    ["f4", 61],
    ["f5", 62],
    ["f6", 63],
    ["f7", 64],
    ["f8", 65],
    ["f9", 66],
    ["f10", 67],
    ["f11", 68],
    ["f12", 69],
  ]);
  expect(new Set(MIRROR_FUNCTION_KEYS.map((entry) => entry.usage)).size).toBe(
    MIRROR_FUNCTION_KEYS.length,
  );
  for (const entry of MIRROR_FUNCTION_KEYS)
    expect(isMirrorFunctionKeyUsage(entry.usage)).toBe(true);
  // Outside the fixed set: no arbitrary HID usage can ride the function row.
  for (const usage of [0, 40, 41, 43, 57, 70, 79, 255, 1.5, Number.NaN]) {
    expect(isMirrorFunctionKeyUsage(usage)).toBe(false);
  }
});

test("the shortcut row carries the exact HID usages of its letters and space", () => {
  expect(MIRROR_SHORTCUT_KEYS.map((entry) => [entry.name, entry.usage])).toEqual([
    ["c", 6],
    ["v", 25],
    ["x", 27],
    ["z", 29],
    ["a", 4],
    ["s", 22],
    ["f", 9],
    ["t", 23],
    ["w", 26],
    ["q", 20],
    ["n", 17],
    ["space", 44],
  ]);
  // HID letters run a=4 through z=29 in alphabet order.
  for (const entry of MIRROR_SHORTCUT_KEYS) {
    if (entry.name === "space") continue;
    expect(entry.usage).toBe(4 + entry.name.charCodeAt(0) - "a".charCodeAt(0));
  }
  for (const usage of [5, 7, 8, 10, 21, 28, 30, 45])
    expect(isMirrorShortcutUsage(usage)).toBe(false);
});

test("the command path admits the row, the function keys and the shortcuts, never an arbitrary usage", () => {
  for (const entry of MIRROR_KEY_ROW) expect(isMirrorCommandUsage(entry.usage)).toBe(true);
  for (const entry of MIRROR_FUNCTION_KEYS) expect(isMirrorCommandUsage(entry.usage)).toBe(true);
  for (const entry of MIRROR_SHORTCUT_KEYS) expect(isMirrorCommandUsage(entry.usage)).toBe(true);
  // Modifier usages never ride the path: a modifier is a field on the event.
  for (const usage of [0, 5, 42, 45, 76, 78, 83, 224, 225, 226, 227, 255, 1.5, Number.NaN]) {
    expect(isMirrorCommandUsage(usage)).toBe(false);
  }
});

test("a shortcut key needs a modifier; the row and function keys do not", () => {
  const command = 1 << 20;
  expect(admitsMirrorCommandKey(6, command)).toBe(true);
  expect(admitsMirrorCommandKey(44, command | (1 << 17))).toBe(true);
  // A bare letter or space is typing, which the keyboard owns.
  expect(admitsMirrorCommandKey(6, MIRROR_NO_MODIFIERS)).toBe(false);
  expect(admitsMirrorCommandKey(44, MIRROR_NO_MODIFIERS)).toBe(false);
  expect(admitsMirrorCommandKey(43, MIRROR_NO_MODIFIERS)).toBe(true);
  expect(admitsMirrorCommandKey(58, MIRROR_NO_MODIFIERS)).toBe(true);
  // The mask and the usage set still hold.
  expect(admitsMirrorCommandKey(6, 2 ** 32)).toBe(false);
  expect(admitsMirrorCommandKey(6, -1)).toBe(false);
  expect(admitsMirrorCommandKey(6, command | 1)).toBe(false);
  expect(admitsMirrorCommandKey(5, command)).toBe(false);
});

test("only whole modifier bits inside the schema's mask are admitted", () => {
  const command = 1 << 20;
  const shift = 1 << 17;
  expect(admitsMirrorModifiers(MIRROR_NO_MODIFIERS)).toBe(true);
  expect(admitsMirrorModifiers(command | shift)).toBe(true);
  expect(admitsMirrorModifiers(MIRROR_MODIFIER_MASK)).toBe(true);
  expect(admitsMirrorModifiers(1)).toBe(false);
  // Past 32-bit coercion `&` reads 2 ** 32 as 0: the explicit bound refuses it.
  expect(admitsMirrorModifiers(2 ** 32)).toBe(false);
  expect(admitsMirrorModifiers(-1)).toBe(false);
  expect(admitsMirrorModifiers(-command)).toBe(false);
  expect(admitsMirrorModifiers(command + 0.5)).toBe(false);
  expect(admitsMirrorModifiers(Number.NaN)).toBe(false);
});

test("the command strip exists only on a live grant and gates paste by its sender", () => {
  const base = {
    screenShare: true,
    nativePath: true,
    acting: false,
    disconnecting: false,
    controlStopping: false,
    textPath: true,
  };
  expect(mirrorCommandKeysState({ ...base, consent: undefined })).toBeNull();
  expect(mirrorCommandKeysState({ ...base, consent: "available" })).toBeNull();
  expect(mirrorCommandKeysState({ ...base, consent: "pending" })).toBeNull();
  expect(mirrorCommandKeysState({ ...base, consent: "active" })).toEqual({
    disabled: false,
    paste: true,
  });
  // No text path: the strip stays, paste is gated off.
  expect(mirrorCommandKeysState({ ...base, consent: "active", textPath: false })).toEqual({
    disabled: false,
    paste: false,
  });
  // In-flight work disables the strip and with it paste.
  expect(mirrorCommandKeysState({ ...base, consent: "active", acting: true })).toEqual({
    disabled: true,
    paste: false,
  });
  // No native HID tap path or a window share: the strip is absent, not dead.
  expect(mirrorCommandKeysState({ ...base, consent: "active", nativePath: false })).toBeNull();
  expect(mirrorCommandKeysState({ ...base, consent: "active", screenShare: false })).toBeNull();
});
