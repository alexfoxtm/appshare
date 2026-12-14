/**
 * The Mirror stage's status line as one pure model.
 *
 * Round 2/3 (Lane D): only states the native session emits today get a kind:
 * loading, connecting, waiting, an initial start, closed, foreign and error.
 * `ended` is the panel's existing defensive branch, preserved unchanged. The
 * model carries no actions: the stage keeps Retry/Back ownership, and no
 * native message is ever part of a title.
 */

import type {
  ConnectionState,
  ShareState,
} from "../../../modules/appshare-mirror/src/index.ts";
import { mirrorStatusCopy } from "./mirrorCopy";

export type MirrorStatusKind =
  | "checking"
  | "connecting"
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
  /** Known reason a live route still waits; null or omitted waits generically. */
  readonly waitingCause?: MirrorWaitingCause | null;
};

/**
 * Names the qualified waiting line. A start already admitted keeps its
 * generic line: the start, not the wait, is in flight.
 */
function waitingTitle(
  cause: MirrorWaitingCause | null | undefined,
  fallback: () => string,
): string {
  switch (cause) {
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
 * Priority preserves the panel it replaces: loading, getter error, foreign
 * Mac, closed connection, ended share, then the live connection and share
 * phases. A connecting connection outranks a retained starting share so a
 * new connection never reads as the old share's start.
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
    return { kind: "connecting", title: waitingTitle(input.waitingCause, mirrorStatusCopy.connecting) };
  }
  if (input.share?.phase === "starting") {
    return { kind: "startingShare", title: mirrorStatusCopy.startingShare() };
  }
  return {
    kind: "waitingForShare",
    title: waitingTitle(input.waitingCause, mirrorStatusCopy.waitingForShare),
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
