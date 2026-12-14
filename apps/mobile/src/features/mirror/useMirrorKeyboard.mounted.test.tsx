/**
 * The accepted keyboard state while the stage is mounted, through fast
 * sequences: one stream feeds the settled layout height and the drawn lift,
 * a did settles only the newest will, safe-area re-renders keep the run, and
 * unmounting cancels it.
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

import { useMirrorKeyboard } from "./useMirrorKeyboard";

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

async function mountRail(safeBottom = 0) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const entry = { root, active: true };
  mounted.push(entry);
  /** The layout height and the lift value on every render. */
  const heights: number[] = [];
  const lifts: unknown[] = [];
  /** The lifted reservation the stage crops with, on every render. */
  const reserved: number[] = [];
  let renders = 0;

  function Rail({ bottom }: { bottom: number }) {
    const { height, lift, reservedHeight } = useMirrorKeyboard(bottom);
    renders += 1;
    heights.push(height);
    lifts.push(lift);
    reserved.push(reservedHeight);
    return <Animated.View style={{ bottom, height, transform: [{ translateY: lift }] }} />;
  }

  await act(async () => root.render(<Rail bottom={safeBottom} />));
  return {
    heights,
    lifts,
    reserved,
    renders: () => renders,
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

test("will-only streams drive layout and lift in both directions, retargeting from the current position", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  expect(rail.heights.at(-1)).toBe(300);
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: -300,
    duration: 250,
    easing: expect.anything(),
    useNativeDriver: true,
  });

  advance(100);
  const midway = native.animations[0]!.sample();
  expect(midway).toBeCloseTo(-120);

  // iOS will-only reversal: retarget from where the show actually is.
  await rail.emit("keyboardWillHide", { duration: 0 });
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: 0,
    duration: 0,
    easing: expect.anything(),
    useNativeDriver: true,
  });
  const hide = native.animations[1]!;
  expect(hide.from).toBeCloseTo(midway);
  expect(native.log).toStrictEqual(["stopAnimation", "start:-300", "stopAnimation", "start:0"]);

  advance(100);
  expect(hide.sample()).toBeGreaterThan(midway);

  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });
  expect(rail.heights.at(-1)).toBe(320);
  expect(native.animations[2]!.to).toBe(-320);
});

test("a downward resize keeps the old reservation until its did settles", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 336, duration: 250 });
  await rail.emit("keyboardDidShow", { height: 336 });
  expect(rail.reserved.at(-1)).toBe(336);

  // Emoji -> text is still a show, but shorter: the lift animates down from
  // -336 while the picture must keep its old reservation, or the rail paints
  // over it for the animation's length.
  await rail.emit("keyboardWillShow", { height: 292, duration: 250 });
  expect(rail.heights.at(-1)).toBe(292);
  expect(rail.reserved.at(-1)).toBe(336);
  expect(native.timing).toHaveBeenLastCalledWith(
    expect.anything(),
    expect.objectContaining({ toValue: -292 }),
  );

  // The matching did settles the reservation to the new height.
  await rail.emit("keyboardDidShow", { height: 292 });
  expect(rail.reserved.at(-1)).toBe(292);

  // A hide keeps it until didHide.
  await rail.emit("keyboardWillHide", { duration: 200 });
  expect(rail.reserved.at(-1)).toBe(292);
  await rail.emit("keyboardDidHide", {});
  expect(rail.reserved.at(-1)).toBe(0);
});

test("did-only streams settle layout and lift in both orders without animating", async () => {
  const rail = await mountRail();

  await rail.emit("keyboardDidShow", { height: 240 });
  expect(rail.heights.at(-1)).toBe(240);
  expect(native.values[0]!.current).toBe(-240);
  await rail.emit("keyboardDidHide", {});
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.values[0]!.current).toBe(0);

  // Older Android may deliver didHide before didShow; neither is discarded.
  await rail.emit("keyboardDidHide", {});
  expect(rail.heights.at(-1)).toBe(0);
  await rail.emit("keyboardDidShow", { height: 260 });
  expect(rail.heights.at(-1)).toBe(260);
  expect(native.values[0]!.current).toBe(-260);
  expect(native.timing).not.toHaveBeenCalled();
});

