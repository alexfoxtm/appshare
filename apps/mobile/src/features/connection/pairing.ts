import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";

/**
 * The one wording for a stale pairing, shared by the pairing error, the saved
 * row and Mirror's diagnosis: Find and Scan read the same native codes, so
 * they must not explain the same condition differently.
 */
export const rePairRequiredMessage = msg("Forget the old pairing on this device, then pair again.");

/** The wording for a refusal both pairing paths show. */
export const savedMacPairingMessages = {
  duplicate: msg("This Mac is already saved on this device."),
  "re-pair-required": rePairRequiredMessage,
} as const;

/** What the person can do about a saved-Mac refusal, beyond reading it. */
export type SavedMacPairingAction = "show-saved" | "forget-old";

export function savedMacPairingAction(code: string): SavedMacPairingAction | null {
  switch (code) {
    case "duplicate":
      return "show-saved";
    case "re-pair-required":
      return "forget-old";
    default:
      return null;
  }
}

export function savedMacPairingActionLabel(action: SavedMacPairingAction): string {
  return action === "show-saved" ? m(msg("Show Saved Mac")) : m(msg("Forget Old Pairing"));
}

/**
 * Fixed user-safe text for a native pairing failure. `null` means nothing is
 * shown: the person cancelled, or another attempt holds the screen. Unknown
 * codes get the generic line; the native code is never echoed.
 */
export function appSharePairingErrorText(code: string): string | null {
  switch (code) {
    case "cancelled":
      return null;
    case "busy":
      return m(msg("Another pairing screen is open. Close it and try again."));
    case "pairing-unavailable":
      return m(msg("Pairing isn't available right now. Try again later."));
    case "camera-unconfigured":
      return m(
        msg(
          "The camera isn't configured for scanning. Use a version of AppShare that supports pairing.",
        ),
      );
    case "camera-unavailable":
      return m(msg("The camera can't start right now. Another app may be using it. Try again."));
    case "denied":
      // The native comparison can be declined independently of camera permission.
      return m(msg("Pairing was denied. Check both screens and try again."));
    case "timeout":
      return m(msg("Pairing timed out. Try again."));
    case "wrong-mac":
      return m(msg("That code belongs to a different Mac."));
    case "identity-mismatch":
      return m(msg("The Mac's identity didn't match. Try again."));
    case "duplicate":
      return m(savedMacPairingMessages.duplicate);
    case "unavailable":
      return m(
        msg(
          "This device can't save another Mac right now. If the list is full, forget a Mac you don't use, then try again.",
        ),
      );
    case "re-pair-required":
      return m(savedMacPairingMessages["re-pair-required"]);
    case "unconfirmed":
      return m(
        msg(
          "Check your Mac: pairing wasn’t confirmed here. Remove this device on the Mac before trying a new code.",
        ),
      );
    case "not-paired":
      return m(msg("The Mac isn't reachable. Make sure it shows the pairing screen."));
    case "proof-rejected":
      return m(msg("The Mac couldn't verify this device. Try again."));
    case "invalid-request":
      return m(msg("The pairing request was invalid. Try again."));
    case "anchor-required":
    case "anchor-unavailable":
      return m(msg("Couldn't open the scanner here. Try again."));
    case "not-presentable":
      return m(msg("Couldn't open the scanner here. Try again."));
    case "identity-unavailable":
      return m(msg("This device's identity isn't available. Try again."));
    case "bridge-unavailable":
      return m(
        msg(
          "Can't reach your Mac over AppShare Network. Check that both devices are signed in to the same account and the Mac is online.",
        ),
      );
    case "refused-busy":
      return m(msg("Your Mac is busy pairing with another device. Wait a moment and try again."));
    case "refused-declined":
      return m(msg("Your Mac declined the pairing."));
    case "refused":
      return m(msg("Your Mac refused the pairing. Try again."));
    case "refused-expired":
      return m(msg("The code expired. Show a new code on your Mac."));
    case "refused-stopped":
      return m(msg("The pairing screen on your Mac closed. Try again."));
    case "refused-closed":
      return m(msg("The Mac closed the connection. Try again."));
    case "refused-code":
      return m(msg("The Mac rejected the code. Try again."));
    default:
      return m(msg("Pairing didn't finish. Try again."));
  }
}

/**
 * Whether the pairing path toggles (Find nearby Macs, Scan to connect) are
 * disabled. They stay off for as long as a pairing is in progress, so a second
 * path cannot be started or swapped in over a running one. Cancel is not a
 * toggle and is never gated by this.
 */
export function isPairingPathToggleDisabled(state: {
  readonly pending: "local" | "network" | null;
  readonly closing: boolean;
}): boolean {
  return state.pending !== null || state.closing;
}
