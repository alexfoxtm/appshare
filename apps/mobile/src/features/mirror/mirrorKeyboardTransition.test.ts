/**
 * The transition reducer is the one decision point shared by the layout and
 * the lift: will events accept a target, did events settle only the newest
 * pending will, and everything else is consumed without moving either output.
 */

import { expect, test } from "vite-plus/test";

import {
  initialKeyboardTransitionState,
  reduceKeyboardTransition,
  type KeyboardLiftEvent,
  type KeyboardTransitionDecision,
} from "./mirrorKeyboardTransition";

function run(events: readonly KeyboardLiftEvent[], height = 0) {
  let state = initialKeyboardTransitionState(height);
  const decisions: (KeyboardTransitionDecision | null)[] = [];
  for (const event of events) {
    const result = reduceKeyboardTransition(state, event);
    state = result.state;
    decisions.push(result.decision);
  }
  return { state, decisions };
}

test("a will show accepts the height and keeps the reported duration", () => {
  const { state, decisions } = run([{ type: "willShow", height: 300, duration: 250 }]);
  expect(state.height).toBe(300);
  expect(decisions).toStrictEqual([{ type: "animate", height: 300, duration: 250 }]);
});

test("a negative reported height never inverts the lift", () => {
  expect(initialKeyboardTransitionState(-20).height).toBe(0);
  const { state, decisions } = run([{ type: "willShow", height: -20, duration: 0 }]);
  expect(state.height).toBe(0);
  expect(decisions).toStrictEqual([{ type: "animate", height: 0, duration: 0 }]);
});

test("a will hide clears the accepted height immediately", () => {
  const { state, decisions } = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "willHide", duration: 200 },
  ]);
  expect(state.height).toBe(0);
  expect(decisions.at(-1)).toStrictEqual({ type: "animate", height: 0, duration: 200 });
});

test("a did settles the will it belongs to", () => {
  const show = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "didShow", height: 300 },
  ]);
  expect(show.state.height).toBe(300);
  expect(show.decisions.at(-1)).toStrictEqual({ type: "settle", height: 300 });

  const hide = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "willHide", duration: 200 },
    { type: "didHide" },
  ]);
  expect(hide.state.height).toBe(0);
  expect(hide.decisions.at(-1)).toStrictEqual({ type: "settle", height: 0 });
});

test("a late did hide belonging to a superseded show is consumed for both outputs", () => {
  const { state, decisions } = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "willHide", duration: 220 },
    { type: "willShow", height: 320, duration: 180 },
    { type: "didHide" },
  ]);
  expect(decisions.at(-1)).toBeNull();
  expect(state.height).toBe(320);
});

test("an old did show cannot re-lift during a hide", () => {
  const { state, decisions } = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "willHide", duration: 200 },
    { type: "didShow", height: 300 },
  ]);
  expect(decisions.at(-1)).toBeNull();
  expect(state.height).toBe(0);
});

test("a did matches the oldest pending will of its kind, so an older show is consumed without settling a newer one", () => {
  const { state, decisions } = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "willShow", height: 320, duration: 180 },
    { type: "didShow", height: 300 },
    { type: "didShow", height: 320 },
  ]);
  expect(decisions[2]).toBeNull();
  expect(state.height).toBe(320);
  expect(decisions[3]).toStrictEqual({ type: "settle", height: 320 });
});

test("did-only streams (older Android) settle in both orders", () => {
  const first = run([{ type: "didShow", height: 240 }, { type: "didHide" }]);
  expect(first.decisions).toStrictEqual([
    { type: "settle", height: 240 },
    { type: "settle", height: 0 },
  ]);

  const reverse = run([{ type: "didHide" }, { type: "didShow", height: 260 }]);
  expect(reverse.decisions).toStrictEqual([
    { type: "settle", height: 0 },
    { type: "settle", height: 260 },
  ]);
});

test("a did-only hide after a completed show settles", () => {
  const { state, decisions } = run([
    { type: "willShow", height: 300, duration: 250 },
    { type: "didShow", height: 300 },
    { type: "didHide" },
  ]);
  expect(decisions.at(-1)).toStrictEqual({ type: "settle", height: 0 });
  expect(state.height).toBe(0);
});

test("interrupted transitions never grow the pending list past its bound", () => {
  let state = initialKeyboardTransitionState(0);
  for (let index = 0; index < 12; index += 1) {
    const event: KeyboardLiftEvent =
      index % 2 === 0
        ? { type: "willShow", height: 300, duration: 0 }
        : { type: "willHide", duration: 0 };
    state = reduceKeyboardTransition(state, event).state;
  }
  expect(state.pending).toHaveLength(8);
});
