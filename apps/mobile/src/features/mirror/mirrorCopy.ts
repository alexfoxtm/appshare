/** Fixed local copy for Mirror state, keyed by the native reason and error
 * literals. Bridge messages are never rendered; an unknown literal gets a
 * neutral line. Resolved at call time so the screen's language applies. */

import { msg } from "gt-react-native";

import { m, type MessageResolver } from "../../i18n/messages";
import type { CloseReason, MirrorError } from "../../../modules/appshare-mirror/src/index.ts";
import type { DisconnectName } from "./useMirrorDisconnectName";

export function disconnectConfirmation(
  identity: DisconnectName | null,
  owner: string | undefined,
  resolve: MessageResolver = m,
) {
  return {
    title: identity?.isCurrent(owner)
      ? resolve(msg`Disconnect from ${{ name: identity.name }}?`)
      : resolve(msg("Disconnect from this Mac?")),
    message: resolve(msg("Mirroring stops on this device. The Mac keeps running.")),
    confirmText: resolve(msg("Disconnect")),
  };
}

const windowClosed = (resolve: MessageResolver) => resolve(msg("The shared window closed."));

const closeReasonCopy: Record<CloseReason, (resolve: MessageResolver) => string> = {
  userDisconnected: (resolve: MessageResolver = m) => resolve(msg("You disconnected.")),
  macQuit: (resolve: MessageResolver = m) => resolve(msg("The Mac stopped sharing.")),
  macSleeping: (resolve: MessageResolver = m) => resolve(msg("The Mac went to sleep.")),
  macRestarting: (resolve: MessageResolver = m) => resolve(msg("The Mac is restarting.")),
  removed: (resolve: MessageResolver = m) => resolve(msg("This Mac was removed.")),
  pairingRequired: (resolve: MessageResolver = m) => resolve(msg("Pair with this Mac again.")),
  updateRequired: (resolve: MessageResolver = m) =>
    resolve(msg("Update AppShare to keep mirroring.")),
  busy: (resolve: MessageResolver = m) => resolve(msg("The Mac is busy.")),
  networkLost: (resolve: MessageResolver = m) => resolve(msg("Lost the connection to the Mac.")),
  windowClosed,
  refused: (resolve: MessageResolver = m) => resolve(msg("The mirror connection closed.")),
  timeout: (resolve: MessageResolver = m) => resolve(msg("The Mac did not answer in time.")),
  macLocked: (resolve: MessageResolver = m) => resolve(msg("Unlock your Mac to continue")),
  macSessionUnavailable: (resolve: MessageResolver = m) =>
    resolve(msg("Your Mac session is unavailable")),
  appBackgrounded: (resolve: MessageResolver = m) =>
    resolve(msg("Mirroring stopped when the app went to the background.")),
  moduleInactive: (resolve: MessageResolver = m) =>
    resolve(msg("Mirror is unavailable in this app session.")),
  moduleReplaced: (resolve: MessageResolver = m) => resolve(msg("Mirror restarted in the app.")),
  moduleDestroyed: (resolve: MessageResolver = m) => resolve(msg("This app session ended.")),
  cancelled: (resolve: MessageResolver = m) => resolve(msg("Cancelled.")),
};

/** One line for a close reason; null stays null. */
export function describeCloseReason(
  reason: string | null,
  resolve: MessageResolver = m,
): string | null {
  if (reason === null) return null;
  return (
    closeReasonCopy[reason as CloseReason]?.(resolve) ?? resolve(msg("The connection closed."))
  );
}

/**
 * One next step for a closed connection, keyed by the native close reason.
 * Only states the step the route already offers (Retry/Back): nothing new is
 * probed, requested or retried on its own. Null means the title stands alone
 * (paired again, updated, removed, foreign, cancelled, or generic).
 */
const closeGuidanceCopy: Partial<Record<CloseReason, (resolve: MessageResolver) => string>> = {
  macSleeping: (resolve: MessageResolver = m) => resolve(msg("Wake the Mac, then Retry.")),
  networkLost: (resolve: MessageResolver = m) =>
    resolve(msg("Check Wi-Fi or AppShare Network on both devices, then Retry.")),
  timeout: (resolve: MessageResolver = m) => resolve(msg("Try again.")),
  busy: (resolve: MessageResolver = m) => resolve(msg("Try again in a little while.")),
  appBackgrounded: (resolve: MessageResolver = m) =>
    resolve(msg("Connect again to start sharing.")),
};

/** One next step for a close reason; null when the title stands alone. */
export function describeCloseGuidance(
  reason: string | null,
  resolve: MessageResolver = m,
): string | null {
  if (reason === null) return null;
  return closeGuidanceCopy[reason as CloseReason]?.(resolve) ?? null;
}

export function macRecoveryReason(reason: string | null) {
  return reason === "macLocked" || reason === "macSessionUnavailable" ? reason : null;
}

