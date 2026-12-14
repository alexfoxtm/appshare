/**
 * The input-mode selector's state, fenced to one control presentation.
 *
 * Native exposes no read call: JS paints only the answer to
 * `setRouteInputMode`, and only while its owner, focus, revision and
 * generation are still the ones on screen.
 */

import type {
  MirrorInputMode,
  MirrorInputModeSnapshot,
} from "../../../modules/appshare-mirror/src/index.ts";

/**
 * The four values that identify one control presentation. A change in any of
 * them retires the pending call: its snapshot may describe a grant or a
 * session that no longer exists.
 */
export type MirrorInputModeFence = {
  readonly owner: string;
  readonly focus: string;
  readonly revision: string;
  readonly generation: number;
};

export type MirrorInputModeSettled = {
  readonly fence: MirrorInputModeFence;
  readonly snapshot: MirrorInputModeSnapshot;
};

export type MirrorInputModePending = {
  readonly id: number;
  readonly fence: MirrorInputModeFence;
  readonly requested: MirrorInputMode;
};

export type MirrorInputModeState = {
  readonly settled: MirrorInputModeSettled | null;
  readonly pending: MirrorInputModePending | null;
};

export const INITIAL_INPUT_MODE_STATE: MirrorInputModeState = Object.freeze({
  settled: null,
  pending: null,
});

export function sameInputModeFence(a: MirrorInputModeFence, b: MirrorInputModeFence): boolean {
  return (
    a.owner === b.owner &&
    a.focus === b.focus &&
    a.revision === b.revision &&
    a.generation === b.generation
  );
}

/**
 * Start one change. Refused while a change for the same presentation is in
 * flight; a leftover from an older presentation is already ignored by the view
 * and may be replaced.
 */
export function beginInputModeChange(input: {
  readonly state: MirrorInputModeState;
  readonly id: number;
  readonly fence: MirrorInputModeFence;
  readonly requested: MirrorInputMode;
}): MirrorInputModeState | null {
  const pending = input.state.pending;
  if (pending !== null && sameInputModeFence(pending.fence, input.fence)) return null;
  return {
    settled: input.state.settled,
    pending: { id: input.id, fence: input.fence, requested: input.requested },
  };
}

/**
 * Apply a native answer only when it belongs to the exact call still pending.
 * An answer for a replaced presentation, or for an earlier call on the same
 * one, is stale and changes nothing.
 */
export function settleInputModeChange(input: {
  readonly state: MirrorInputModeState;
  readonly id: number;
  readonly fence: MirrorInputModeFence;
  readonly snapshot: MirrorInputModeSnapshot;
}): { readonly state: MirrorInputModeState; readonly applied: boolean } {
  const pending = input.state.pending;
  if (
    pending === null ||
    pending.id !== input.id ||
    !sameInputModeFence(pending.fence, input.fence)
  ) {
    return { state: input.state, applied: false };
  }
  return {
    state: {
      settled: { fence: input.fence, snapshot: input.snapshot },
      pending: null,
    },
    applied: true,
  };
}

/** A rejected call clears only its own pending marker. */
export function failInputModeChange(state: MirrorInputModeState, id: number): MirrorInputModeState {
  return state.pending !== null && state.pending.id === id ? { ...state, pending: null } : state;
}

/**
 * A retired presentation keeps neither its last answer nor its in-flight call.
 * Clearing the snapshot, not only fencing it, means no later presentation can
 * read an older one even if its fence matched.
 */
export function retireInputModeChange(state: MirrorInputModeState): MirrorInputModeState {
  return state.settled === null && state.pending === null ? state : INITIAL_INPUT_MODE_STATE;
}

/** The one chip's face and whether it may act. */
export type MirrorInputModeView = {
  /** Effective mode from the last native snapshot, never an optimistic ask. */
  readonly mode: MirrorInputMode;
  readonly available: readonly MirrorInputMode[];
  readonly pending: boolean;
  readonly canSelect: boolean;
};

/**
 * What the chip shows, or null when it must not exist: no native capability,
 * no live grant that admits Touchpad, or no presentation to bind a call to.
 * `granted` is the live control consent for a full-display picture; it never
 * asks the Mac for control.
 */
export function inputModeView(input: {
  readonly state: MirrorInputModeState;
  readonly fence: MirrorInputModeFence | null;
  /** This build implements `setRouteInputMode`. */
  readonly native: boolean;
  /** The live grant admits a relative pointer (armed full display). */
  readonly granted: boolean;
}): MirrorInputModeView | null {
  if (!input.native || !input.granted || input.fence === null) return null;
  const fence = input.fence;
  const settled =
    input.state.settled !== null && sameInputModeFence(input.state.settled.fence, fence)
      ? input.state.settled.snapshot
      : null;
  // Before the first answer, the grant itself proves both modes: native offers
  // Touchpad exactly while an armed full-display grant is held.
  const available = settled?.available ?? (["directTouch", "touchpad"] as const);
  if (!available.includes("touchpad")) return null;
  const pending =
    input.state.pending !== null && sameInputModeFence(input.state.pending.fence, fence);
  return {
    mode: settled?.mode ?? "directTouch",
    available,
    pending,
    canSelect: !pending,
  };
}

/** The mode a press asks for: the other one from what is actually shown. */
export function nextInputMode(mode: MirrorInputMode): MirrorInputMode {
  return mode === "touchpad" ? "directTouch" : "touchpad";
}