test("a late didHide does not settle a newer show that is still animating", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  // willShow A -> willHide B -> willShow C; didHide(B) arrives mid-show.
  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(60);
  await rail.emit("keyboardWillHide", { duration: 220 });
  advance(60);
  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });
  advance(40);
  const duringNewShow = native.animations[2]!.sample();
  expect(rail.heights.at(-1)).toBe(320);

  const renders = rail.renders();
  await rail.emit("keyboardDidHide", {});
  // Neither the lift nor the layout moved: no setValue, no re-render.
  expect(native.animations[2]!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(duringNewShow);
  expect(rail.heights.at(-1)).toBe(320);
  expect(rail.renders()).toBe(renders);
});

test("a late didHide after the newer show's didShow is still ignored", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  // Show A completes, then a hide B is superseded by show C.
  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  await rail.emit("keyboardDidShow", { height: 300 });
  await rail.emit("keyboardWillHide", { duration: 200 });
  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });
  await rail.emit("keyboardDidShow", { height: 320 });
  expect(rail.heights.at(-1)).toBe(320);

  const renders = rail.renders();
  await rail.emit("keyboardDidHide", {});
  expect(rail.heights.at(-1)).toBe(320);
  expect(rail.renders()).toBe(renders);
  expect(native.values[0]!.current).toBe(-320);
});

test("an old didShow does not re-lift during a hide", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  await rail.emit("keyboardWillHide", { duration: 200 });
  await rail.emit("keyboardDidShow", { height: 300 });
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.values[0]!.current).toBe(0);
});

test("the matching did events still settle layout and lift", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  await rail.emit("keyboardDidShow", { height: 300 });
  expect(rail.heights.at(-1)).toBe(300);
  expect(native.values[0]!.current).toBe(-300);

  await rail.emit("keyboardWillHide", { duration: 200 });
  await rail.emit("keyboardDidHide", {});
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.values[0]!.current).toBe(0);
});

test("a did-only hide after a completed show settles", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  await rail.emit("keyboardDidShow", { height: 300 });
  // No willHide: the platform reports only the hide's did.
  await rail.emit("keyboardDidHide", {});
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.values[0]!.current).toBe(0);
});

test("a safe-area change during the animation keeps the same value and the same run", async () => {
  vi.useFakeTimers();
  const rail = await mountRail(34);

  // The capsule already sits above the home indicator: lift the height past
  // the safe inset, not the whole keyboard.
  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: -266,
    duration: 250,
    easing: expect.anything(),
    useNativeDriver: true,
  });
  advance(80);
  const inFlight = native.animations[0]!.sample();
  expect(inFlight).toBeLessThan(0);

  // Rotation, a Stage Manager resize or the home indicator changing height.
  await rail.setSafeAreaBottom(0);

  expect(rail.lifts.at(-1)).toBe(rail.lifts[0]);
  expect(rail.heights.at(-1)).toBe(300);
  expect(native.animations).toHaveLength(1);
  expect(native.animations[0]!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(inFlight);
  const style = native.viewStyles.at(-1) as {
    bottom: number;
    height: number;
    transform: [{ translateY: unknown }];
  };
  expect(style.bottom).toBe(0);
  expect(style.height).toBe(300);
  expect(style.transform[0]!.translateY).toBe(rail.lifts[0]);

  advance(170);
  expect(native.values[0]!.current).toBe(-266);

  // The next event reads the new inset: a zero safe area lifts the full height.
  await rail.emit("keyboardWillShow", { height: 300, duration: 0 });
  expect(native.animations.at(-1)!.to).toBe(-300);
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

test("twenty mount and unmount cycles leave no listener, timer or running animation", async () => {
  for (let cycle = 0; cycle < 20; cycle++) {
    vi.useFakeTimers();
    native.reset();
    const rail = await mountRail();
    expect(native.listeners.size).toBe(4);
    await rail.emit("keyboardWillShow", { height: 300 + cycle, duration: 250 });
    advance(100);
    // The lift is mid-flight when the stage goes away.
    expect(native.animations.at(-1)!.done).toBe(false);
    await rail.unmount();
    // Every subscription detached, the animation stopped and its timer gone.
    expect(native.listeners.size).toBe(0);
    expect(native.animations.at(-1)!.cancelled).toBe(true);
    expect(vi.getTimerCount()).toBe(0);
    vi.useRealTimers();
  }
});

test("a hardware keyboard never lifts: no software keyboard, no animation", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  // Hardware keyboard attached: no will event, no lift.
  expect(native.timing).not.toHaveBeenCalled();
  expect(rail.heights.at(-1)).toBe(0);
  expect(native.values[0]!.current).toBe(0);

  // An accessory-bar style zero-height show stays at zero.
  await rail.emit("keyboardWillShow", { height: 0, duration: 250 });
  expect(Math.abs(native.animations[0]!.to)).toBe(0);
  advance(250);
  expect(native.values[0]!.current + 0).toBe(0);
  expect(rail.heights.at(-1)).toBe(0);
});

