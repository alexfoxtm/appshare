/** Fixed local copy for Mirror state, keyed by the native reason and error
 * literals. Bridge messages are never rendered; an unknown literal gets a
 * neutral line. Resolved at call time so the screen's language applies. */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";
import type {
  CloseReason,
  MirrorError,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { DisconnectName } from "./useMirrorDisconnectName";
import type { MicrophoneNotice } from "./MicrophoneControl.ts";

export function disconnectConfirmation(identity: DisconnectName | null, owner: string | undefined) {
  return {
    title: identity?.isCurrent(owner)
      ? m(msg`Disconnect from ${{ name: identity.name }}?`)
      : m(msg("Disconnect from this Mac?")),
    message: m(msg("Mirroring stops on this device. The Mac keeps running.")),
    confirmText: m(msg("Disconnect")),
  };
}

const windowClosed = () => m(msg("The shared window closed."));

const closeReasonCopy: Record<CloseReason, () => string> = {
  userDisconnected: () => m(msg("You disconnected.")),
  macQuit: () => m(msg("The Mac stopped sharing.")),
  macSleeping: () => m(msg("The Mac went to sleep.")),
  macRestarting: () => m(msg("The Mac is restarting.")),
  removed: () => m(msg("This Mac was removed.")),
  pairingRequired: () => m(msg("Pair with this Mac again.")),
  updateRequired: () => m(msg("Update AppShare to keep mirroring.")),
  busy: () => m(msg("The Mac is busy.")),
  networkLost: () => m(msg("Lost the connection to the Mac.")),
  windowClosed,
  refused: () => m(msg("The mirror connection closed.")),
  remoteAccessOff: () => m(msg("Remote Access is off on the Mac.")),
  timeout: () => m(msg("The Mac did not answer in time.")),
  macLocked: () => m(msg("Unlock your Mac to continue")),
  macSessionUnavailable: () => m(msg("Your Mac session is unavailable")),
  appBackgrounded: () => m(msg("Mirroring stopped when the app went to the background.")),
  moduleInactive: () => m(msg("Mirror is unavailable in this app session.")),
  moduleReplaced: () => m(msg("Mirror restarted in the app.")),
  moduleDestroyed: () => m(msg("This app session ended.")),
  cancelled: () => m(msg("Cancelled.")),
};

/** One line for a close reason; null stays null. */
export function describeCloseReason(reason: string | null): string | null {
  if (reason === null) return null;
  return closeReasonCopy[reason as CloseReason]?.() ?? m(msg("The connection closed."));
}

/**
 * One next step for a closed connection, keyed by the native close reason.
 * Only states the step the route already offers (Retry/Back): nothing new is
 * probed, requested or retried on its own. Null means the title stands alone
 * (paired again, updated, removed, foreign, cancelled, or generic).
 */
const closeGuidanceCopy: Partial<Record<CloseReason, () => string>> = {
  macSleeping: () => m(msg("Wake the Mac, then Retry.")),
  networkLost: () => m(msg("Check Wi-Fi or AppShare Network on both devices, then Retry.")),
  timeout: () => m(msg("Try again.")),
  busy: () => m(msg("Try again in a little while.")),
  appBackgrounded: () => m(msg("Connect again to start sharing.")),
};

/** One next step for a close reason; null when the title stands alone. */
export function describeCloseGuidance(reason: string | null): string | null {
  if (reason === null) return null;
  return closeGuidanceCopy[reason as CloseReason]?.() ?? null;
}

export function macRecoveryReason(reason: string | null) {
  return reason === "macLocked" || reason === "macSessionUnavailable" ? reason : null;
}

const errorCopy: Partial<Record<MirrorError["code"], () => string>> = {
  notConnected: () => m(msg("Not connected to this Mac.")),
  pairingRequired: () => m(msg("Pair with this Mac first.")),
  macOffline: () => m(msg("This Mac is offline.")),
  busy: () => m(msg("The Mac is busy.")),
  timeout: () => m(msg("The Mac did not answer in time.")),
  cancelled: () => m(msg("Cancelled.")),
  notOffered: () => m(msg("The Mac is not offering a mirror right now.")),
  offerExpired: () => m(msg("That list is no longer live.")),
  denied: () => m(msg("The Mac did not allow this.")),
  macLocked: () => m(msg("The Mac is locked.")),
  noPicture: () => m(msg("There is no picture yet.")),
  superseded: () => m(msg("A newer connection took its place.")),
  keyboardUnavailable: () => m(msg("The keyboard didn’t open. Try again.")),
  homeRouteUnavailable: () =>
    m(msg("Couldn’t reach this Mac. Check Wi-Fi or sign in to AppShare Network on both devices.")),
  homeRouteAmbiguous: () => m(msg("More than one local route was found for this Mac.")),
  homeRouteAuthenticationUnavailable: () => m(msg("Couldn’t verify this Mac’s identity.")),
  homeIdentityUnavailable: () => m(msg("This device’s pairing identity is unavailable.")),
  homePinMismatch: () => m(msg("The Mac’s identity does not match the saved pairing.")),
  homeProtocolMismatch: () => m(msg("The Mac did not negotiate the expected AppShare protocol.")),
  connectionFailed: () => m(msg("The connection to this Mac failed.")),
  appBackgrounded: () => m(msg("Mirror closes when the app goes to the background.")),
  moduleInactive: () => m(msg("Mirror is unavailable in this app session.")),
  moduleReplaced: () => m(msg("Mirror restarted in the app.")),
  moduleDestroyed: () => m(msg("This app session ended.")),
};

/** One line for a native error code, never its bridge message. `note` is the
 * Mac's own explanation, shown only for `notOfferedNote`: one bounded
 * plain-text line, or the ordinary not-offered copy when there is none. */
export function describeMirrorError(code: string, note?: string): string {
  if (code === "notOfferedNote") {
    const line = macNoteLine(note);
    if (line !== null) return line;
    return errorCopy.notOffered?.() ?? m(msg("Something went wrong."));
  }
  return errorCopy[code as MirrorError["code"]]?.() ?? m(msg("Something went wrong."));
}

/** The most of a Mac note ever shown, in UTF-16 units. */
export const MAC_NOTE_LIMIT = 200;

/**
 * The Mac's own note as one plain-text line, or null when it has nothing to
 * say. Control, zero-width and direction characters are dropped, whitespace
 * collapses and the line is bounded, so a broken host cannot flood the screen
 * or reorder what is drawn.
 */
export function macNoteLine(note: string | null | undefined): string | null {
  if (typeof note !== "string") return null;
  const line = note
    .replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  if (line.length === 0) return null;
  return line.length > MAC_NOTE_LIMIT ? `${line.slice(0, MAC_NOTE_LIMIT - 1)}…` : line;
}

/**
 * Fixed local copy for the Mirror status line, keyed by the status kind. A
 * pending start is generic on purpose: the share state and the sources arrive
 * independently, so a retained share's name may be stale.
 */
export const mirrorStatusCopy = {
  checking: () => m(msg("Connecting to the mirror…")),
  connecting: () => m(msg("Connecting to the Mac…")),
  /**
   * Native owns the retry (A7): this line states its fact, never a promise of
   * our own. The attempt is shown only when the bridge exposes it.
   */
  reconnecting: (attempt?: number) =>
    attempt === undefined
      ? m(msg("Reconnecting…"))
      : m(msg`Reconnecting… (attempt ${{ attempt }})`),
  waitingForShare: () => m(msg("Waiting for the Mac to share…")),
  // Qualified waiting lines restate the fixed error copy the session already
  // holds (same source strings, so no new translation keys): a waiting
  // connection names the reason instead of waiting generically.
  waitingLocked: () => m(msg("The Mac is locked.")),
  waitingOtherUser: () => m(msg("Another user is on screen")),
  waitingNotOffered: () => m(msg("The Mac is not offering a mirror right now.")),
  startingShare: () => m(msg("Starting the share…")),
  // A start that has waited a while states what the phone knows: the link is
  // up and no picture has arrived. It never guesses a Mac-side cause.
  startingConnected: () => m(msg("The Mac is connected but hasn’t sent a picture yet.")),
  startingNoPicture: () => m(msg("The Mac isn’t sending a picture.")),
  startingNoPictureGuidance: () => m(msg("Check that the Mac is awake and still sharing.")),
  // A chosen window that sent no frame names itself. The Mac's own reason,
  // when its waiting message arrives, replaces this line instead.
  windowWaitingNoPicture: (app: string) =>
    app.trim() === ""
      ? m(msg("The window is not sending a picture yet"))
      : m(msg`${{ app: app.trim() }} is not sending a picture yet`),
  windowWaitingMinimized: () => m(msg("The window is minimized on the Mac.")),
  windowWaitingOtherSpace: () => m(msg("The window is on another Space on the Mac.")),
  windowWaitingAppHidden: (app: string) =>
    app.trim() === ""
      ? m(msg("The app is hidden on the Mac."))
      : m(msg`${{ app: app.trim() }} is hidden on the Mac.`),
  slowLink: () => m(msg("Slow connection. The picture may lag.")),
  controlTaken: () => m(msg("Another device is using this Mac. Tap to take control.")),
  // The settled chip is one short line; the full sentence stays the
  // announcement and the banner.
  controlTakenChip: () => m(msg("Another device has control")),
  controlStopped: () => m(msg("Control is off on your Mac. Choose Allow Control there.")),
  controlStoppedChip: () => m(msg("Control is off")),
  microphoneNeedsTrust: () => m(msg("The Mac needs microphone permission")),
  microphoneDenied: () => m(msg("Microphone access was denied")),
  microphoneStopped: () => m(msg("This device's microphone stopped")),
  microphoneReplaced: () => m(msg("Another device took the microphone")),
  pictureUnavailable: () => m(msg("This build can’t display the shared picture.")),
  foreignMac: () => m(msg("This route opened a different Mac.")),
  foreignMacGuidance: () => m(msg("Go back and open the right one.")),
  sharingEnded: () => m(msg("Sharing ended.")),
} as const;

const microphoneNoticeCopy: Record<NonNullable<MicrophoneNotice>, () => string> = {
  needsTrust: mirrorStatusCopy.microphoneNeedsTrust,
  denied: mirrorStatusCopy.microphoneDenied,
  stopped: mirrorStatusCopy.microphoneStopped,
  replaced: mirrorStatusCopy.microphoneReplaced,
};

/** One visible line for the Mac's microphone fallback notice. */
export function describeMicrophoneNotice(notice: MicrophoneNotice): string | null {
  return notice === null ? null : microphoneNoticeCopy[notice]();
}

/** One sentence for the Mac's shared-window wait, from its own reason. */
export function windowWaitReason(
  reason: NonNullable<Sources["window"]["wait"]>,
  app: string,
): string {
  switch (reason) {
    case "minimized":
      return mirrorStatusCopy.windowWaitingMinimized();
    case "otherSpace":
      return mirrorStatusCopy.windowWaitingOtherSpace();
    case "appHidden":
      return mirrorStatusCopy.windowWaitingAppHidden(app);
  }
}

const shareEndReasonCopy: Record<string, () => string> = {
  stopped: () => m(msg("Sharing stopped.")),
  windowClosed,
};

/** One line for a share-end reason; null stays null. */
export function describeShareEndReason(reason: string | null): string | null {
  if (reason === null) return null;
  return shareEndReasonCopy[reason]?.() ?? m(msg("Sharing ended."));
}
