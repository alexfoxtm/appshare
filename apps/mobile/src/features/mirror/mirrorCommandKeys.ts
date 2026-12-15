/**
 * The command strip's fixed keys - sticky modifiers, the function row and the
 * shortcut letters -
 * their USB HID usages and modifier bits, and the pure latch the next key
 * event carries. Usages and bits match MirrorHID (iOS) and MirrorHid
 * (Android) exactly: a modifier is a field, never a key code of its own.
 */

import { isMirrorKeyUsage, mirrorKeyRowState } from "./mirrorKeys.ts";

export type MirrorModifierName = "command" | "option" | "shift" | "control";

export type MirrorModifierKey = {
  readonly name: MirrorModifierName;
  /** USB HID usage of the left-hand modifier; the Mac translates it. */
  readonly usage: number;
  /** The key event's modifier bit, matching MirrorHID/MirrorHid exactly. */
  readonly bit: number;
};

/** Reading order matches the ask: Cmd, Opt, Shift, Ctrl. */
export const MIRROR_MODIFIER_KEYS: readonly MirrorModifierKey[] = [
  { name: "command", usage: 227, bit: 1 << 20 },
  { name: "option", usage: 226, bit: 1 << 19 },
  { name: "shift", usage: 225, bit: 1 << 17 },
  { name: "control", usage: 224, bit: 1 << 18 },
];

/** The key event's modifier field: one bit per sticky modifier. */
export type MirrorModifierBits = number;

export const MIRROR_NO_MODIFIERS: MirrorModifierBits = 0;

/** Every bit the schema admits; a send can never carry one outside it. */
export const MIRROR_MODIFIER_MASK: MirrorModifierBits = MIRROR_MODIFIER_KEYS.reduce(
  (mask, entry) => mask | entry.bit,
  MIRROR_NO_MODIFIERS,
);

/** Flip one sticky modifier: a second press releases it, the others stay. */
export function toggleMirrorModifier(
  latched: MirrorModifierBits,
  name: MirrorModifierName,
): MirrorModifierBits {
  const entry = MIRROR_MODIFIER_KEYS.find((key) => key.name === name);
  return entry === undefined ? latched : latched ^ entry.bit;
}

/**
 * Read the latch for the next key: the event carries exactly the latched bits
 * and the latch is empty again, so a modifier never leaks into a second key.
 */
export function takeMirrorModifiers(latched: MirrorModifierBits): {
  readonly modifiers: MirrorModifierBits;
  readonly latched: MirrorModifierBits;
} {
  return {
    modifiers: latched & MIRROR_MODIFIER_MASK,
    latched: MIRROR_NO_MODIFIERS,
  };
}

export type MirrorFunctionKeyName =
  | "f1"
  | "f2"
  | "f3"
  | "f4"
  | "f5"
  | "f6"
  | "f7"
  | "f8"
  | "f9"
  | "f10"
  | "f11"
  | "f12";

export type MirrorFunctionKey = {
  readonly name: MirrorFunctionKeyName;
  /** USB HID usage: the Mac translates it; this device never sends a key code. */
  readonly usage: number;
};

/** USB HID 0x3A-0x45: F1 through F12 in reading order. */
export const MIRROR_FUNCTION_KEYS: readonly MirrorFunctionKey[] = [
  { name: "f1", usage: 58 },
  { name: "f2", usage: 59 },
  { name: "f3", usage: 60 },
  { name: "f4", usage: 61 },
  { name: "f5", usage: 62 },
  { name: "f6", usage: 63 },
  { name: "f7", usage: 64 },
  { name: "f8", usage: 65 },
  { name: "f9", usage: 66 },
  { name: "f10", usage: 67 },
  { name: "f11", usage: 68 },
  { name: "f12", usage: 69 },
];

/** Whether one usage is in the function row's fixed set. */
export function isMirrorFunctionKeyUsage(usage: number): boolean {
  return MIRROR_FUNCTION_KEYS.some((entry) => entry.usage === usage);
}