test("mounting while the keyboard is already up starts settled without animating", async () => {
  native.keyboard.visible = true;
  native.keyboard.height = 280;
  const rail = await mountRail();

  expect(rail.heights.at(-1)).toBe(280);
  expect(native.values[0]!.current).toBe(-280);
  expect(native.timing).not.toHaveBeenCalled();
});

// iPad keyboard shapes: floating, split, hardware accessory bar and Stage
// Manager resizes exist only on device. These fix the lift arithmetic for
// them; the device still owns whether the shape and its events are real.

test("a floating keyboard drag re-reports one height: the lift never accumulates and a resize retargets from it", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();

  await rail.emit("keyboardWillShow", { height: 260, duration: 220 });
  advance(220);
  await rail.emit("keyboardDidShow", { height: 260 });
  expect(native.values[0]!.current).toBe(-260);

  // Dragging the floating keyboard does not change its height. Even when the
  // platform re-reports the frame, the lift stays at exactly one height.
  const timings = native.timing.mock.calls.length;
  await rail.emit("keyboardDidShow", { height: 260 });
  expect(native.timing).toHaveBeenCalledTimes(timings);
  await rail.emit("keyboardWillShow", { height: 260, duration: 220 });
  expect(native.animations.at(-1)!.from).toBe(-260);
  expect(native.animations.at(-1)!.to).toBe(-260);
  advance(220);
  await rail.emit("keyboardDidShow", { height: 260 });
  expect(native.values[0]!.current).toBe(-260);

  // Pinching the floating keyboard taller retargets from where it is.
  await rail.emit("keyboardWillShow", { height: 320, duration: 180 });
  expect(native.animations.at(-1)!.from).toBe(-260);
  advance(90);
  const midway = native.animations.at(-1)!.sample();
  expect(midway).toBeGreaterThan(-320);
  expect(midway).toBeLessThan(-260);
  await rail.emit("keyboardDidShow", { height: 320 });
  expect(native.values[0]!.current).toBe(-320);
  expect(rail.heights.at(-1)).toBe(320);

  await rail.emit("keyboardWillHide", { duration: 0 });
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
  expect(rail.heights.at(-1)).toBe(0);
  // Exact or absent, never stuck: every animation ended or was superseded.
  expect(native.animations.every((animation) => animation.done || animation.cancelled)).toBe(true);
});

