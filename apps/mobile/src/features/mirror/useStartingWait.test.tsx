/**
 * The first-picture wait's clock: it starts with the published start, keeps
 * counting across a target change, ends with the picture or the close, and is
 * 0 whenever no start is pending.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

import type { ShareState } from "../../../modules/appshare-mirror/src/index.ts";
import { useStartingWait } from "./useStartingWait.ts";

function setup() {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  const seen: number[] = [];
  function Probe(props: { share: ShareState | null }) {
    seen.push(useStartingWait(props.share));
    return null;
  }
  return {
    mount: async (share: ShareState | null) =>
      act(async () => {
        root.render(<Probe share={share} />);
      }),
    advance: async (ms: number) =>
      act(async () => {
        await vi.advanceTimersByTimeAsync(ms);
      }),
    read: () => seen.at(-1),
    dispose: async () => {
      await act(async () => root.unmount());
      host.remove();
    },
  };
}

afterEach(() => {
  vi.useRealTimers();
});

test("no pending start reads 0 and starts no clock", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount(null);
    await screen.advance(5_000);
    expect(screen.read()).toBe(0);
  } finally {
    await screen.dispose();
  }
});

test("the wait ages once a second and stops at its last line", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount({ phase: "starting", target: "screen" });
    expect(screen.read()).toBe(0);
    await screen.advance(5_000);
    expect(screen.read()).toBe(5_000);
    await screen.advance(10_000);
    expect(screen.read()).toBe(15_000);
    // The line cannot get any more honest: the clock stops instead of
    // re-rendering a 65 s window wait every second.
    await screen.advance(50_000);
    expect(screen.read()).toBe(15_000);
  } finally {
    await screen.dispose();
  }
});

test("a target change inside the wait keeps its count", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount({ phase: "starting", target: "screen" });
    await screen.advance(6_000);
    await screen.mount({ phase: "starting", target: "window" });
    await screen.advance(1_000);
    expect(screen.read()).toBe(7_000);
  } finally {
    await screen.dispose();
  }
});

test("a late picture or a close ends the wait", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount({ phase: "starting", target: "screen" });
    await screen.advance(6_000);
    await screen.mount({ phase: "sharing", target: "screen", picture: { width: 1, height: 1 } });
    expect(screen.read()).toBe(0);
    await screen.mount({ phase: "starting", target: "screen" });
    await screen.advance(3_000);
    await screen.mount({ phase: "none" });
    expect(screen.read()).toBe(0);
  } finally {
    await screen.dispose();
  }
});
