// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const native = vi.hoisted(() => {
  const listeners = new Map<string, (enabled: boolean) => void>();
  const remove = vi.fn((event: string) => listeners.delete(event));
  return {
    listeners,
    remove,
    accessibility: {
      isReduceMotionEnabled: vi.fn<() => Promise<boolean>>(),
      addEventListener(event: string, listener: (enabled: boolean) => void) {
        listeners.set(event, listener);
        return { remove: () => remove(event) };
      },
    },
  };
});

vi.mock("react-native", () => ({ AccessibilityInfo: native.accessibility }));

import { useReduceMotion, zoomAnimated } from "./mirrorReduceMotion.ts";

function Probe() {
  const reduceMotion = useReduceMotion();
  return (
    <div
      data-preference={reduceMotion === null ? "unknown" : String(reduceMotion)}
      data-animated={String(zoomAnimated(reduceMotion))}
    />
  );
}

function setup() {
  native.listeners.clear();
  native.remove.mockClear();
  native.accessibility.isReduceMotionEnabled.mockReset();
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount() {
      await act(async () => root.render(<Probe />));
      return {
        preference: () => container.firstElementChild?.getAttribute("data-preference"),
        animated: () => container.firstElementChild?.getAttribute("data-animated"),
      };
    },
    emit(enabled: boolean) {
      const listener = native.listeners.get("reduceMotionChanged");
      if (!listener) throw new Error("Missing reduceMotionChanged listener");
      act(() => listener(enabled));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

test("only a known reduce-motion-off preference animates", () => {
  expect(zoomAnimated(true)).toBe(false);
  expect(zoomAnimated(false)).toBe(true);
  expect(zoomAnimated(null)).toBe(false);
});

test("an unknown preference stays still; the read and a live change decide", async () => {
  const screen = setup();
  const read = Promise.withResolvers<boolean>();
  native.accessibility.isReduceMotionEnabled.mockReturnValue(read.promise);
  try {
    const probe = await screen.mount();
    expect(probe.preference()).toBe("unknown");
    expect(probe.animated()).toBe("false");
    await act(async () => read.resolve(false));
    expect(probe.preference()).toBe("false");
    expect(probe.animated()).toBe("true");
    screen.emit(true);
    expect(probe.preference()).toBe("true");
    expect(probe.animated()).toBe("false");
  } finally {
    await screen.dispose();
  }
  expect(native.remove.mock.calls).toEqual([["reduceMotionChanged"]]);
  expect(native.listeners.size).toBe(0);
});

test("a change delivered while the initial read is pending wins over the stale read", async () => {
  const screen = setup();
  const read = Promise.withResolvers<boolean>();
  native.accessibility.isReduceMotionEnabled.mockReturnValue(read.promise);
  try {
    const probe = await screen.mount();
    screen.emit(true);
    expect(probe.preference()).toBe("true");
    await act(async () => read.resolve(false));
    expect(probe.preference()).toBe("true");
    expect(probe.animated()).toBe("false");
  } finally {
    await screen.dispose();
  }
});

test("a rejected read leaves the preference unknown and unanimated", async () => {
  const screen = setup();
  native.accessibility.isReduceMotionEnabled.mockRejectedValue(new Error("unavailable"));
  try {
    const probe = await screen.mount();
    expect(probe.preference()).toBe("unknown");
    expect(probe.animated()).toBe("false");
  } finally {
    await screen.dispose();
  }
});
