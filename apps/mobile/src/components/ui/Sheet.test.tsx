import { act, use, useLayoutEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { observeHomeDiscovery } from "../../connection/homeDiscovery";
import { Sheet } from "./Sheet";
import { SheetOpenContext, SheetRetiredContext } from "./SheetOpenContext";

type DiscoverySnapshot = {
  readonly phase: string;
  readonly names: readonly string[];
  readonly unnamedCount: number;
};

const harness = vi.hoisted(() => ({
  platform: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  renders: 0,
  discovery: {
    starts: 0,
    disposals: 0,
    observations: [] as Array<{
      token: string;
      listener: (snapshot: DiscoverySnapshot) => void;
      disposed: boolean;
    }>,
  },
}));

// The discovery seam, not the native bridge: the platform transform inlines
// Platform.OS inside homeDiscovery, so mocking expo would make this iOS-only.
vi.mock("../../connection/homeDiscovery", () => ({
  observeHomeDiscovery: (listener: (snapshot: DiscoverySnapshot) => void) => {
    harness.discovery.starts += 1;
    const observation = {
      token: `observation-${harness.discovery.starts}`,
      listener,
      disposed: false,
    };
    harness.discovery.observations.push(observation);
    return () => {
      // The real seam is idempotent; it releases the native owner exactly once.
      if (observation.disposed) return;
      observation.disposed = true;
      harness.discovery.disposals += 1;
      harness.discovery.observations.splice(harness.discovery.observations.indexOf(observation), 1);
    };
  },
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: {
      OS: harness.platform,
      Version: harness.platform === "android" ? 34 : 17,
    },
    useWindowDimensions: () => ({ width: 390, height: 844, fontScale: 1 }),
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("react-native-screens", () => ({
  FormSheet: (props: {
    readonly children: ReactNode;
    readonly isOpen: boolean;
    readonly onDismiss?: () => void;
    readonly onNativeDismiss?: () => void;
    readonly onWillDisappear?: () => void;
    readonly onDidAppear?: () => void;
    readonly onDidDisappear?: () => void;
  }) => (
    <div data-sheet-open={String(props.isOpen)}>
      <button onClick={props.onWillDisappear}>Will disappear</button>
      <button onClick={props.onDidDisappear}>Did disappear</button>
      <button onClick={props.onDidAppear}>Did appear</button>
      <button onClick={props.onNativeDismiss}>Dismiss natively</button>
      <button onClick={props.onDismiss}>Finish dismissal</button>
      {props.children}
    </div>
  ),
  ScreenStack: (props: { readonly children?: ReactNode }) => <div>{props.children}</div>,
}));

vi.mock("react-native-safe-area-context", async () => {
  const React = await import("react");
  const Safe = (props: { readonly children?: ReactNode }) =>
    React.createElement("div", null, props.children);
  return { SafeAreaProvider: Safe, SafeAreaView: Safe };
});

vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
vi.mock("../../native/ThemedScreenStack", async () => {
  const React = await import("react");
  return {
    NativeScreen: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    NativeHeader: () => null,
  };
});
vi.mock("./AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});
vi.mock("./Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});

/**
 * Stands in for every sheet-content consumer: hidden content keeps its one
 * observation, and only a retired sheet releases it.
 */
function Probe() {
  const open = use(SheetOpenContext);
  const retired = use(SheetRetiredContext);
  const openRef = useRef(open);
  const [latest, setLatest] = useState("none");
  harness.renders += 1;

  useLayoutEffect(() => {
    openRef.current = open;
  }, [open]);

  useLayoutEffect(() => {
    if (retired) return;
    return observeHomeDiscovery((snapshot) => {
      if (!openRef.current) return;
      setLatest(snapshot.names[0] ?? snapshot.phase);
    });
  }, [retired]);

  return (
    <span
      data-probe-open={String(open)}
      data-probe-retired={String(retired)}
      data-probe-latest={latest}
    >
      {latest}
    </span>
  );
}

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const onClose = vi.fn();
  act(() =>
    root.render(
      <Sheet title="Fixture" onClose={onClose}>
        <Probe />
      </Sheet>,
    ),
  );
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) => candidate.textContent === label,
    ) ?? null;
  const probe = () => {
    const node = container.querySelector("[data-probe-open]");
    if (node === null) throw new Error("Probe is not rendered");
    return {
      open: node.getAttribute("data-probe-open"),
      retired: node.getAttribute("data-probe-retired"),
      latest: node.getAttribute("data-probe-latest"),
    };
  };
  return {
    container,
    onClose,
    probe,
    sheetOpen: () => container.querySelector("[data-sheet-open]")?.getAttribute("data-sheet-open"),
    press: (label: string) =>
      act(() => {
        const target = button(label);
        if (target === null) throw new Error(`No button ${label}`);
        target.click();
      }),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.renders = 0;
  harness.discovery.starts = 0;
  harness.discovery.disposals = 0;
  harness.discovery.observations.length = 0;
});

it("keeps one discovery observation while suspended and releases it once when retired", () => {
  using fixture = setup();
  expect(fixture.sheetOpen()).toBe("true");
  expect(fixture.probe()).toEqual({ open: "true", retired: "false", latest: "none" });
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.disposals).toBe(0);
  const observation = harness.discovery.observations[0]!;

  // A covering modal hides the sheet. Disappearing is not a dismissal.
  fixture.press("Will disappear");
  fixture.press("Did disappear");
  expect(fixture.sheetOpen()).toBe("true");
  expect(fixture.probe()).toEqual({ open: "false", retired: "false", latest: "none" });
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.disposals).toBe(0);
  expect(harness.discovery.observations).toEqual([observation]);

  // Hidden content does not repaint from a discovery event.
  const suspendedRenders = harness.renders;
  act(() => observation.listener({ phase: "ready", names: ["Hidden Mac"], unnamedCount: 0 }));
  expect(harness.renders).toBe(suspendedRenders);
  expect(fixture.probe().latest).toBe("none");

  // The cover goes away: the same observation resumes, with no second start.
  fixture.press("Did appear");
  expect(fixture.probe()).toEqual({ open: "true", retired: "false", latest: "none" });
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.disposals).toBe(0);
  expect(harness.discovery.observations).toEqual([observation]);

  act(() => observation.listener({ phase: "ready", names: ["Studio"], unnamedCount: 0 }));
  expect(fixture.probe().latest).toBe("Studio");

  // The native dismissal is final: release exactly once.
  fixture.press("Dismiss natively");
  expect(fixture.sheetOpen()).toBe("false");
  expect(fixture.probe()).toEqual({ open: "false", retired: "true", latest: "Studio" });
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.disposals).toBe(1);
  expect(harness.discovery.observations).toHaveLength(0);
  expect(fixture.onClose).toHaveBeenCalledOnce();

  // A late did-appear and a stale discovery event cannot repaint it.
  const finalRenders = harness.renders;
  fixture.press("Did appear");
  act(() => observation.listener({ phase: "ready", names: ["Ghost"], unnamedCount: 0 }));
  expect(harness.renders).toBe(finalRenders);
  expect(fixture.probe()).toEqual({ open: "false", retired: "true", latest: "Studio" });

  // Finishing the presentation afterwards releases nothing twice.
  fixture.press("Finish dismissal");
  expect(harness.discovery.disposals).toBe(1);
  expect(fixture.onClose).toHaveBeenCalledTimes(2);
});