export type MirrorShortcutKeyName =
  | "c"
  | "v"
  | "x"
  | "z"
  | "a"
  | "s"
  | "f"
  | "t"
  | "w"
  | "q"
  | "n"
  | "space";

export type MirrorShortcutKey = {
  readonly name: MirrorShortcutKeyName;
  /** USB HID usage: the Mac translates it; this device never sends a key code. */
  readonly usage: number;
};

/**
 * The shortcut row: the letters of the everyday Mac shortcuts plus space, in
 * the order people reach for them (copy, paste, cut, undo, select all, save,
 * find, new tab, close, quit, new). USB HID: a is 4 through z at 29, space 44.
 * The row is drawn only while a modifier is latched, and a shortcut key never
 * rides the command path without one: a bare letter would be typing, which is
 * the keyboard's job, not the strip's.
 */
export const MIRROR_SHORTCUT_KEYS: readonly MirrorShortcutKey[] = [
  { name: "c", usage: 6 },
  { name: "v", usage: 25 },
  { name: "x", usage: 27 },
  { name: "z", usage: 29 },
  { name: "a", usage: 4 },
  { name: "s", usage: 22 },
  { name: "f", usage: 9 },
  { name: "t", usage: 23 },
  { name: "w", usage: 26 },
  { name: "q", usage: 20 },
  { name: "n", usage: 17 },
  { name: "space", usage: 44 },
];

/** Whether one usage is in the shortcut row's fixed set. */
export function isMirrorShortcutUsage(usage: number): boolean {
  return MIRROR_SHORTCUT_KEYS.some((entry) => entry.usage === usage);
}

/**
 * Whether one usage may ride the command path: the compact row, F1-F12 and
 * the shortcut row. A shortcut key still needs a modifier; see
 * `admitsMirrorCommandKey`.
 */
export function isMirrorCommandUsage(usage: number): boolean {
  return isMirrorKeyUsage(usage) || isMirrorFunctionKeyUsage(usage) || isMirrorShortcutUsage(usage);
}

/** Whether a modifier field is exactly inside the schema's mask. */
export function admitsMirrorModifiers(modifiers: MirrorModifierBits): boolean {
  // The explicit bound keeps values past 32-bit coercion (2 ** 32 reads as 0
  // through `&`) from passing; the bit test still rejects masked-out bits.
  return (
    Number.isInteger(modifiers) &&
    modifiers >= 0 &&
    modifiers <= MIRROR_MODIFIER_MASK &&
    (modifiers & ~MIRROR_MODIFIER_MASK) === 0
  );
}

/**
 * One key event's full admission, the same rule native applies: a command
 * usage, a modifier field inside the mask, and at least one modifier on a
 * shortcut key.
 */
export function admitsMirrorCommandKey(usage: number, modifiers: MirrorModifierBits): boolean {
  if (!isMirrorCommandUsage(usage) || !admitsMirrorModifiers(modifiers)) return false;
  return !isMirrorShortcutUsage(usage) || modifiers !== MIRROR_NO_MODIFIERS;
}

/**
 * The command strip's admission: the same live-grant rule as the compact key
 * row, plus what the strip can actually deliver. Paste needs a text sender;
 * the HID key path carries keys, never committed clipboard text.
 */
export function mirrorCommandKeysState(input: {
  readonly consent: "available" | "pending" | "active" | undefined;
  /** The live share is a whole display, not one Mac window. */
  readonly screenShare: boolean;
  readonly nativePath: boolean;
  readonly acting: boolean;
  readonly disconnecting: boolean;
  readonly controlStopping: boolean;
  /** This build can send committed clipboard text to the Mac. */
  readonly textPath: boolean;
}): { readonly disabled: boolean; readonly paste: boolean } | null {
  const row = mirrorKeyRowState(input);
  if (row === null) return null;
  return { disabled: row.disabled, paste: input.textPath && !row.disabled };
}
