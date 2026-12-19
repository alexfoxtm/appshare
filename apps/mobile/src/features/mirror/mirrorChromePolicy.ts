/**
 * Pure tuck policy for the Mirror chrome: holds are fail-visible, the last
 * release starts a fresh full wait, and docked, laptop or offscreen chrome
 * never tucks. Holds are owned, so a stale release cannot clear its successor.
 */

export type ChromeHoldKey =
  | "popover"
  | "confirm"
  | "routeConfirm"
  | "disconnecting"
  | "screenReader"
  // The software keyboard is up: the Hide action must stay reachable.
  | "keyboard";

/** The opening or component that owns one hold; a stale owner cannot release another. */
export type ChromeHoldOwner = string | number;

let capsuleHoldCounter = 0;

/** Focus and confirmation holds share an allocator across capsule mounts. */
export function newCapsuleHoldOwner(): number {
  capsuleHoldCounter += 1;
  return capsuleHoldCounter;
}

export type ChromeEnv = {
  /** The route is in front and the chrome is drawable. */
  readonly active: boolean;
  readonly floating: boolean;
  readonly laptop: boolean;
  readonly idleMs: number;
  /**
   * The person opted into the chrome hiding itself after idle. Off by
   * default: the controls stay until Hide controls is chosen.
   */
  readonly tuck: boolean;
};

export type ChromeState = {
  readonly visible: boolean;
  /** When the next auto-tuck is due; null while blocked or already hidden. */
  readonly deadline: number | null;
  /** Live owners per hold key. Same-kind openings stack instead of overwriting. */
  readonly holds: ReadonlyMap<ChromeHoldKey, ReadonlySet<ChromeHoldOwner>>;
};

export type ChromeEvent =
  | {
      readonly type: "hold";
      readonly key: ChromeHoldKey;
      readonly on: boolean;
      /** Defaults to the key, for holds with a single source. */
      readonly owner?: ChromeHoldOwner | undefined;
    }
  | { readonly type: "interact" }
  | { readonly type: "tick" }
  | { readonly type: "env" };

export type ChromeAction = {
  readonly event: ChromeEvent;
  readonly env: ChromeEnv;
  readonly now: number;
};

export const INITIAL_CHROME_STATE: ChromeState = {
  visible: true,
  deadline: null,
  holds: new Map(),
};

/** The chrome may tuck only when the person opted in, the route can draw it and nothing holds it. */
export function autoTuckAllowed(state: ChromeState, env: ChromeEnv): boolean {
  return env.tuck && env.active && env.floating && !env.laptop && state.holds.size === 0;
}

function applyEvent(
  state: ChromeState,
  event: ChromeEvent,
  env: ChromeEnv,
  now: number,
): ChromeState {
  switch (event.type) {
    case "env":
      return autoTuckAllowed(state, env)
        ? { ...state, visible: true, deadline: now + env.idleMs }
        : { ...state, visible: true, deadline: null };
    case "hold": {
      const owner = event.owner ?? event.key;
      const owners = new Set(state.holds.get(event.key));
      if (event.on) {
        if (owners.has(owner)) return state;
        owners.add(owner);
      } else if (!owners.delete(owner)) {
        // A stale release must not clear its successor's hold or arm a wait
        // while that successor still needs the controls.
        return state;
      }
      const holds = new Map(state.holds);
      if (owners.size === 0) holds.delete(event.key);
      else holds.set(event.key, owners);
      return {
        ...state,
        holds,
        visible: true,
        deadline: holds.size === 0 && env.tuck ? now + env.idleMs : null,
      };
    }
    case "interact":
      return {
        ...state,
        visible: true,
        deadline: autoTuckAllowed(state, env) ? now + env.idleMs : null,
      };
    case "tick":
      if (state.deadline === null || !autoTuckAllowed(state, env)) return state;
      if (now < state.deadline) {
        // A timer that fired early must re-arm for the rest, not lose the
        // tuck: a new object re-runs the scheduling effect.
        return { ...state };
      }
      return { ...state, visible: false, deadline: null };
  }
}

/**
 * One step of the tuck policy. `now` is injected so the rules stay pure and
 * testable without timers.
 */
export function reduceChrome(
  state: ChromeState,
  event: ChromeEvent,
  env: ChromeEnv,
  now: number,
): ChromeState {
  const next = applyEvent(state, event, env, now);
  if (env.active && env.floating && !env.laptop) return next;
  // Fail visible: docked, laptop and offscreen chrome never disappear, even if
  // a hold was left set or a deadline survived a mode change.
  if (next.visible && next.deadline === null) return next;
  return { ...next, visible: true, deadline: null };
}

export function chromeReducer(state: ChromeState, action: ChromeAction): ChromeState {
  return reduceChrome(state, action.event, action.env, action.now);
}
