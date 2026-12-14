/**
 * One accepted keyboard state for the Mirror chrome: layout and lift follow
 * the same decision. Will events set the target; a did settles only the newest
 * pending will of its kind, so a late did from a superseded animation is
 * consumed for both. did-only streams (older Android) still settle.
 */

/** One will event still waiting for its did, oldest first. */
type PendingWill = {
  readonly kind: "show" | "hide";
  /** Delivery order over will events; a local counter, not a native id. */
  readonly seq: number;
};

export type KeyboardTransitionState = {
  /** The accepted settled height: the one layout state. */
  readonly height: number;
  readonly pending: readonly PendingWill[];
  /** Seq of the newest will event, 0 before any. */
  readonly latest: number;
  readonly next: number;
};

export type KeyboardLiftEvent =
  | { readonly type: "willShow"; readonly height: number; readonly duration: number }
  | { readonly type: "willHide"; readonly duration: number }
  | { readonly type: "didShow"; readonly height: number }
  | { readonly type: "didHide" };

/**
 * The accepted height after the event and how the lift must follow it. The
 * caller maps the height onto the drawn offset because it owns the safe area.
 */
export type KeyboardTransitionDecision =
  | { readonly type: "animate"; readonly height: number; readonly duration: number | undefined }
  | { readonly type: "settle"; readonly height: number };

/**
 * A stream that never sends did events would grow the pending list forever.
 * Eight interrupted transitions is far more history than a stale did lags.
 */
const MAX_PENDING = 8;

export function initialKeyboardTransitionState(height: number): KeyboardTransitionState {
  return { height: Math.max(0, height), pending: [], latest: 0, next: 0 };
}

export function reduceKeyboardTransition(
  state: KeyboardTransitionState,
  event: KeyboardLiftEvent,
): {
  readonly state: KeyboardTransitionState;
  readonly decision: KeyboardTransitionDecision | null;
} {
  switch (event.type) {
    case "willShow": {
      const height = Math.max(0, event.height);
      const seq = state.next + 1;
      const pending: PendingWill[] = [...state.pending, { kind: "show", seq }];
      return {
        state: {
          height,
          pending: pending.slice(-MAX_PENDING),
          latest: seq,
          next: seq,
        },
        decision: { type: "animate", height, duration: event.duration },
      };
    }
    case "willHide": {
      const seq = state.next + 1;
      const pending: PendingWill[] = [...state.pending, { kind: "hide", seq }];
      return {
        state: {
          height: 0,
          pending: pending.slice(-MAX_PENDING),
          latest: seq,
          next: seq,
        },
        decision: { type: "animate", height: 0, duration: event.duration },
      };
    }
    case "didShow":
    case "didHide": {
      const kind = event.type === "didShow" ? "show" : "hide";
      const index = state.pending.findIndex((entry) => entry.kind === kind);
      const height = event.type === "didShow" ? Math.max(0, event.height) : 0;
      if (index === -1) {
        // No will of this kind: the did-only fallback (older Android) settles.
        // A duplicated did whose will was already consumed looks the same, and
        // the payload carries no transition identity to tell them apart.
        return { state: { ...state, height }, decision: { type: "settle", height } };
      }
      const entry = state.pending[index]!;
      const pending = state.pending.filter((_, position) => position !== index);
      // Only the newest will may settle: an older match is a late event from
      // a superseded animation and must not move the current one.
      if (entry.seq !== state.latest) return { state: { ...state, pending }, decision: null };
      return { state: { ...state, height, pending }, decision: { type: "settle", height } };
    }
  }
}
