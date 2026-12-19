/** Android repairs a nonanimated IME change with didHide then didShow alone:
 * that didHide must keep the epoch (hiding clears the terminal's focus), and
 * the didShow after it must start a new show so a dismissed accessory returns.
 */

import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  visible: false,
  listeners: new Map<string, () => void>(),
}));

vi.mock("react-native-keyboard-controller", () => ({
  KeyboardController: { isVisible: () => native.visible },
  KeyboardEvents: {
    addListener(event: string, listener: () => void) {
      native.listeners.set(event, listener);
      return { remove: () => native.listeners.delete(event) };
    },
  },
}));

async function loadModule({ visible = false }: { visible?: boolean } = {}) {
  native.visible = visible;
  native.listeners.clear();
  vi.resetModules();
  return import("./terminalKeyboardShowing");
}

function emit(event: string) {
  const listener = native.listeners.get(event);
  if (!listener) throw new Error(`no listener for ${event}`);
  listener();
}

it("keeps one epoch across willShow and didShow for a single show", async () => {
  const { getKeyboardShowEpoch } = await loadModule();
  expect(getKeyboardShowEpoch()).toBe(0);
  emit("keyboardWillShow");
  const shown = getKeyboardShowEpoch();
  expect(shown).toBeGreaterThan(0);
  emit("keyboardDidShow");
  expect(getKeyboardShowEpoch()).toBe(shown);
});

it("returns 0 on willHide and notifies subscribers", async () => {
  const { getKeyboardShowEpoch, subscribeKeyboardShowing } = await loadModule();
  const onChange = vi.fn();
  subscribeKeyboardShowing(onChange);
  emit("keyboardWillShow");
  expect(getKeyboardShowEpoch()).toBeGreaterThan(0);
  onChange.mockClear();
  emit("keyboardWillHide");
  expect(getKeyboardShowEpoch()).toBe(0);
  expect(onChange).toHaveBeenCalledOnce();
});

it("keeps the epoch on the Android repair's didHide and raises it on the didShow", async () => {
  const { getKeyboardShowEpoch } = await loadModule();
  emit("keyboardWillShow");
  emit("keyboardDidShow");
  const shown = getKeyboardShowEpoch();
  expect(shown).toBeGreaterThan(0);
  emit("keyboardDidHide");
  expect(getKeyboardShowEpoch()).toBe(shown);
  emit("keyboardDidShow");
  expect(getKeyboardShowEpoch()).not.toBe(shown);
});

it("raises the epoch on every new show", async () => {
  const { getKeyboardShowEpoch } = await loadModule();
  emit("keyboardWillShow");
  const first = getKeyboardShowEpoch();
  emit("keyboardWillHide");
  emit("keyboardWillShow");
  expect(getKeyboardShowEpoch()).not.toBe(first);
});

it("starts showing when it loads with the keyboard already visible", async () => {
  const { getKeyboardShowEpoch } = await loadModule({ visible: true });
  expect(getKeyboardShowEpoch()).toBeGreaterThan(0);
});

it("stops notifying a callback once it unsubscribes", async () => {
  const { subscribeKeyboardShowing } = await loadModule();
  const onChange = vi.fn();
  const unsubscribe = subscribeKeyboardShowing(onChange);
  unsubscribe();
  emit("keyboardWillShow");
  emit("keyboardWillHide");
  expect(onChange).not.toHaveBeenCalled();
});
