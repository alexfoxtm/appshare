import { expect, test } from "vite-plus/test";

import {
  isMirrorFunctionKeyUsage,
  MIRROR_FUNCTION_KEYS,
  MIRROR_MODIFIER_KEYS,
  MIRROR_MODIFIER_MASK,
  MIRROR_NO_MODIFIERS,
  mirrorCommandKeysState,
  takeMirrorModifiers,
  toggleMirrorModifier,
} from "./mirrorCommandKeys.ts";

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
