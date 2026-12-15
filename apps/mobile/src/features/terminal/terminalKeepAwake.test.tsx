import { act, StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const mocks = vi.hoisted(() => ({
  activate: vi.fn(async (_tag: string) => {}),
  deactivate: vi.fn(async (_tag: string) => {}),
}));

vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: mocks.activate,
  deactivateKeepAwake: mocks.deactivate,
}));

import {
  TERMINAL_KEEP_AWAKE_TAG,
  TerminalKeepAwake,
  useTerminalKeepAwake,
} from "./terminalKeepAwake";

/** Drains the serialized native transition queue. */
async function settle() {
  for (let index = 0; index < 4; index += 1) await Promise.resolve();
}

function container() {
  const ownerDocument = {
    nodeType: 9,
    addEventListener() {},
    removeEventListener() {},
  };
  const element = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", ownerDocument);
  vi.stubGlobal("window", { document: ownerDocument, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  return element as unknown as HTMLElement;
}

function Probe({ active }: { readonly active: boolean }) {
  useTerminalKeepAwake(active);
  return null;
}

function reset() {
  mocks.activate.mockClear();
  mocks.deactivate.mockClear();
}

it("keeps one native lock for overlapping holders and releases exactly the last", async () => {
  reset();
  const controller = new TerminalKeepAwake({
    activate: mocks.activate,
    deactivate: mocks.deactivate,
  });
  const first = controller.hold();
  const second = controller.hold();
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(1);
  expect(mocks.activate).toHaveBeenCalledWith(TERMINAL_KEEP_AWAKE_TAG);
  first();
  first();
  await settle();
  // One holder remains and a double release never decrements twice.
  expect(mocks.deactivate).not.toHaveBeenCalled();
  second();
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(1);
  expect(mocks.deactivate).toHaveBeenCalledWith(TERMINAL_KEEP_AWAKE_TAG);
});

it("retries a failed release once on the next transition and re-acquires", async () => {
  const activate = vi.fn(async (_tag: string) => {});
  const deactivate = vi
    .fn<(tag: string) => Promise<void>>()
    .mockRejectedValueOnce(new Error("native release failed"))
    .mockResolvedValue(undefined);
  const controller = new TerminalKeepAwake({ activate, deactivate });

  const first = controller.hold();
  await settle();
  expect(activate).toHaveBeenCalledTimes(1);

  first();
  await settle();
  // The release rejected: the native flag may still be on, so it stays pending.
  expect(deactivate).toHaveBeenCalledTimes(1);

  // Re-acquiring is the next transition: it reconciles the failed release
  // exactly once before taking the hold again.
  const second = controller.hold();
  await settle();
  expect(deactivate).toHaveBeenCalledTimes(2);
  expect(activate).toHaveBeenCalledTimes(2);

  // A successful release clears the pending retry, so nothing is retried after.
  second();
  await settle();
  expect(deactivate).toHaveBeenCalledTimes(3);
  const third = controller.hold();
  await settle();
  expect(deactivate).toHaveBeenCalledTimes(3);
  expect(activate).toHaveBeenCalledTimes(3);
  third();
  await settle();
  expect(deactivate).toHaveBeenCalledTimes(4);
});

it("retries a failed final release on the retry timer with no later transition", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi.fn(async (_tag: string) => {});
    const deactivate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValueOnce(new Error("native release failed"))
      .mockResolvedValue(undefined);
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const release = controller.hold();
    await settle();
    release();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);

    // Nothing holds or releases again: only the bounded timer reconciles it.
    await vi.advanceTimersByTimeAsync(0);
    expect(deactivate).toHaveBeenCalledTimes(2);

    // The successful retry ends the chain.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(deactivate).toHaveBeenCalledTimes(2);
    expect(activate).toHaveBeenCalledTimes(1);
  } finally {
    vi.useRealTimers();
  }
});

it("keeps a failed release pending across timer retries instead of clearing it", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi.fn(async (_tag: string) => {});
    const deactivate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValueOnce(new Error("final release failed"))
      .mockRejectedValueOnce(new Error("retry failed"))
      .mockResolvedValue(undefined);
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const release = controller.hold();
    await settle();
    release();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);

    // No hold or release intervenes: each retry only runs if the failure
    // marker survived the previous one. A wrongly cleared marker stops here.
    await vi.advanceTimersByTimeAsync(0);
    expect(deactivate).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(250);
    expect(deactivate).toHaveBeenCalledTimes(3);

    // The successful retry clears the marker: nothing more is attempted.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(deactivate).toHaveBeenCalledTimes(3);
    expect(activate).toHaveBeenCalledTimes(1);
  } finally {
    vi.useRealTimers();
  }
});

