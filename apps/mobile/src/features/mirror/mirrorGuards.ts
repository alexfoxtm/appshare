/**
 * Connection and labeling rules for the Mirror route. The native session
 * checks the exact owner at share and teardown admission.
 */

import type { ConnectionState } from "../../../modules/appshare-mirror/src/index.ts";

/**
 * Whether this route may act on the singleton right now: the connection is
 * live (connected or reconnecting) and its Mac is this route's Mac. A
 * confirmation opened for A must never stop or disconnect B.
 */
export function isConnectionActionable(
  connection: ConnectionState | null,
  routeMacId: string,
): boolean {
  if (connection === null) return false;
  if (connection.phase !== "connected" && connection.phase !== "reconnecting") return false;
  return connection.macId === routeMacId;
}

/**
 * Whether the Display opening guard must refuse: a Mac-window share is
 * pending, or this pane cannot hold the smallest card. The guard and the
 * Display button read the same answer, so the button is announced disabled
 * exactly while a press could not open anything.
 */
export function isDisplayOpeningBlocked(
  waitingForWindow: boolean,
  panelReachable: boolean,
): boolean {
  return waitingForWindow || !panelReachable;
}

function identityOf(connection: ConnectionState | null): string | null {
  if (connection === null) return null;
  switch (connection.phase) {
    case "idle":
      return null;
    default:
      return connection.macId;
  }
}

/**
 * Whether a connection event invalidates pending actions: the identity
 * changed, or an actionable connection stopped being actionable. Callers bump
 * their local generation on true so a check captured before the event fails
 * closed instead of acting on the new connection. A brand-new live
 * connection for this route starts clean — nothing could be scoped to it
 * yet — while a foreign Mac always invalidates.
 */
export function shouldInvalidatePending(
  prev: ConnectionState | null,
  next: ConnectionState,
  routeMacId: string,
): boolean {
  const prevId = identityOf(prev);
  const nextId = identityOf(next);
  if (prevId !== nextId) {
    if (prevId === null && nextId === routeMacId && isConnectionActionable(next, routeMacId)) {
      return false;
    }
    return true;
  }
  return isConnectionActionable(prev, routeMacId) && !isConnectionActionable(next, routeMacId);
}
