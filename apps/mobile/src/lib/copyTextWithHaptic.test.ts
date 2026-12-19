import { afterAll, beforeEach, expect, it, vi } from "vite-plus/test";

import * as Haptics from "expo-haptics";

import { tryCopyTextWithHaptic } from "./copyTextWithHaptic";

const mocks = vi.hoisted(() => ({
  notifyClipboardWriteStart: vi.fn(),
  setStringAsync: vi.fn(),
  impactAsync: vi.fn(),
  selectionAsync: vi.fn(),
}));

vi.mock("expo-clipboard", () => ({ setStringAsync: mocks.setStringAsync }));

vi.mock("expo-haptics", () => ({
  impactAsync: mocks.impactAsync,
  selectionAsync: mocks.selectionAsync,
  ImpactFeedbackStyle: { Light: "Light" },
}));

vi.mock("./clipboardWriteObserver", () => ({
  notifyClipboardWriteStart: mocks.notifyClipboardWriteStart,
}));

const consoleError = vi.spyOn(console, "error");

beforeEach(() => {
  mocks.notifyClipboardWriteStart.mockReset();
  mocks.setStringAsync.mockReset();
  mocks.impactAsync.mockReset();
  mocks.selectionAsync.mockReset();
  mocks.setStringAsync.mockResolvedValue(undefined);
  mocks.impactAsync.mockResolvedValue(undefined);
  mocks.selectionAsync.mockResolvedValue(undefined);
  consoleError.mockReset();
  consoleError.mockImplementation(() => {});
});

afterAll(() => {
  consoleError.mockRestore();
});

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (cause: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, resolve, reject };
}

async function drainMicrotasks(): Promise<void> {
  for (let index = 0; index < 10; index += 1) {
    await Promise.resolve();
  }
}

it("notifies the clipboard write observer before writing", async () => {
  const order: string[] = [];
  mocks.notifyClipboardWriteStart.mockImplementation(() => order.push("notify"));
  mocks.setStringAsync.mockImplementation(async () => {
    order.push("write");
  });

  await tryCopyTextWithHaptic("hello");

  expect(order).toEqual(["notify", "write"]);
});

const clipboardRows = [
  { clipboard: "resolves", target: undefined, expected: true, expectedTarget: "text" },
  { clipboard: "rejects", target: undefined, expected: false, expectedTarget: "text" },
  {
    clipboard: "rejects",
    target: "provider auth",
    expected: false,
    expectedTarget: "provider auth",
  },
] as const;

it.each(clipboardRows)(
  "returns $expected when the clipboard $clipboard for target $expectedTarget",
  async ({ clipboard, target, expected, expectedTarget }) => {
    if (clipboard === "rejects") {
      mocks.setStringAsync.mockRejectedValue(new Error("clipboard unavailable"));
    }

    const result =
      target === undefined
        ? await tryCopyTextWithHaptic("hello")
        : await tryCopyTextWithHaptic("hello", { target });

    expect(result).toBe(expected);
    expect(mocks.setStringAsync).toHaveBeenCalledOnce();
    expect(mocks.setStringAsync).toHaveBeenCalledWith("hello");
    if (expected) {
      expect(consoleError).not.toHaveBeenCalled();
      return;
    }
    expect(consoleError).toHaveBeenCalledWith(
      `Failed to copy ${expectedTarget} to the clipboard.`,
      expect.objectContaining({ _tag: "CopyTextClipboardWriteError", target: expectedTarget }),
    );
  },
);

const feedbackRows = [
  { feedback: undefined, expected: "impact" },
  { feedback: "selection", expected: "selection" },
] as const;

it.each(feedbackRows)(
  "plays the $expected feedback for feedback $feedback",
  async ({ feedback, expected }) => {
    const result =
      feedback === undefined
        ? await tryCopyTextWithHaptic("hello")
        : await tryCopyTextWithHaptic("hello", { feedback });

    expect(result).toBe(true);
    if (expected === "impact") {
      expect(mocks.impactAsync).toHaveBeenCalledOnce();
      expect(mocks.impactAsync).toHaveBeenCalledWith(Haptics.ImpactFeedbackStyle.Light);
      expect(mocks.selectionAsync).not.toHaveBeenCalled();
    } else {
      expect(mocks.selectionAsync).toHaveBeenCalledOnce();
      expect(mocks.impactAsync).not.toHaveBeenCalled();
    }
  },
);

const rejectedHapticRows = [
  { clipboard: "resolves", expected: true },
  { clipboard: "rejects", expected: false },
] as const;

it.each(rejectedHapticRows)(
  "logs a haptic failure without changing the clipboard result ($expected) when the clipboard $clipboard",
  async ({ clipboard, expected }) => {
    if (clipboard === "rejects") {
      mocks.setStringAsync.mockRejectedValue(new Error("clipboard unavailable"));
    }
    mocks.impactAsync.mockRejectedValue(new Error("haptics unavailable"));

    const result = await tryCopyTextWithHaptic("hello", { target: "profile" });
    await drainMicrotasks();

    expect(result).toBe(expected);
    expect(consoleError).toHaveBeenCalledWith(
      "Failed to trigger light-impact haptic feedback after copying profile.",
      expect.objectContaining({
        _tag: "CopyTextHapticFeedbackError",
        target: "profile",
        feedback: "light-impact",
      }),
    );
  },
);

it("returns without waiting for a pending haptic", async () => {
  mocks.impactAsync.mockImplementation(() => new Promise(() => {}));

  let result: boolean | undefined;
  void tryCopyTextWithHaptic("hello").then((value) => {
    result = value;
  });
  await drainMicrotasks();

  expect(result).toBe(true);
});

it("waits for a pending clipboard write", async () => {
  const write = deferred<void>();
  mocks.setStringAsync.mockImplementation(() => write.promise);

  const copy = tryCopyTextWithHaptic("hello");
  let result: boolean | undefined;
  void copy.then((value) => {
    result = value;
  });
  await drainMicrotasks();

  expect(result).toBeUndefined();

  write.resolve();
  await expect(copy).resolves.toBe(true);
});
