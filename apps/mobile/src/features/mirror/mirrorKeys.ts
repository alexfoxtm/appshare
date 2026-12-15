/**
 * The compact key row's fixed keys, their USB HID usages and the one
 * admission rule the row shares with the session.
 *
 * The usages are exactly the numbers `MirrorHID` (iOS) and `MirrorHid`
 * (Android) already send for a hardware keyboard: Esc, Tab, the four arrows
 * and Return. The row is a shortcut into that existing key path, never a new
 * wire event, and it never asks the Mac for control.
 */

export type MirrorKeyName = "escape" | "tab" | "left" | "down" | "up" | "right" | "return";

export type MirrorKey = {
  readonly name: MirrorKeyName;
  /** USB HID usage: the Mac translates it; this device never sends a key code. */
  readonly usage: number;
};

/** Reading order; each usage matches the native HID table. */
export const MIRROR_KEY_ROW: readonly MirrorKey[] = [
  { name: "escape", usage: 41 },
  { name: "tab", usage: 43 },
  { name: "left", usage: 80 },
  { name: "down", usage: 81 },
  { name: "up", usage: 82 },
  { name: "right", usage: 79 },
  { name: "return", usage: 40 },
];

/** Whether one usage is in the row's fixed set; native checks the same set. */
export function isMirrorKeyUsage(usage: number): boolean {
  return MIRROR_KEY_ROW.some((entry) => entry.usage === usage);
}

export type MirrorModifierName = "control" | "option" | "shift" | "command";

export type MirrorModifier = {
  readonly name: MirrorModifierName;
  /** The UIKeyModifierFlags bit the wire already carries (bits 17..20). */
  readonly flag: number;
};

/** The Mac's own reading order: ⌃ ⌥ ⇧ ⌘. Flags match `MirrorHID` / `MirrorHid`. */
export const MIRROR_MODIFIERS: readonly MirrorModifier[] = [
  { name: "control", flag: 0x4_0000 },
  { name: "option", flag: 0x8_0000 },
  { name: "shift", flag: 0x2_0000 },
  { name: "command", flag: 0x10_0000 },
];

/** Bits 17..20; native masks with the same value. */
export const MIRROR_MODIFIER_MASK = 0x1e_0000;

export type MirrorShortcutKey = {
  /** The key face, also its accessible name ("Space" for the space bar). */
  readonly label: string;
  readonly usage: number;
};

/**
 * Keys that only make sense with a modifier held (⌘C, ⌘V, ⌘Space): the
 * strip shows them while a modifier is latched, and native accepts a letter
 * or the space bar only when the stroke carries at least one modifier, so
 * the row never becomes a second way to type text.
 */
export const MIRROR_SHORTCUT_KEYS: readonly MirrorShortcutKey[] = [
  ...["C", "V", "X", "Z", "A", "S", "F", "T", "W", "Q", "N"].map((label) => ({
    label,
    usage: 4 + label.charCodeAt(0) - "A".charCodeAt(0),
  })),
  { label: "Space", usage: 44 },
];

/** The modifier mask for a set of latched modifiers, in wire bits. */
export function mirrorModifierMask(latched: ReadonlySet<MirrorModifierName>): number {
  let mask = 0;
  for (const entry of MIRROR_MODIFIERS) if (latched.has(entry.name)) mask |= entry.flag;
  return mask;
}

/**
 * One stroke the key route may send: a row key with any modifiers, or a
 * shortcut letter or the space bar with at least one modifier. Native checks
 * the same rule (`MirrorHid.isKeyRouteStroke` / `MirrorHID.isRouteStroke`).
 */
export function isMirrorKeyStroke(usage: number, modifiers: number): boolean {
  if (!Number.isInteger(modifiers) || modifiers < 0 || (modifiers & ~MIRROR_MODIFIER_MASK) !== 0) {
    return false;
  }
  if (isMirrorKeyUsage(usage)) return true;
  if (modifiers === 0 || !Number.isInteger(usage)) return false;
  return (usage >= 4 && usage <= 29) || usage === 44;
}

/**
 * The row's admission. It exists only while the Mac's control consent is
 * active for a whole-display share and this build has the native HID tap
 * path: a window share is single-window, so it has no key row (the same rule
 * that keeps Touchpad off one). In-flight work disables it instead of
 * removing it, so the row never jumps while a person aims.
 */
export function mirrorKeyRowState(input: {
  readonly consent: "available" | "pending" | "active" | undefined;
  /** The live share is a whole display, not one Mac window. */
  readonly screenShare: boolean;
  readonly nativePath: boolean;
  readonly acting: boolean;
  readonly disconnecting: boolean;
  readonly controlStopping: boolean;
}): { readonly disabled: boolean } | null {
  if (input.consent !== "active" || !input.screenShare || !input.nativePath) return null;
  return {
    disabled: input.acting || input.disconnecting || input.controlStopping,
  };
}
