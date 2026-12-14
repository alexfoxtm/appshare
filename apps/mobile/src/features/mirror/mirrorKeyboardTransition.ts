/**
 * One accepted keyboard state for the Mirror chrome.
 *
 * The layout and the animated lift must agree on which native keyboard events
 * count; two independent subscriptions can disagree (the lift discards a late
 * didHide while the layout already rebuilt for it). This reducer is the single
 * decision point: every will/did event either updates the accepted height (and
 * the lift) or is discarded for both.
 *
 * Standard signals only, no invented transition id: will events are the
 * target, did events may only settle the will they belong to. A did matches
 * the oldest pending will of its kind; it settles only when that will is the
 * newest one seen. Anything else is a late event from a superseded animation
 * and is consumed without touching the accepted state.
 *
 * Deliberate limit: a duplicated did whose own will was already consumed
 * cannot be told apart from a did-only event (older Android sends hides
 * without willHide), so it settles as did-only. The native payload carries no
 * transition identity to separate them.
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

export type KeyboardTransitionDecision =
  | { readonly type: "animate"; readonly toValue: number; readonly duration: number | undefined }
  | { readonly type: "settle"; readonly toValue: number };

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
): { readonly state: KeyboardTransitionState; readonly decision: KeyboardTransitionDecision | null } {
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
        decision: { type: "animate", toValue: -height, duration: event.duration },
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
        decision: { type: "animate", toValue: 0, duration: event.duration },
      };
    }
    case "didShow":
    case "didHide": {
      const kind = event.type === "didShow" ? "show" : "hide";
      const index = state.pending.findIndex((entry) => entry.kind === kind);
      const height = event.type === "didShow" ? Math.max(0, event.height) : 0;
      const toValue = event.type === "didShow" ? -height : 0;
      if (index === -1) {
        // No will of this kind: the did-only fallback (older Android) settles.
        return { state: { ...state, height }, decision: { type: "settle", toValue } };
      }
      const entry = state.pending[index]!;
      const pending = state.pending.filter((_, position) => position !== index);
      // Only the newest will may settle: an older match is a late event from
      // a superseded animation and must not move the current one.
      if (entry.seq !== state.latest) return { state: { ...state, pending }, decision: null };
      return { state: { ...state, height, pending }, decision: { type: "settle", toValue } };
    }
  }
}
