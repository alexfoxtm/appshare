/**
 * The screen-reader hook races an initial read against a change event, so these
 * rows pin what each answer may write: null until the first answer, a resolved
 * read, a rejected read as false, the event at any time, and no write after
 * unmount.
 */

// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React tests are allowlisted by file in apps/mobile/vite.config.ts; this hook test stays colocated with its source.
// @vitest-environment jsdom

import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  isScreenReaderEnabled: vi.fn<() => Promise<boolean>>(),
  addEventListener: vi.fn<
    (event: string, listener: (enabled: boolean) => void) => { remove: () => void }
  >(),
}));

vi.mock("react-native", () => ({
  AccessibilityInfo: {
    isScreenReaderEnabled: native.isScreenReaderEnabled,
    addEventListener: native.addEventListener,
  },
}));

import { useScreenReaderEnabled } from "./useScreenReaderEnabled";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function renderScreenReaderHook() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const result: { current: boolean | null | undefined } = { current: undefined };

  function Probe() {
    result.current = useScreenReaderEnabled();
    return null;
  }

  return {
    result,
    async mount() {
      await act(async () => {
        root.render(createElement(Probe));
      });
    },
    async dispose() {
      await act(async () => {
        root.unmount();
      });
      vi.unstubAllGlobals();
    },
  };
}

const remove = vi.fn();

beforeEach(() => {
  remove.mockReset();
  native.isScreenReaderEnabled.mockReset();
  native.addEventListener.mockReset();
  native.addEventListener.mockReturnValue({ remove });
});

it("starts null until the first answer", async () => {
  const read = deferred<boolean>();
  native.isScreenReaderEnabled.mockReturnValue(read.promise);
  const hook = renderScreenReaderHook();

  await hook.mount();

  expect(hook.result.current).toBeNull();

  await act(async () => {
    read.resolve(true);
  });
  expect(hook.result.current).toBe(true);

  await hook.dispose();
});

it.each([true, false])("applies a resolved read of %s", async (value) => {
  const read = deferred<boolean>();
  native.isScreenReaderEnabled.mockReturnValue(read.promise);
  const hook = renderScreenReaderHook();

  await hook.mount();
  await act(async () => {
    read.resolve(value);
  });

  expect(hook.result.current).toBe(value);

  await hook.dispose();
});

it("falls back to false when the read rejects", async () => {
  const read = deferred<boolean>();
  native.isScreenReaderEnabled.mockReturnValue(read.promise);
  const hook = renderScreenReaderHook();

  await hook.mount();
  await act(async () => {
    read.reject(new Error("no answer"));
  });

  expect(hook.result.current).toBe(false);

  await hook.dispose();
});

it("follows screenReaderChanged, including after the initial answer", async () => {
  const read = deferred<boolean>();
  native.isScreenReaderEnabled.mockReturnValue(read.promise);
  const hook = renderScreenReaderHook();

  await hook.mount();
  expect(native.addEventListener).toHaveBeenCalledWith("screenReaderChanged", expect.any(Function));
  const listener = native.addEventListener.mock.calls[0]?.[1];
  if (listener === undefined) throw new Error("the hook did not subscribe");

  // A change event before the read answers wins over that late answer.
  await act(async () => {
    listener(false);
  });
  expect(hook.result.current).toBe(false);

  await act(async () => {
    read.resolve(true);
  });
  expect(hook.result.current).toBe(false);

  // And the event keeps updating the value afterwards.
  await act(async () => {
    listener(true);
  });
  expect(hook.result.current).toBe(true);

  await hook.dispose();
});

it("removes the subscription on unmount and ignores a late answer", async () => {
  const read = deferred<boolean>();
  native.isScreenReaderEnabled.mockReturnValue(read.promise);
  const hook = renderScreenReaderHook();

  await hook.mount();
  expect(hook.result.current).toBeNull();

  await hook.dispose();

  expect(remove).toHaveBeenCalledTimes(1);

  await act(async () => {
    read.resolve(true);
  });
  expect(hook.result.current).toBeNull();
});
