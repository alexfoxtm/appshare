/**
 * The Mirror's awake budget: one hold while live, dropped by the ten-minute
 * idle limit, re-held by the next activity, and never shared with the
 * Terminal's lock.
 */

import { act, useEffect } from "react";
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
  MIRROR_KEEP_AWAKE_IDLE_MS,
  MIRROR_KEEP_AWAKE_TAG,
  MirrorAwakeCycle,
  useMirrorKeepAwake,
} from "./mirrorKeepAwake";
import { TERMINAL_KEEP_AWAKE_TAG, terminalKeepAwake } from "../terminal/terminalKeepAwake";

/** Drains the hold's serialized native transition queue. */
async function settle() {
  for (let index = 0; index < 4; index += 1) await Promise.resolve();
}

function fakeHolder() {
  const releases: Array<() => void> = [];
  let holds = 0;
  return {
    get holds() {
      return holds;
    },
    get releases() {
      return releases.length;
    },
    hold() {
      holds += 1;
      let released = false;
      const release = () => {
        if (released) return;
        released = true;
        releases.push(release);
      };
      return release;
    },
  };
}

it("holds once while live and releases when the Mirror stops being live", () => {
  const holder = fakeHolder();
  const cycle = new MirrorAwakeCycle(holder);

  cycle.setLive(true);
  cycle.setLive(true);
  cycle.noteActivity();
  expect(holder.holds).toBe(1);

  cycle.setLive(false);
  expect(holder.releases).toBe(1);
  // Activity after the Mirror ended never takes a new hold.
  cycle.noteActivity();
  expect(holder.holds).toBe(1);
});

it("drops the hold after the idle limit and re-holds on the next activity", () => {
  vi.useFakeTimers();
  try {
    const holder = fakeHolder();
    const cycle = new MirrorAwakeCycle(holder);
    cycle.setLive(true);
    expect(holder.holds).toBe(1);

    vi.advanceTimersByTime(MIRROR_KEEP_AWAKE_IDLE_MS - 1);
    expect(holder.releases).toBe(0);
    vi.advanceTimersByTime(1);
    expect(holder.releases).toBe(1);

    // The Mirror is still live: the next touch holds it awake again.
    cycle.noteActivity();
    expect(holder.holds).toBe(2);
    vi.advanceTimersByTime(MIRROR_KEEP_AWAKE_IDLE_MS);
    expect(holder.releases).toBe(2);

    // Ending the Mirror after the drop releases nothing extra.
    cycle.setLive(false);
    expect(holder.releases).toBe(2);
  } finally {
    vi.useRealTimers();
  }
});

it("re-arms the one timer on activity without another hold", () => {
  vi.useFakeTimers();
  try {
    const holder = fakeHolder();
    const cycle = new MirrorAwakeCycle(holder);
    cycle.setLive(true);

    vi.advanceTimersByTime(MIRROR_KEEP_AWAKE_IDLE_MS - 1000);
    cycle.noteActivity();
    // Nine more minutes: the re-armed timer, not the first, decides.
    vi.advanceTimersByTime(MIRROR_KEEP_AWAKE_IDLE_MS - 1000);
    expect(holder.releases).toBe(0);
    expect(holder.holds).toBe(1);
    vi.advanceTimersByTime(1000);
    expect(holder.releases).toBe(1);
  } finally {
    vi.useRealTimers();
  }
});

it("never clears the Terminal's lock: each feature owns its tag", async () => {
  mocks.activate.mockClear();
  mocks.deactivate.mockClear();
  const mirror = new MirrorAwakeCycle();
  mirror.setLive(true);
  const terminalRelease = terminalKeepAwake.hold();
  await settle();
  expect(mocks.activate).toHaveBeenCalledWith(TERMINAL_KEEP_AWAKE_TAG);
  expect(mocks.activate).toHaveBeenCalledWith(MIRROR_KEEP_AWAKE_TAG);

  mirror.setLive(false);
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(1);
  expect(mocks.deactivate).toHaveBeenCalledWith(MIRROR_KEEP_AWAKE_TAG);
  terminalRelease();
  await settle();
  expect(mocks.deactivate).toHaveBeenLastCalledWith(TERMINAL_KEEP_AWAKE_TAG);
});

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

function Probe(props: {
  readonly live: boolean;
  /** Receives the hook's activity notifier, as the stage's touch capture does. */
  readonly onNote?: (note: () => void) => void;
}) {
  const noteActivity = useMirrorKeepAwake(props.live);
  useEffect(() => {
    props.onNote?.(noteActivity);
  });
  return null;
}

it("the hook holds exactly while live and releases on unmount", async () => {
  mocks.activate.mockClear();
  mocks.deactivate.mockClear();
  const root = createRoot(container());
  await act(async () => root.render(<Probe live />));
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(1);
  expect(mocks.activate).toHaveBeenCalledWith(MIRROR_KEEP_AWAKE_TAG);

  await act(async () => root.render(<Probe live={false} />));
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(1);

  await act(async () => root.render(<Probe live />));
  await settle();
  expect(mocks.activate).toHaveBeenCalledTimes(2);
  await act(async () => root.unmount());
  await settle();
  expect(mocks.deactivate).toHaveBeenCalledTimes(2);
  expect(mocks.deactivate).toHaveBeenLastCalledWith(MIRROR_KEEP_AWAKE_TAG);
});

it("the hook's activity re-holds after the idle drop", async () => {
  vi.useFakeTimers();
  try {
    mocks.activate.mockClear();
    mocks.deactivate.mockClear();
    const note: { current: (() => void) | null } = { current: null };
    const root = createRoot(container());
    await act(async () => root.render(<Probe live onNote={(next) => (note.current = next)} />));
    await settle();
    expect(mocks.activate).toHaveBeenCalledTimes(1);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(MIRROR_KEEP_AWAKE_IDLE_MS);
    });
    expect(mocks.deactivate).toHaveBeenCalledTimes(1);

    await act(async () => note.current?.());
    await settle();
    expect(mocks.activate).toHaveBeenCalledTimes(2);

    await act(async () => root.unmount());
    await settle();
    expect(mocks.deactivate).toHaveBeenCalledTimes(2);
  } finally {
    vi.useRealTimers();
  }
});
