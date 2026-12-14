// @vitest-environment jsdom

/**
 * The lift while the stage is mounted, through fast keyboard sequences.
 *
 * One Animated.Value lives for the whole mount. A will event retargets it from
 * where it currently is (stop, then start) instead of restarting from the
 * settled target, the did events settle it exactly, a safe-area re-render must
 * neither recreate nor restart it, and unmounting cancels the in-flight
 * animation. A hardware keyboard shows no software keyboard, so it never lifts.
 *
 * A late OPPOSITE did event (a DidHide from an earlier hide arriving while the
 * next show runs) is dropped by the will-target discriminator, while the
 * did-only fallback (no will events at all) still settles in either order.
 * Whether UIKit can actually deliver that late ordering is still unproven; the
 * discriminator only decides what to do when it does.
 */

import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { Animated } from "react-native";
import { afterEach, expect, test, vi } from "vite-plus/test";

type KeyboardEvent = { height: number; duration: number; timestamp: number };

const native = vi.hoisted(() => {
  const clock = { now: 0 };
  const listeners = new Map<string, (event: KeyboardEvent) => void>();
  /** Ordered side effects: "stopAnimation", "start:<target>", "setValue:<v>". */
  const log: string[] = [];
  const values: FakeValue[] = [];
  const animations: FakeAnimation[] = [];
  const viewStyles: unknown[] = [];
  const keyboard = { visible: false, height: 0 };

  class FakeValue {
    current: number;
    animation: FakeAnimation | null = null;

    constructor(initial: number) {
      this.current = initial;
      values.push(this);
    }

    setValue = (value: number) => {
      log.push(`setValue:${value}`);
      // React Native's setValue stops the running animation on that value.
      this.animation?.cancel();
      this.animation = null;
      this.current = value;
    };

    stopAnimation = () => {
      log.push("stopAnimation");
      this.animation?.cancel();
      this.animation = null;
    };
  }

  class FakeAnimation {
    readonly value: FakeValue;
    readonly to: number;
    readonly duration: number;
    from = 0;
    startedAt = 0;
    started = false;
    cancelled = false;
    done = false;
    timer: ReturnType<typeof setTimeout> | null = null;

    constructor(value: FakeValue, config: { toValue: number; duration: number }) {
      this.value = value;
      this.to = config.toValue;
      this.duration = config.duration;
      animations.push(this);
    }

    start() {
      this.started = true;
      // Animated.timing starts from the value's current position.
      this.from = this.value.current;
      this.startedAt = clock.now;
      log.push(`start:${this.to}`);
      this.value.animation = this;
      if (this.duration <= 0) {
        this.value.current = this.to;
        this.done = true;
        return;
      }
      this.timer = setTimeout(() => {
        this.value.current = this.to;
        this.done = true;
        this.timer = null;
      }, this.duration);
    }

    /** The linearly interpolated position at the current fake clock. */
    sample(): number {
      if (!this.started || this.done || this.cancelled) return this.value.current;
      const progress = Math.min(1, Math.max(0, (clock.now - this.startedAt) / this.duration));
      this.value.current = this.from + (this.to - this.from) * progress;
      return this.value.current;
    }

    cancel() {
      this.cancelled = true;
      if (this.timer !== null) clearTimeout(this.timer);
      this.timer = null;
    }
  }

  return {
    clock,
    listeners,
    log,
    values,
    animations,
    viewStyles,
    keyboard,
    FakeValue,
    timing: vi.fn(
      (value: FakeValue, config: { toValue: number; duration: number }) =>
        new FakeAnimation(value, config),
    ),
    reset() {
      clock.now = 0;
      listeners.clear();
      log.length = 0;
      values.length = 0;
      animations.length = 0;
      viewStyles.length = 0;
      keyboard.visible = false;
      keyboard.height = 0;
      this.timing.mockClear();
    },
  };
});