it("stops retrying a failed release after the bounded attempts", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi.fn(async (_tag: string) => {});
    const deactivate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValue(new Error("still failing"));
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const release = controller.hold();
    await settle();
    release();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);

    // The release plus three bounded timer attempts, then silence.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(deactivate).toHaveBeenCalledTimes(4);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(deactivate).toHaveBeenCalledTimes(4);
  } finally {
    vi.useRealTimers();
  }
});

it("retries a failed activation on the bounded timer while holders remain", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValueOnce(new Error("native activation failed"))
      .mockRejectedValueOnce(new Error("activation retry failed"))
      .mockResolvedValue(undefined);
    const deactivate = vi.fn(async (_tag: string) => {});
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const first = controller.hold();
    const second = controller.hold();
    await settle();
    expect(activate).toHaveBeenCalledTimes(1);

    // A second holder never re-runs the first activation, so only the retry
    // chain can recover the missing screen-on while holders stay positive.
    await vi.advanceTimersByTimeAsync(0);
    expect(activate).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(250);
    expect(activate).toHaveBeenCalledTimes(3);

    // The successful retry ends the chain with both holders still active.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(activate).toHaveBeenCalledTimes(3);
    second();
    await settle();
    expect(deactivate).not.toHaveBeenCalled();
    first();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);
  } finally {
    vi.useRealTimers();
  }
});

it("stops retrying a failed activation after the bound and resets on the next hold", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValue(new Error("still failing"));
    const deactivate = vi.fn(async (_tag: string) => {});
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const release = controller.hold();
    await settle();
    expect(activate).toHaveBeenCalledTimes(1);

    // The hold plus three bounded timer attempts, then silence.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(activate).toHaveBeenCalledTimes(4);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(activate).toHaveBeenCalledTimes(4);

    // A new hold cycle gets a fresh budget instead of inheriting the spent one.
    activate.mockResolvedValue(undefined);
    release();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);
    const next = controller.hold();
    await settle();
    expect(activate).toHaveBeenCalledTimes(5);
    next();
    await settle();
  } finally {
    vi.useRealTimers();
  }
});

it("never reactivates after the last holder released while activation was pending", async () => {
  vi.useFakeTimers();
  try {
    const activate = vi
      .fn<(tag: string) => Promise<void>>()
      .mockRejectedValueOnce(new Error("activation failed"))
      .mockResolvedValue(undefined);
    const deactivate = vi.fn(async (_tag: string) => {});
    const controller = new TerminalKeepAwake({ activate, deactivate });

    const release = controller.hold();
    await settle();
    expect(activate).toHaveBeenCalledTimes(1);
    release();
    await settle();
    expect(deactivate).toHaveBeenCalledTimes(1);

    // The armed activation retry must not turn screen-on back on with no holder.
    await vi.advanceTimersByTimeAsync(10_000);
    expect(activate).toHaveBeenCalledTimes(1);
    expect(deactivate).toHaveBeenCalledTimes(1);
  } finally {
    vi.useRealTimers();
  }
});

it("releases when the app is backgrounded or locked and re-acquires on return", async () => {
  reset();
  const root = createRoot(container());
  await act(async () => root.render(<Probe active />));
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(1);

  // Both a plain background and a lock leave AppState "active"; the screen
  // passes the real state, so both are the same release here.
  await act(async () => root.render(<Probe active={false} />));
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(1);

  // Reopening/returning acquires once more, never twice.
  await act(async () => root.render(<Probe active />));
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(2);

  await act(async () => root.render(<Probe active={false} />));
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(2);
  await act(async () => root.unmount());
});

it("leaks nothing after unmount", async () => {
  reset();
  const root = createRoot(container());
  await act(async () => root.render(<Probe active />));
  await settle();
  await act(async () => root.unmount());
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(1);
  expect(mocks.deactivate).toHaveBeenCalledTimes(1);
});

it("settles activated once under StrictMode's double effect", async () => {
  reset();
  const root = createRoot(container());
  await act(async () =>
    root.render(
      <StrictMode>
        <Probe active />
      </StrictMode>,
    ),
  );
  await settle();
  // The serialized queue ends with one more activation than release.
  expect(mocks.activate.mock.calls.length).toBe(mocks.deactivate.mock.calls.length + 1);
  await act(async () => root.unmount());
  await settle();
  expect(mocks.deactivate.mock.calls.length).toBe(mocks.activate.mock.calls.length);
});
