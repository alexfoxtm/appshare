/**
 * Vectors for the input-mode chip's state: a native snapshot is the only
 * truth painted, one change is in flight at a time, and an answer for a
 * replaced owner, focus, revision or generation changes nothing.
 *
 * Behaviour only: no source-text assertions.
 */

import { describe, expect, test } from "vite-plus/test";

import type { MirrorInputModeSnapshot } from "../../../modules/appshare-mirror/src/index.ts";
import {
  INITIAL_INPUT_MODE_STATE,
  beginInputModeChange,
  failInputModeChange,
  inputModeView,
  nextInputMode,
  retireInputModeChange,
  sameInputModeFence,
  settleInputModeChange,
  type MirrorInputModeFence,
  type MirrorInputModeState,
} from "./mirrorInputMode.ts";

const FENCE: MirrorInputModeFence = {
  owner: "owner-1",
  focus: "focus-1",
  revision: "11111111-1111-4111-8111-111111111111",
  generation: 1,
};

const TOUCHPAD: MirrorInputModeSnapshot = {
  mode: "touchpad",
  requested: "touchpad",
  available: ["directTouch", "touchpad"],
};

const DIRECT_ONLY: MirrorInputModeSnapshot = {
  mode: "directTouch",
  requested: "touchpad",
  available: ["directTouch"],
};

function begin(
  state: MirrorInputModeState,
  overrides: Partial<{
    id: number;
    fence: MirrorInputModeFence;
    requested: "directTouch" | "touchpad";
  }> = {},
): MirrorInputModeState | null {
  return beginInputModeChange({
    state,
    id: 1,
    fence: FENCE,
    requested: "touchpad",
    ...overrides,
  });
}

function settledWith(snapshot: MirrorInputModeSnapshot): MirrorInputModeState {
  const state = begin(INITIAL_INPUT_MODE_STATE);
  if (state === null) throw new Error("begin was refused");
  return settleInputModeChange({ state, id: 1, fence: FENCE, snapshot }).state;
}

describe("fence", () => {
  test("every owner, focus, revision and generation is part of it", () => {
    expect(sameInputModeFence(FENCE, { ...FENCE })).toBe(true);
    expect(sameInputModeFence(FENCE, { ...FENCE, owner: "owner-2" })).toBe(false);
    expect(sameInputModeFence(FENCE, { ...FENCE, focus: "focus-2" })).toBe(false);
    expect(sameInputModeFence(FENCE, { ...FENCE, revision: "r2" })).toBe(false);
    expect(sameInputModeFence(FENCE, { ...FENCE, generation: 2 })).toBe(false);
  });
});

describe("beginInputModeChange", () => {
  test("records the one call in flight with its exact fence", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE);
    expect(state).toEqual({
      settled: null,
      pending: { id: 1, fence: FENCE, requested: "touchpad" },
    });
  });

  test("refuses a second call on the same presentation", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE);
    expect(state).not.toBeNull();
    expect(begin(state!, { id: 2 })).toBeNull();
  });

  test("replaces a leftover from an older presentation", () => {
    const stale = begin(INITIAL_INPUT_MODE_STATE, { fence: { ...FENCE, revision: "old" } });
    const next = begin(stale!, { id: 2 });
    expect(next?.pending).toEqual({ id: 2, fence: FENCE, requested: "touchpad" });
  });
});

describe("settleInputModeChange", () => {
  test("applies the native answer to the exact pending call", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE)!;
    const result = settleInputModeChange({ state, id: 1, fence: FENCE, snapshot: TOUCHPAD });
    expect(result.applied).toBe(true);
    expect(result.state).toEqual({
      settled: { fence: FENCE, snapshot: TOUCHPAD },
      pending: null,
    });
  });

  test("keeps the effective mode native resolved, not the ask", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE)!;
    const result = settleInputModeChange({ state, id: 1, fence: FENCE, snapshot: DIRECT_ONLY });
    expect(result.state.settled?.snapshot).toEqual(DIRECT_ONLY);
    expect(result.state.settled?.snapshot.mode).toBe("directTouch");
  });

  test("ignores an answer from an earlier call on the same presentation", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE, { id: 2 })!;
    const result = settleInputModeChange({ state, id: 1, fence: FENCE, snapshot: TOUCHPAD });
    expect(result.applied).toBe(false);
    expect(result.state).toBe(state);
  });

  test("ignores an answer once the owner, focus, revision or generation changed", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE)!;
    for (const fence of [
      { ...FENCE, owner: "owner-2" },
      { ...FENCE, focus: "focus-2" },
      { ...FENCE, revision: "22222222-2222-4222-8222-222222222222" },
      { ...FENCE, generation: 2 },
    ]) {
      const result = settleInputModeChange({ state, id: 1, fence, snapshot: TOUCHPAD });
      expect(result.applied).toBe(false);
      expect(result.state).toBe(state);
    }
  });

  test("a late answer cannot clear a newer call", () => {
    const first = begin(INITIAL_INPUT_MODE_STATE, { id: 1, fence: { ...FENCE, revision: "r1" } })!;
    const second = begin(first, { id: 2 })!;
    const late = settleInputModeChange({
      state: second,
      id: 1,
      fence: { ...FENCE, revision: "r1" },
      snapshot: TOUCHPAD,
    });
    expect(late.applied).toBe(false);
    expect(late.state.pending?.id).toBe(2);
  });
});

