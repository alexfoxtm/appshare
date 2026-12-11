/**
 * Pure ownership and labeling rules for the Mirror route (round 2/3).
 *
 * The `AppShareMirror` module is a live singleton with no native-side
 * generation ownership: this JS layer cannot make check-then-act atomic.
 * What it can do — and what these predicates enforce — is fail closed:
 * never start, switch, stop or disconnect a connection the route does not
 * currently own, and never announce a guess instead of the confirmed state.
 * True atomicity stays an integration dependency on the native side.
 */

import type {
  ConnectionState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";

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
    if (
      prevId === null &&
      nextId === routeMacId &&
      isConnectionActionable(next, routeMacId)
    ) {
      return false;
    }
    return true;
  }
  return isConnectionActionable(prev, routeMacId) && !isConnectionActionable(next, routeMacId);
}

function displayNameFromSources(sources: Sources): string {
  const current = sources.screen.displays.find((d) => d.id === sources.screen.currentDisplayId);
  if (current) return current.name;
  if (sources.screen.displays[0]) return sources.screen.displays[0].name;
  return "Display";
}

/**
 * The label for the confirmed share target — derived from the share state
 * the module reports after the action, never from the row that was tapped.
 */
export function describeShareTarget(share: ShareState | null, sources: Sources): string {
  if (share?.phase === "sharing") {
    return share.target === "window"
      ? `${share.app} — ${share.title}`
      : displayNameFromSources(sources);
  }
  if (share?.phase === "starting") {
    return share.target === "window" ? "Window" : displayNameFromSources(sources);
  }
  return "Mac screen";
}

/** The name on the Display button: the active window's app, else the display. */
export function describeDisplayButton(share: ShareState | null, sources: Sources): string {
  if (share?.phase === "sharing" && share.target === "window") return share.app;
  return displayNameFromSources(sources);
}
