// @vitest-environment jsdom

/**
 * The lift follows the keyboard's own events: the reported duration is used
 * exactly (a zero-duration change stays instant), a reversal retargets the
 * same value, and unmounting stops the animation and drops every listener.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  listeners: new Map<string, (event: { height: number; duration: number }) => void>(),
  timing: vi.fn(() => ({ start: vi.fn() })),
  stop: vi.fn(),
  setValue: vi.fn(),
}));

vi.mock("react-native", () => ({
  Animated: {
    Value: class {
      setValue = native.setValue;
      stopAnimation = native.stop;
    },
    timing: native.timing,
  },
  Easing: { bezier: () => () => 0 },
}));
vi.mock("react-native-keyboard-controller", () => ({
  KeyboardController: { isVisible: () => false, state: () => ({ height: 0 }) },
  KeyboardEvents: {
    addListener(event: string, listener: (event: { height: number; duration: number }) => void) {
      native.listeners.set(event, listener);
      return { remove: () => native.listeners.delete(event) };
    },
  },
}));

import { useMirrorKeyboard } from "./useMirrorKeyboard";

function Probe() {
  useMirrorKeyboard();
  return null;
}

test("uses the event duration exactly, drops a superseded did, and stops on unmount", async () => {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(<Probe />));

  act(() => native.listeners.get("keyboardWillShow")?.({ height: 300, duration: 250 }));
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: -300,
    duration: 250,
    easing: expect.anything(),
    useNativeDriver: true,
  });

  // An interactive dismissal can reverse before the show finishes; zero stays zero.
  act(() => native.listeners.get("keyboardWillHide")?.({ height: 300, duration: 0 }));
  expect(native.timing).toHaveBeenLastCalledWith(expect.anything(), {
    toValue: 0,
    duration: 0,
    easing: expect.anything(),
    useNativeDriver: true,
  });

  // The old show's did arrives during the hide: it belongs to a superseded
  // animation and must not settle the current one.
  act(() => native.listeners.get("keyboardDidShow")?.({ height: 240, duration: 0 }));
  expect(native.setValue).not.toHaveBeenCalled();

  // The current hide's did settles exactly.
  act(() => native.listeners.get("keyboardDidHide")?.({ height: 0, duration: 0 }));
  expect(native.setValue).toHaveBeenLastCalledWith(0);

  await act(async () => root.unmount());
  expect(native.stop).toHaveBeenCalled();
  expect(native.listeners.size).toBe(0);
  vi.unstubAllGlobals();
});