describe("failInputModeChange", () => {
  test("clears only its own pending marker and keeps the last settled mode", () => {
    const ready = settledWith(TOUCHPAD);
    const pending = begin(ready, { id: 2 })!;
    expect(failInputModeChange(pending, 1)).toBe(pending);
    const failed = failInputModeChange(pending, 2);
    expect(failed.pending).toBeNull();
    expect(failed.settled?.snapshot).toEqual(TOUCHPAD);
  });
});

describe("retireInputModeChange", () => {
  test("clears the settled answer and any call in flight", () => {
    const ready = settledWith(TOUCHPAD);
    const pending = begin(ready, { id: 2 });
    if (pending === null) throw new Error("begin was refused");
    expect(retireInputModeChange(ready)).toEqual({ settled: null, pending: null });
    expect(retireInputModeChange(pending)).toEqual({ settled: null, pending: null });
  });

  test("a retired snapshot is never painted, even under its old fence", () => {
    const retired = retireInputModeChange(settledWith(TOUCHPAD));
    expect(
      inputModeView({
        state: retired,
        fence: FENCE,
        native: true,
        granted: true,
      })?.mode,
    ).toBe("directTouch");
  });

  test("leaves the initial state untouched", () => {
    expect(retireInputModeChange(INITIAL_INPUT_MODE_STATE)).toBe(INITIAL_INPUT_MODE_STATE);
  });
});

describe("inputModeView", () => {
  const base = { state: INITIAL_INPUT_MODE_STATE, fence: FENCE, native: true, granted: true };

  test("never exists without the native API, a live grant or a presentation", () => {
    expect(inputModeView({ ...base, native: false })).toBeNull();
    expect(inputModeView({ ...base, granted: false })).toBeNull();
    expect(inputModeView({ ...base, fence: null })).toBeNull();
    expect(inputModeView(base)).not.toBeNull();
  });

  test("starts at Direct Touch with both modes before any answer", () => {
    expect(inputModeView(base)).toEqual({
      mode: "directTouch",
      available: ["directTouch", "touchpad"],
      pending: false,
      canSelect: true,
    });
  });

  test("paints only a snapshot from the current presentation", () => {
    const state = settledWith(TOUCHPAD);
    expect(inputModeView({ ...base, state })?.mode).toBe("touchpad");
    expect(inputModeView({ ...base, state, fence: { ...FENCE, revision: "other" } })).toEqual({
      mode: "directTouch",
      available: ["directTouch", "touchpad"],
      pending: false,
      canSelect: true,
    });
  });

  test("disappears when native says Touchpad is not available", () => {
    expect(inputModeView({ ...base, state: settledWith(DIRECT_ONLY) })).toBeNull();
  });

  test("disables itself while its change is pending", () => {
    const state = begin(INITIAL_INPUT_MODE_STATE)!;
    expect(inputModeView({ ...base, state })).toMatchObject({ pending: true, canSelect: false });
    // A pending call from a replaced presentation does not disable the new one.
    expect(inputModeView({ ...base, state, fence: { ...FENCE, revision: "other" } })).toMatchObject(
      { pending: false, canSelect: true },
    );
  });
});

describe("nextInputMode", () => {
  test("asks for the other mode from what is actually shown", () => {
    expect(nextInputMode("directTouch")).toBe("touchpad");
    expect(nextInputMode("touchpad")).toBe("directTouch");
  });
});
