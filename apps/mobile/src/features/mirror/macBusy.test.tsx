// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * The busy-Mac store: only a real change notifies, every change publishes a
 * fresh set, unsubscribing stops delivery, and `useMacBusy` re-renders only
 * the Mac whose flag changed.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import { clearMacBusy, isMacBusy, markMacBusy, subscribeMacBusy, useMacBusy } from "./macBusy.ts";

const MACS = ["mac-a", "mac-b", "mac-c"] as const;

/** The store is module state: each case starts from an empty one. */
beforeEach(() => {
  for (const mac of MACS) clearMacBusy(mac);
});

function countNotifications() {
  let calls = 0;
  const unsubscribe = subscribeMacBusy(() => {
    calls += 1;
  });
  return {
    get calls() {
      return calls;
    },
    unsubscribe,
  };
}

it.each([
  {
    name: "ignores the empty id",
    setup: () => {},
    run: () => markMacBusy(""),
    macId: "",
    busy: false,
    notifications: 0,
  },
  {
    name: "marks a Mac and notifies once",
    setup: () => {},
    run: () => markMacBusy("mac-a"),
    macId: "mac-a",
    busy: true,
    notifications: 1,
  },
  {
    name: "does not notify for a Mac that is already busy",
    setup: () => markMacBusy("mac-a"),
    run: () => markMacBusy("mac-a"),
    macId: "mac-a",
    busy: true,
    notifications: 0,
  },
])("markMacBusy $name", ({ setup, run, macId, busy, notifications }) => {
  setup();
  const seen = countNotifications();
  run();
  expect(isMacBusy(macId)).toBe(busy);
  expect(seen.calls).toBe(notifications);
  seen.unsubscribe();
});

it.each([
  {
    name: "stays silent for a Mac that is not busy",
    setup: () => {},
    run: () => clearMacBusy("mac-a"),
    busy: false,
    notifications: 0,
  },
  {
    name: "clears a busy Mac and notifies once",
    setup: () => markMacBusy("mac-a"),
    run: () => clearMacBusy("mac-a"),
    busy: false,
    notifications: 1,
  },
])("clearMacBusy $name", ({ setup, run, busy, notifications }) => {
  setup();
  const seen = countNotifications();
  run();
  expect(isMacBusy("mac-a")).toBe(busy);
  expect(seen.calls).toBe(notifications);
  seen.unsubscribe();
});

it("clearMacBusy leaves the other Macs busy", () => {
  markMacBusy("mac-a");
  markMacBusy("mac-b");
  const seen = countNotifications();
  clearMacBusy("mac-a");
  expect(isMacBusy("mac-a")).toBe(false);
  expect(isMacBusy("mac-b")).toBe(true);
  expect(seen.calls).toBe(1);
  seen.unsubscribe();
});

// The published set is module-private, so the Set calls are the only place a
// snapshot can be caught: a regression that mutates the live set would hand
// the same instance to every change.
it("each mark publishes a fresh set so an earlier snapshot is not mutated", () => {
  const add = vi.spyOn(Set.prototype, "add");
  try {
    markMacBusy("mac-a");
    const first = add.mock.instances[0] as Set<string>;
    markMacBusy("mac-b");
    const second = add.mock.instances.at(-1) as Set<string>;
    expect(second).not.toBe(first);
    expect([...first]).toEqual(["mac-a"]);
    expect([...second]).toEqual(["mac-a", "mac-b"]);
  } finally {
    add.mockRestore();
  }
});

it("each clear publishes a fresh set so an earlier snapshot is not mutated", () => {
  markMacBusy("mac-a");
  markMacBusy("mac-b");
  const remove = vi.spyOn(Set.prototype, "delete");
  try {
    clearMacBusy("mac-a");
    const first = remove.mock.instances[0] as Set<string>;
    clearMacBusy("mac-b");
    const second = remove.mock.instances.at(-1) as Set<string>;
    expect(second).not.toBe(first);
    expect([...first]).toEqual(["mac-b"]);
    expect([...second]).toEqual([]);
  } finally {
    remove.mockRestore();
  }
});

it("a subscriber stops being called after its unsubscribe runs", () => {
  const seen = countNotifications();
  markMacBusy("mac-a");
  expect(seen.calls).toBe(1);
  seen.unsubscribe();
  clearMacBusy("mac-a");
  markMacBusy("mac-b");
  expect(seen.calls).toBe(1);
});

function BusyProbe({ macId, renders }: { macId: string; renders: string[] }) {
  const busy = useMacBusy(macId);
  renders.push(macId);
  return <div data-mac={macId} data-busy={String(busy)} />;
}

function busyAttr(container: HTMLElement, macId: string) {
  return container.querySelector(`[data-mac="${macId}"]`)?.getAttribute("data-busy");
}

it("useMacBusy re-renders only its own Mac and reads the current flag", async () => {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const renders: string[] = [];
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  try {
    await act(async () => {
      root.render(
        <>
          <BusyProbe macId="mac-a" renders={renders} />
          <BusyProbe macId="mac-b" renders={renders} />
        </>,
      );
    });
    expect(renders).toEqual(["mac-a", "mac-b"]);
    expect(busyAttr(container, "mac-a")).toBe("false");
    expect(busyAttr(container, "mac-b")).toBe("false");

    renders.length = 0;
    await act(async () => markMacBusy("mac-a"));
    expect(renders).toEqual(["mac-a"]);
    expect(busyAttr(container, "mac-a")).toBe("true");
    expect(busyAttr(container, "mac-b")).toBe("false");

    renders.length = 0;
    await act(async () => clearMacBusy("mac-a"));
    expect(renders).toEqual(["mac-a"]);
    expect(busyAttr(container, "mac-a")).toBe("false");
  } finally {
    await act(async () => root.unmount());
    container.remove();
    vi.unstubAllGlobals();
  }
});

it("useMacBusy mounts with the Mac's current flag", async () => {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const renders: string[] = [];
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  markMacBusy("mac-a");
  try {
    await act(async () => root.render(<BusyProbe macId="mac-a" renders={renders} />));
    expect(busyAttr(container, "mac-a")).toBe("true");
  } finally {
    await act(async () => root.unmount());
    container.remove();
    vi.unstubAllGlobals();
  }
});