vi.mock("react-native", () => ({
  Animated: {
    Value: native.FakeValue,
    View: ({ style }: { style?: unknown }) => {
      native.viewStyles.push(style);
      return null;
    },
    timing: native.timing,
  },
  Easing: { bezier: () => () => 0 },
}));

vi.mock("react-native-keyboard-controller", () => ({
  KeyboardController: {
    isVisible: () => native.keyboard.visible,
    state: () => ({ height: native.keyboard.height }),
  },
  KeyboardEvents: {
    addListener(event: string, listener: (event: KeyboardEvent) => void) {
      native.listeners.set(event, listener);
      return { remove: () => native.listeners.delete(event) };
    },
  },
}));

import { useMirrorKeyboardLift } from "./useMirrorKeyboardLift";

/** Advance the fake clock and the timers together so samples stay in step. */
function advance(ms: number) {
  native.clock.now += ms;
  vi.advanceTimersByTime(ms);
  // The animated value moves continuously; keep it current between events.
  for (const animation of native.animations) animation.sample();
}

/** Roots still mounted by a case; the shared cleanup unmounts what it finds. */
const mounted: Array<{ root: Root; active: boolean }> = [];

afterEach(async () => {
  // No case leaks a timer, a listener or a mounted rail into the next one.
  for (const entry of mounted.splice(0)) {
    if (entry.active) await act(async () => entry.root.unmount());
  }
  vi.useRealTimers();
  vi.unstubAllGlobals();
  native.reset();
});

async function mountRail(safeBottom = 34) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const entry = { root, active: true };
  mounted.push(entry);
  /** Every value the mounted hook returned, one per render. */
  const lifts: unknown[] = [];

  function Rail({ bottom }: { bottom: number }) {
    const lift = useMirrorKeyboardLift();
    lifts.push(lift);
    return <Animated.View style={{ bottom, transform: [{ translateY: lift }] }} />;
  }

  await act(async () => root.render(<Rail bottom={safeBottom} />));
  return {
    lifts,
    async setSafeAreaBottom(bottom: number) {
      await act(async () => root.render(<Rail bottom={bottom} />));
    },
    async emit(event: string, payload: Partial<KeyboardEvent> = {}) {
      await act(async () =>
        native.listeners.get(event)?.({
          height: 0,
          duration: 0,
          timestamp: native.clock.now,
          ...payload,
        }),
      );
    },
    async unmount() {
      if (!entry.active) return;
      entry.active = false;
      await act(async () => root.unmount());
    },
  };
}

test("a willHide mid-show retargets from the current position without a jump", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(100);
  const midway = native.animations[0]!.sample();
  expect(midway).toBeCloseTo(-120);

  await rail.emit("keyboardWillHide", { height: 300, duration: 250 });
  const hide = native.animations[1]!;
  // The reversal starts where the show actually was, not at 0 or -300.
  expect(hide.from).toBeCloseTo(midway);
  expect(hide.to).toBe(0);
  expect(native.animations[0]!.cancelled).toBe(true);
  expect(native.log).toStrictEqual(["stopAnimation", "start:-300", "stopAnimation", "start:0"]);

  advance(100);
  expect(hide.sample()).toBeGreaterThan(midway);
  advance(150);
  expect(native.values[0]!.current).toBe(0);
});

test("rapid show/hide/show stops each predecessor and settles on the last will target", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(60);
  await rail.emit("keyboardWillHide", { duration: 220 });
  advance(60);
  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });

  expect(native.animations.map((animation) => [animation.to, animation.duration])).toStrictEqual([
    [-300, 250],
    [0, 220],
    [-320, 180],
  ]);
  expect(native.animations.map((animation) => animation.cancelled)).toStrictEqual([
    true,
    true,
    false,
  ]);
  expect(native.log).toStrictEqual([
    "stopAnimation",
    "start:-300",
    "stopAnimation",
    "start:0",
    "stopAnimation",
    "start:-320",
  ]);

  advance(180);
  expect(native.animations[2]!.done).toBe(true);
  expect(native.values[0]!.current).toBe(-320);
});

