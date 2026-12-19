/**
 * The inspector's mounted-pane set: the active pane mounts at once, a prewarm
 * pane follows only after the delay, and an opened pane keeps its state until
 * its route drops it from the list.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

import {
  useMountedInspectorPanes,
  type InspectorContent,
  type InspectorPane,
} from "./inspector-panes.ts";

const PANES: ReadonlyArray<InspectorPane> = [
  { key: "threads", render: () => null, prewarm: true },
  { key: "files", render: () => null, prewarm: true },
  { key: "settings", render: () => null },
];

function content(active: string, panes: ReadonlyArray<InspectorPane> = PANES): InspectorContent {
  return { panes, active };
}

function setup() {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  const seen: string[][] = [];
  function Probe(props: { content: InspectorContent | undefined }) {
    seen.push(useMountedInspectorPanes(props.content).map((pane) => pane.key));
    return null;
  }
  return {
    mount: async (next: InspectorContent | undefined) =>
      act(async () => {
        root.render(<Probe content={next} />);
      }),
    advance: async (ms: number) =>
      act(async () => {
        await vi.advanceTimersByTimeAsync(ms);
      }),
    mounted: () => seen.at(-1) ?? [],
    dispose: async () => {
      await act(async () => root.unmount());
      host.remove();
    },
  };
}

afterEach(() => {
  vi.useRealTimers();
});

test("undefined content mounts no panes", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount(undefined);
    await screen.advance(1_000);
    expect(screen.mounted()).toEqual([]);
  } finally {
    await screen.dispose();
  }
});

test("the active pane is mounted on the first render", async () => {
  const screen = setup();
  try {
    await screen.mount(content("settings"));
    expect(screen.mounted()).toEqual(["settings"]);
  } finally {
    await screen.dispose();
  }
});

test("a prewarm pane mounts at 350 ms, not before", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    // Prewarming starts once a prewarm pane is on screen; its siblings follow.
    await screen.mount(content("threads"));
    expect(screen.mounted()).toEqual(["threads"]);

    await screen.advance(349);
    expect(screen.mounted()).toEqual(["threads"]);

    await screen.advance(1);
    expect(screen.mounted()).toEqual(["threads", "files"]);
  } finally {
    await screen.dispose();
  }
});

test("switching the active pane keeps the earlier pane mounted", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount(content("threads"));
    await screen.advance(350);
    await screen.mount(content("settings"));
    expect(screen.mounted()).toEqual(["threads", "files", "settings"]);
  } finally {
    await screen.dispose();
  }
});

test("leaving the pane list unmounts a pane, while an opened pane stays", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    await screen.mount(content("threads"));
    await screen.mount(content("settings"));
    expect(screen.mounted()).toEqual(["threads", "settings"]);

    // Dropping a pane from the route's list unmounts it, opened or not.
    await screen.mount(
      content(
        "settings",
        PANES.filter((pane) => pane.key !== "threads"),
      ),
    );
    expect(screen.mounted()).toEqual(["settings"]);

    // The pane opened earlier stays mounted while its route keeps listing it.
    await screen.mount(
      content(
        "files",
        PANES.filter((pane) => pane.key !== "threads"),
      ),
    );
    expect(screen.mounted()).toEqual(["files", "settings"]);
  } finally {
    await screen.dispose();
  }
});