const errorCopy: Partial<Record<MirrorError["code"], (resolve: MessageResolver) => string>> = {
  notConnected: (resolve: MessageResolver = m) => resolve(msg("Not connected to this Mac.")),
  pairingRequired: (resolve: MessageResolver = m) => resolve(msg("Pair with this Mac first.")),
  macOffline: (resolve: MessageResolver = m) => resolve(msg("This Mac is offline.")),
  networkSignedOut: (resolve: MessageResolver = m) =>
    resolve(msg("Sign in again to reach this Mac.")),
  updateRequired: (resolve: MessageResolver = m) =>
    resolve(msg("Update AppShare to keep mirroring.")),
  busy: (resolve: MessageResolver = m) => resolve(msg("The Mac is busy.")),
  timeout: (resolve: MessageResolver = m) => resolve(msg("The Mac did not answer in time.")),
  cancelled: (resolve: MessageResolver = m) => resolve(msg("Cancelled.")),
  notOffered: (resolve: MessageResolver = m) =>
    resolve(msg("The Mac is not offering a mirror right now.")),
  offerExpired: (resolve: MessageResolver = m) => resolve(msg("That list is no longer live.")),
  denied: (resolve: MessageResolver = m) => resolve(msg("The Mac did not allow this.")),
  macLocked: (resolve: MessageResolver = m) => resolve(msg("The Mac is locked.")),
  noPicture: (resolve: MessageResolver = m) => resolve(msg("There is no picture yet.")),
  superseded: (resolve: MessageResolver = m) => resolve(msg("A newer connection took its place.")),
  homeRouteUnavailable: () =>
    m(msg("Couldn’t reach this Mac. Check Wi-Fi or sign in to AppShare Network on both devices.")),
  homeRouteAmbiguous: (resolve: MessageResolver = m) =>
    resolve(msg("More than one local route was found for this Mac.")),
  homeRouteAuthenticationUnavailable: (resolve: MessageResolver = m) =>
    resolve(msg("Couldn’t verify this Mac’s identity.")),
  homeIdentityUnavailable: (resolve: MessageResolver = m) =>
    resolve(msg("This device’s pairing identity is unavailable.")),
  homePinMismatch: (resolve: MessageResolver = m) =>
    resolve(msg("The Mac’s identity does not match the saved pairing.")),
  homeProtocolMismatch: (resolve: MessageResolver = m) =>
    resolve(msg("The Mac did not negotiate the expected AppShare protocol.")),
  connectionFailed: (resolve: MessageResolver = m) =>
    resolve(msg("The connection to this Mac failed.")),
  appBackgrounded: (resolve: MessageResolver = m) =>
    resolve(msg("Mirror closes when the app goes to the background.")),
  moduleInactive: (resolve: MessageResolver = m) =>
    resolve(msg("Mirror is unavailable in this app session.")),
  moduleReplaced: (resolve: MessageResolver = m) => resolve(msg("Mirror restarted in the app.")),
  moduleDestroyed: (resolve: MessageResolver = m) => resolve(msg("This app session ended.")),
};

/** One line for a native error code, never its bridge message. */
export function describeMirrorError(code: string, resolve: MessageResolver = m): string {
  return errorCopy[code as MirrorError["code"]]?.(resolve) ?? resolve(msg("Something went wrong."));
}

/**
 * Fixed local copy for the Mirror status line, keyed by the status kind. A
 * pending start is generic on purpose: the share state and the sources arrive
 * independently, so a retained share's name may be stale.
 */
export const mirrorStatusCopy = {
  checking: (resolve: MessageResolver = m) => resolve(msg("Connecting to the mirror…")),
  connecting: (resolve: MessageResolver = m) => resolve(msg("Connecting to the Mac…")),
  /**
   * Native owns the retry (A7): this line states its fact, never a promise of
   * our own. The attempt is shown only when the bridge exposes it.
   */
  reconnecting: (attempt?: number, resolve: MessageResolver = m) =>
    attempt === undefined
      ? resolve(msg("Reconnecting…"))
      : resolve(msg`Reconnecting… (attempt ${{ attempt }})`),
  waitingForShare: (resolve: MessageResolver = m) => resolve(msg("Waiting for the Mac to share…")),
  // Qualified waiting lines restate the fixed error copy the session already
  // holds (same source strings, so no new translation keys): a waiting
  // connection names the reason instead of waiting generically.
  waitingLocked: (resolve: MessageResolver = m) => resolve(msg("The Mac is locked.")),
  waitingOtherUser: (resolve: MessageResolver = m) => resolve(msg("Another user is on screen")),
  waitingNotOffered: (resolve: MessageResolver = m) =>
    resolve(msg("The Mac is not offering a mirror right now.")),
  startingShare: (resolve: MessageResolver = m) => resolve(msg("Starting the share…")),
  slowLink: (resolve: MessageResolver = m) => resolve(msg("Slow connection. The picture may lag.")),
  pictureUnavailable: (resolve: MessageResolver = m) =>
    resolve(msg("This build can’t display the shared picture.")),
  foreignMac: (resolve: MessageResolver = m) => resolve(msg("This route opened a different Mac.")),
  foreignMacGuidance: (resolve: MessageResolver = m) =>
    resolve(msg("Go back and open the right one.")),
  sharingEnded: (resolve: MessageResolver = m) => resolve(msg("Sharing ended.")),
} as const;

const shareEndReasonCopy: Record<string, (resolve: MessageResolver) => string> = {
  stopped: (resolve: MessageResolver = m) => resolve(msg("Sharing stopped.")),
  windowClosed,
  macLocked: (resolve: MessageResolver = m) => resolve(msg("The Mac locked.")),
  revoked: (resolve: MessageResolver = m) => resolve(msg("The Mac stopped sharing.")),
  connectionClosed: (resolve: MessageResolver = m) => resolve(msg("The connection closed.")),
};

/** One line for a share-end reason; null stays null. */
export function describeShareEndReason(
  reason: string | null,
  resolve: MessageResolver = m,
): string | null {
  if (reason === null) return null;
  return shareEndReasonCopy[reason]?.(resolve) ?? resolve(msg("Sharing ended."));
}