test("a normal completion settles on the matching did events", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(250);
  expect(native.values[0]!.current).toBe(-300);
  await rail.emit("keyboardDidShow", { height: 300 });
  expect(native.values[0]!.current).toBe(-300);

  await rail.emit("keyboardWillHide", { duration: 250 });
  advance(250);
  expect(native.values[0]!.current).toBe(0);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
});

test("the did-only path settles in both orders without a will event", async () => {
  const rail = await mountRail();

  await rail.emit("keyboardDidShow", { height: 240 });
  expect(native.values[0]!.current).toBe(-240);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);

  // Older Android may deliver didHide before didShow; neither is discarded.
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
  await rail.emit("keyboardDidShow", { height: 260 });
  expect(native.values[0]!.current).toBe(-260);
  expect(native.timing).not.toHaveBeenCalled();
});

test("a late DidHide during a new show is ignored, and a real one still settles", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(60);
  await rail.emit("keyboardWillHide", { duration: 220 });
  advance(60);
  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });
  advance(40);
  const duringNewShow = native.animations[2]!.sample();
  expect(duringNewShow).toBeLessThan(-100);

  // A stale DidHide from the earlier hide arrives while the new show runs.
  // It belongs to the superseded hide, so it must not settle the new show.
  await rail.emit("keyboardDidHide", {});
  expect(native.animations[2]!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(duringNewShow);

  // The new show completes at its own will target.
  advance(140);
  expect(native.animations[2]!.done).toBe(true);
  expect(native.values[0]!.current).toBe(-320);

  // A real didHide for the current show (after its own willHide) settles.
  await rail.emit("keyboardWillHide", { duration: 200 });
  advance(200);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
});

test("a safe-area change during the animation keeps the same value and the same run", async () => {
  vi.useFakeTimers();
  const rail = await mountRail(34);

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(80);
  const inFlight = native.animations[0]!.sample();
  expect(inFlight).toBeLessThan(0);

  // Rotation, a Stage Manager resize or the home indicator changing height.
  await rail.setSafeAreaBottom(0);

  expect(rail.lifts.at(-1)).toBe(rail.lifts[0]);
  expect(native.animations).toHaveLength(1);
  expect(native.animations[0]!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(inFlight);
  const style = native.viewStyles.at(-1) as {
    bottom: number;
    transform: [{ translateY: unknown }];
  };
  expect(style.bottom).toBe(0);
  expect(style.transform[0]!.translateY).toBe(rail.lifts[0]);

  advance(170);
  expect(native.values[0]!.current).toBe(-300);
});

test("unmounting mid-lift cancels the animation and leaves no timer or listener", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(100);
  const animation = native.animations[0]!;
  const atUnmount = animation.sample();
  expect(vi.getTimerCount()).toBe(1);

  await rail.unmount();

  expect(animation.cancelled).toBe(true);
  expect(native.listeners.size).toBe(0);
  expect(vi.getTimerCount()).toBe(0);
  expect(native.log.at(-1)).toBe("stopAnimation");

  // The dead animation never delivers its delayed frame.
  advance(1_000);
  expect(animation.done).toBe(false);
  expect(native.values[0]!.current).toBe(atUnmount);
});

test("a hardware keyboard never lifts: no software keyboard, no animation", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  // Hardware keyboard attached: no will event, no lift.
  expect(native.timing).not.toHaveBeenCalled();
  expect(native.values[0]!.current).toBe(0);

  // An accessory-bar style zero-height show stays at zero.
  await rail.emit("keyboardWillShow", { height: 0, duration: 250 });
  expect(Math.abs(native.animations[0]!.to)).toBe(0);
  advance(250);
  expect(native.values[0]!.current + 0).toBe(0);
});

test("mounting while the keyboard is already up starts settled without animating", async () => {
  native.keyboard.visible = true;
  native.keyboard.height = 280;
  await mountRail();

  expect(native.values[0]!.current).toBe(-280);
  expect(native.timing).not.toHaveBeenCalled();
});
