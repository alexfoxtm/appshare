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

/**
 * The row's admission. It exists only while the Mac's control consent is
 * active and this build has the native HID tap path. In-flight work disables
 * it instead of removing it, so the row never jumps while a person aims.
 */
export function mirrorKeyRowState(input: {
  readonly consent: "available" | "pending" | "active" | undefined;
  readonly nativePath: boolean;
  readonly acting: boolean;
  readonly disconnecting: boolean;
  readonly controlStopping: boolean;
}): { readonly disabled: boolean } | null {
  if (input.consent !== "active" || !input.nativePath) return null;
  return {
    disabled: input.acting || input.disconnecting || input.controlStopping,
  };
}
