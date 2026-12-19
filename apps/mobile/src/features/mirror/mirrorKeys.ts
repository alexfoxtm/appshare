/**
 * The compact key row's fixed keys, their USB HID usages and the one admission rule the row
 * shares with the session. The usages are exactly the numbers `MirrorHID` (iOS) and `MirrorHid`
 * (Android) admit on the same key path: Esc, Tab, the four arrows, Return, forward Delete, Home,
 * End, Page Up and Page Down. The row is a shortcut into that path, never a new wire event.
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
  /**
   * A hold repeats this key (each repeat is a complete tap). Only the
   * navigation keys that benefit from it; Esc, Tab, Return, Home and End stay
   * one press, so a hold can never trigger something destructive.
   */
  readonly repeat: boolean;
};

/** Reading order; each usage matches the native HID table. */
export const MIRROR_KEY_ROW: readonly MirrorKey[] = [
  { name: "escape", usage: 41, repeat: false },
  { name: "tab", usage: 43, repeat: false },
  { name: "left", usage: 80, repeat: true },
  { name: "down", usage: 81, repeat: true },
  { name: "up", usage: 82, repeat: true },
  { name: "right", usage: 79, repeat: true },
  { name: "return", usage: 40, repeat: false },
  { name: "forwardDelete", usage: 76, repeat: true },
  { name: "home", usage: 74, repeat: false },
  { name: "end", usage: 77, repeat: false },
  { name: "pageUp", usage: 75, repeat: true },
  { name: "pageDown", usage: 78, repeat: true },
];

/** Whether one usage is in the row's fixed set; native checks the same set. */
export function isMirrorKeyUsage(usage: number): boolean {
  return MIRROR_KEY_ROW.some((entry) => entry.usage === usage);
}

/**
 * The key row's one drawn state: toggled from the menu, or held by the IME's
 * band. The reserved height is the IME state the strip actually lays out from
 * (it outlives the hide animation), so the More options row, the bar's
 * keyboard control and the strip can never disagree about whether keys are up.
 */
export function mirrorKeysShown(input: {
  readonly keysOpen: boolean;
  readonly keyboardReservedHeight: number;
}): boolean {
  return input.keysOpen || input.keyboardReservedHeight > 0;
}

/**
 * The row's admission. It exists only while the Mac's control consent is active for a
 * whole-display share and this build has the native HID tap path: a window share is
 * single-window, so it has no key row (the same rule that keeps Touchpad off one). In-flight
 * work disables it instead of removing it, so the row never jumps while a person aims.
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