test("a split keyboard geometry change and a rotation each retarget the lift, and the hide completes through a safe-area change", async () => {
  vi.useFakeTimers();
  const rail = await mountRail(34);

  await rail.emit("keyboardWillShow", { height: 336, duration: 250 });
  advance(250);
  await rail.emit("keyboardDidShow", { height: 336 });
  // The lift is the keyboard height past the 34 pt safe inset.
  expect(native.values[0]!.current).toBe(-302);

  // Splitting raises the keyboard top: the new will retargets from -302.
  await rail.emit("keyboardWillShow", { height: 420, duration: 250 });
  expect(native.animations.at(-1)!.from).toBe(-302);
  expect(native.animations.at(-1)!.to).toBe(-386);
  await rail.emit("keyboardDidShow", { height: 420 });
  expect(native.values[0]!.current).toBe(-386);
  expect(rail.heights.at(-1)).toBe(420);

  // Rotation changes the window and the safe area before the next frame.
  await rail.setSafeAreaBottom(0);
  expect(native.values[0]!.current).toBe(-386);
  await rail.emit("keyboardWillShow", { height: 360, duration: 250 });
  expect(native.animations.at(-1)!.from).toBe(-386);
  advance(250);
  await rail.emit("keyboardDidShow", { height: 360 });
  expect(native.values[0]!.current).toBe(-360);

  // Hiding while the safe area changes again keeps one run that ends at zero.
  await rail.emit("keyboardWillHide", { duration: 250 });
  advance(100);
  const inFlight = native.animations.at(-1)!.sample();
  expect(inFlight).toBeGreaterThan(-360);
  expect(inFlight).toBeLessThan(0);
  await rail.setSafeAreaBottom(34);
  expect(native.animations.at(-1)!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(inFlight);
  advance(150);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
  expect(rail.heights.at(-1)).toBe(0);
  // Exact or absent, never stuck: every animation ended or was superseded.
  expect(native.animations.every((animation) => animation.done || animation.cancelled)).toBe(true);
});

test("a hardware accessory bar with a nonzero height lifts by exactly its height, and the forced software keyboard replaces it", async () => {
  vi.useFakeTimers();
  const rail = await mountRail();
  expect(native.timing).not.toHaveBeenCalled();

  // Hardware keyboard attached: only the shortcut bar reports a frame.
  await rail.emit("keyboardWillShow", { height: 44, duration: 250 });
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: -44,
    duration: 250,
    easing: expect.anything(),
    useNativeDriver: true,
  });
  advance(250);
  await rail.emit("keyboardDidShow", { height: 44 });
  expect(native.values[0]!.current).toBe(-44);
  expect(rail.heights.at(-1)).toBe(44);

  // "Show on-screen keyboard": the software height replaces the bar's.
  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  expect(native.animations.at(-1)!.from).toBe(-44);
  expect(native.animations.at(-1)!.to).toBe(-300);
  advance(250);
  await rail.emit("keyboardDidShow", { height: 300 });
  expect(native.values[0]!.current).toBe(-300);

  await rail.emit("keyboardWillHide", { duration: 250 });
  advance(250);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
  expect(rail.heights.at(-1)).toBe(0);
  // Exact or absent, never stuck: every animation ended or was superseded.
  expect(native.animations.every((animation) => animation.done || animation.cancelled)).toBe(true);
});

test("a Stage Manager resize while the keyboard is up changes only what the platform re-reports", async () => {
  vi.useFakeTimers();
  const rail = await mountRail(34);

  await rail.emit("keyboardWillShow", { height: 300, duration: 250 });
  advance(250);
  await rail.emit("keyboardDidShow", { height: 300 });

  // The window shrinks: a new safe inset and a taller keyboard in window space.
  await rail.setSafeAreaBottom(0);
  await rail.emit("keyboardWillShow", { height: 340, duration: 250 });
  // The first lift was 300 past the 34 pt inset.
  expect(native.animations.at(-1)!.from).toBe(-266);
  expect(native.animations.at(-1)!.to).toBe(-340);
  advance(100);
  const inFlight = native.animations.at(-1)!.sample();
  // A second geometry change mid-animation keeps the same value and the same run.
  await rail.setSafeAreaBottom(20);
  expect(native.animations.at(-1)!.cancelled).toBe(false);
  expect(native.values[0]!.current).toBe(inFlight);
  advance(150);
  await rail.emit("keyboardDidShow", { height: 340 });
  // The 20 pt inset set mid-animation is read when the did settles.
  expect(native.values[0]!.current).toBe(-320);

  // Moving the window without a keyboard event does not move the lift.
  const timings = native.timing.mock.calls.length;
  await rail.setSafeAreaBottom(34);
  expect(native.timing).toHaveBeenCalledTimes(timings);
  expect(native.values[0]!.current).toBe(-320);
  expect(rail.heights.at(-1)).toBe(340);

  await rail.emit("keyboardWillHide", { duration: 250 });
  advance(250);
  await rail.emit("keyboardDidHide", {});
  expect(native.values[0]!.current).toBe(0);
  // Exact or absent, never stuck: every animation ended or was superseded.
  expect(native.animations.every((animation) => animation.done || animation.cancelled)).toBe(true);
});
