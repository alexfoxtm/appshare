/**
 * The Mirror stage's status line as one pure model. `reconnecting` follows
 * the native retry owner: shown only for a `reconnecting` bridge state,
 * never inferred from a reason. A close is terminal. The stage keeps
 * Retry/Back ownership.
 */

import type {
  ConnectionState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import { mirrorStatusCopy } from "./mirrorCopy";

export type MirrorStatusKind =
  | "checking"
  | "connecting"
  | "reconnecting"
  | "waitingForShare"
  | "startingShare"
  | "closed"
  | "ended"
  | "foreign"
  | "error";

/**
 * The reason a live route still waits, from facts the session already holds:
 * the sources publication (locked / another user / nothing offered). Unknown
 * stays null and the line stays generic — a reason is never guessed.
 */
export type MirrorWaitingCause = "macLocked" | "otherUser" | "notOffered";

export type MirrorStatusModel = {
  readonly kind: MirrorStatusKind;
  readonly title: string;
};

/**
 * A first-picture wait has no progress of its own, so its age is what the
 * line can honestly say: just started, connected and silent, or silent long
 * enough that the Mac is the thing to look at. The native start owns the
 * deadline; these stages never close anything.
 */
export type MirrorStartWait = "starting" | "connected" | "noPicture";

/** Past this age the line names the live link instead of the start. */
export const START_CONNECTED_MS = 5_000;
/** Past this age the line stops sounding like the start is still under way. */
export const START_NO_PICTURE_MS = 15_000;

/** The staged wait for an age in milliseconds; pure so copy and stage agree. */
export function startingWaitFor(startingForMs: number): MirrorStartWait {
  if (startingForMs >= START_NO_PICTURE_MS) return "noPicture";
  if (startingForMs >= START_CONNECTED_MS) return "connected";
  return "starting";
}

export type MirrorStatusInput = {
  readonly loading: boolean;
  readonly connection: ConnectionState | null;
  readonly share: ShareState | null;
  /** Safe-to-show line already resolved from an error code, or null. */
  readonly error: string | null;
  readonly foreignMac: boolean;
  /** Localized close reason; null when the connection is not closed. */
  readonly closedReason: string | null;
  /** Localized share-end reason; null when no share ended. */
  readonly shareEndedReason: string | null;
  /**
   * The sources publication the session holds, or null when it holds none.
   * After the first getters, or when a connected link leaves connected, the
   * session clears its publication and the hook substitutes an empty one for
   * rendering — but no publication means no reason, so only a non-null value
   * here may qualify a waiting line.
   */
  readonly sources: Sources | null;
  /**
   * How long the current start has waited for its first picture, 0 when no
   * start is pending. This is the wait's own age, never a guess about the
   * Mac; a picture that stopped changing is a sharing state, not this wait.
   */
  readonly startingForMs?: number;
};

/**
 * Names the qualified waiting line from a publication the session holds.
 * Null — no publication held — never names a reason: a connect or a
 * reconnect that still waits on its sources stays on the generic line.
 * A held but empty catalog does name it: the Mac published nothing to
 * watch, which is a fact, not a guess.
 */
function waitingCauseForSources(sources: Sources | null): MirrorWaitingCause | null {
  if (sources === null) return null;
  if (sources.unavailable === "macLocked") return "macLocked";
  if (sources.unavailable === "otherUserOnScreen") return "otherUser";
  if (!sources.screen.offered && !sources.window.offered && sources.window.devicePicker !== true) {
    return "notOffered";
  }
  return null;
}

/**
 * Names the qualified waiting line. A start already admitted keeps its
 * generic line: the start, not the wait, is in flight.
 */
function waitingTitle(sources: Sources | null, fallback: () => string): string {
  switch (waitingCauseForSources(sources)) {
    case "macLocked":
      return mirrorStatusCopy.waitingLocked();
    case "otherUser":
      return mirrorStatusCopy.waitingOtherUser();
    case "notOffered":
      return mirrorStatusCopy.waitingNotOffered();
    default:
      return fallback();
  }
}

/**
 * Priority: loading, getter error, foreign Mac, a native retry in flight,
 * closed connection, ended share, then live connection and share phases.
 * Connecting outranks a retained starting share so a new connection never
 * reads as the old share's start.
 */
export function mirrorStatusModel(input: MirrorStatusInput): MirrorStatusModel {
  if (input.loading) {
    return { kind: "checking", title: mirrorStatusCopy.checking() };
  }
  if (input.error !== null) {
    return { kind: "error", title: input.error };
  }
  if (input.foreignMac) {
    return { kind: "foreign", title: mirrorStatusCopy.foreignMac() };
  }
  const connection = input.connection;
  if (connection?.phase === "reconnecting") {
    // Native owns the retry, so this is not a terminal close: no reason and no
    // manual Retry belong here. Attempt context is shown when the bridge
    // exposes it.
    const attempt =
      Number.isInteger(connection.attempt) && connection.attempt > 0
        ? connection.attempt
        : undefined;
    return { kind: "reconnecting", title: mirrorStatusCopy.reconnecting(attempt) };
  }
  if (input.closedReason !== null) {
    return { kind: "closed", title: input.closedReason };
  }
  if (input.share?.phase === "ended") {
    return {
      kind: "ended",
      title: input.shareEndedReason ?? mirrorStatusCopy.sharingEnded(),
    };
  }
  if (input.connection?.phase === "connecting") {
    return { kind: "connecting", title: waitingTitle(input.sources, mirrorStatusCopy.connecting) };
  }
  if (input.share?.phase === "starting") {
    // Only a live link can say it is connected; a retained start on a closed
    // or idle connection keeps the plain line.
    const wait =
      input.connection?.phase === "connected"
        ? startingWaitFor(input.startingForMs ?? 0)
        : "starting";
    switch (wait) {
      case "connected":
        return { kind: "startingShare", title: mirrorStatusCopy.startingConnected() };
      case "noPicture":
        return { kind: "startingShare", title: mirrorStatusCopy.startingNoPicture() };
      default:
        return { kind: "startingShare", title: mirrorStatusCopy.startingShare() };
    }
  }
  return {
    kind: "waitingForShare",
    title: waitingTitle(input.sources, mirrorStatusCopy.waitingForShare),
  };
}

/**
 * Whether the in-picture status chip belongs over the Mirror view: only while
 * an initial start still waits for its first frame. Native publishes
 * `sharing` in the same turn as that frame, so a missed frame event cannot
 * leave the chip behind; a start that never draws times out into a closed
 * connection. A replacement keeps the established picture and emits no
 * `starting`, so it gets no chip.
 */
export function pendingShareStatus(share: ShareState | null): boolean {
  return share?.phase === "starting";
}
