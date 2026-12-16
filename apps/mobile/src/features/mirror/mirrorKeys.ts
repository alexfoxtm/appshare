/**
 * The compact key row's fixed keys, their USB HID usages and the one
 * admission rule the row shares with the session.
 *
 * The usages are exactly the numbers `MirrorHID` (iOS) and `MirrorHid`
 * (Android) admit on the same key path: Esc, Tab, the four arrows, Return,
 * forward Delete, Home, End, Page Up and Page Down. The row is a shortcut
 * into that existing key path, never a new wire event, and it never asks the
 * Mac for control.
 */

export type MirrorKeyName =
  | "escape"
  | "tab"
  | "left"
  | "down"
  | "up"
  | "right"
  | "return"
  | "forwardDelete"
  | "home"
  | "end"
  | "pageUp"
  | "pageDown";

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
  { name: "forwardDelete", usage: 76 },
  { name: "home", usage: 74 },
  { name: "end", usage: 77 },
  { name: "pageUp", usage: 75 },
  { name: "pageDown", usage: 78 },
];

/** Whether one usage is in the row's fixed set; native checks the same set. */
export function isMirrorKeyUsage(usage: number): boolean {
  return MIRROR_KEY_ROW.some((entry) => entry.usage === usage);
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
