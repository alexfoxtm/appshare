/**
 * The hold that drives the Terminal and Mirror key rows repeats on a timer, so
 * these rows pin its timing rules: the delay before the first repeat, one
 * repeat in flight at a time, and every way the loop ends (release, refusal,
 * throw, or `isStillWanted` turning false) with no timer left behind.
 */

import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

import { startKeyHoldRepeat, type KeyHoldOutcome } from "./keyHoldRepeat";

// The hook reads AppState; the loop under test never touches it.
vi.mock("react-native", () => ({
  AppState: { addEventListener: () => ({ remove: () => {} }) },
}));

beforeEach(() => {
  vi.useFakeTimers();
});

afterEach(() => {
  vi.useRealTimers();
});

it("waits out the delay before the first repeat, then repeats on the interval", async () => {
  const onRepeat = vi.fn(() => "continue" as const);
  const hold = startKeyHoldRepeat({ onRepeat });

  await vi.advanceTimersByTimeAsync(399);
  expect(onRepeat).not.toHaveBeenCalled();

  await vi.advanceTimersByTimeAsync(1);
  expect(onRepeat).toHaveBeenCalledTimes(1);

  await vi.advanceTimersByTimeAsync(82);
  expect(onRepeat).toHaveBeenCalledTimes(1);

  await vi.advanceTimersByTimeAsync(1);
  expect(onRepeat).toHaveBeenCalledTimes(2);

  await vi.advanceTimersByTimeAsync(83);
  expect(onRepeat).toHaveBeenCalledTimes(3);

  hold.stop();
});

it("stretches the cadence for a slow repeat and never overlaps", async () => {
  const settles: Array<() => void> = [];
  let inFlight = 0;
  let mostInFlight = 0;
  const onRepeat = vi.fn(() => {
    inFlight += 1;
    mostInFlight = Math.max(mostInFlight, inFlight);
    return new Promise<"continue">((resolve) => {
      settles.push(() => {
        inFlight -= 1;
        resolve("continue");
      });
    });
  });

  startKeyHoldRepeat({ onRepeat, delayMs: 100, intervalMs: 50 });

  await vi.advanceTimersByTimeAsync(100);
  expect(onRepeat).toHaveBeenCalledTimes(1);

  // The first repeat is still running: no second one starts, however long it takes.
  await vi.advanceTimersByTimeAsync(500);
  expect(onRepeat).toHaveBeenCalledTimes(1);

  settles.shift()?.();
  await vi.advanceTimersByTimeAsync(49);
  expect(onRepeat).toHaveBeenCalledTimes(1);
  await vi.advanceTimersByTimeAsync(1);
  expect(onRepeat).toHaveBeenCalledTimes(2);

  settles.shift()?.();
  await vi.advanceTimersByTimeAsync(50);
  expect(onRepeat).toHaveBeenCalledTimes(3);
  expect(mostInFlight).toBe(1);

  settles.shift()?.();
});

it("stop aborts the signal, ends the loop, and resumes a pending interval wait", async () => {
  const onRepeat = vi.fn(() => "continue" as const);
  const onEnd = vi.fn();
  const hold = startKeyHoldRepeat({ onRepeat, onEnd, delayMs: 100, intervalMs: 1_000 });

  await vi.advanceTimersByTimeAsync(100);
  expect(onRepeat).toHaveBeenCalledTimes(1);
  expect(vi.getTimerCount()).toBe(1);

  hold.stop();
  expect(hold.signal.aborted).toBe(true);
  expect(vi.getTimerCount()).toBe(0);
  expect(onEnd).not.toHaveBeenCalled();

  await vi.advanceTimersByTimeAsync(10_000);
  expect(onRepeat).toHaveBeenCalledTimes(1);
});

it("ends the loop with one onEnd for a refused or thrown repeat, and none on stop", async () => {
  const runToRefusal = async (onRepeat: () => KeyHoldOutcome) => {
    const onEnd = vi.fn();
    startKeyHoldRepeat({ onRepeat, onEnd, delayMs: 10, intervalMs: 10 });
    await vi.advanceTimersByTimeAsync(10);
    expect(onEnd).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(100);
    expect(onEnd).toHaveBeenCalledTimes(1);
  };

  await runToRefusal(() => "stop");
  await runToRefusal(() => {
    throw new Error("refused");
  });

  const onEnd = vi.fn();
  const hold = startKeyHoldRepeat({
    onRepeat: () => "continue",
    onEnd,
    delayMs: 10,
    intervalMs: 10,
  });
  await vi.advanceTimersByTimeAsync(10);
  hold.stop();
  await vi.advanceTimersByTimeAsync(100);
  expect(onEnd).not.toHaveBeenCalled();
});

it("ends the hold like a release when isStillWanted turns false", async () => {
  let wanted = true;
  const onEnd = vi.fn();
  const onRepeat = vi.fn(() => {
    wanted = false;
    return "continue" as const;
  });
  const hold = startKeyHoldRepeat({
    onRepeat,
    isStillWanted: () => wanted,
    onEnd,
    delayMs: 10,
    intervalMs: 20,
  });

  await vi.advanceTimersByTimeAsync(10);
  expect(onRepeat).toHaveBeenCalledTimes(1);
  expect(hold.signal.aborted).toBe(false);

  await vi.advanceTimersByTimeAsync(19);
  expect(onEnd).not.toHaveBeenCalled();

  await vi.advanceTimersByTimeAsync(1);
  expect(onEnd).toHaveBeenCalledTimes(1);
  expect(hold.signal.aborted).toBe(true);
  expect(vi.getTimerCount()).toBe(0);

  await vi.advanceTimersByTimeAsync(100);
  expect(onRepeat).toHaveBeenCalledTimes(1);
});
