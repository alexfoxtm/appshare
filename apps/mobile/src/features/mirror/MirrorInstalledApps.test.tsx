/**
 * The window chooser's installed-app section: it draws nothing without a live
 * offer, when hidden, or on a native build without the catalog; two taps in one
 * frame send one ask or one open; search narrows case-insensitively; and an
 * empty or failed catalog keeps the header mounted so the person can ask again.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import type {
  InstalledApp,
  InstalledAppOpenResult,
} from "../../../modules/appshare-mirror/src/index.ts";

const harness = vi.hoisted(() => ({
  available: true,
  installedAsks: [] as Array<{ offerId: string }>,
  openAsks: [] as Array<{ offerId: string; choiceId: string }>,
  /** The last onPress each label rendered, for two taps in one frame. */
  handlers: new Map<string, () => void>(),
  request: undefined as undefined | ((opts: { offerId: string }) => Promise<InstalledApp[]>),
  open: undefined as
    | undefined
    | ((opts: { offerId: string; choiceId: string }) => Promise<InstalledAppOpenResult>),
}));

vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  getAppShareMirror: () => ({
    requestInstalledApps: harness.request,
    openInstalledApp: harness.open,
  }),
  isInstalledAppsAvailable: () => harness.available,
}));

vi.mock("expo-image", () => ({
  Image: ({ source }: { source: { uri: string } }) => <img alt="" src={source.uri} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityLiveRegion,
  }: {
    children?: ReactNode;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
  }) => <span aria-live={accessibilityLiveRegion}>{children}</span>,
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../layout/MirrorRegion", () => ({
  MirrorRegion: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children?: ReactNode }) => children,
}));

vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));

vi.mock("react-native", () => ({
  Platform: {
    OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  },
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityState,
    disabled,
    onPress,
  }: {
    children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
    accessibilityLabel?: string;
    accessibilityState?: { disabled?: boolean; busy?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => {
    if (accessibilityLabel !== undefined && onPress !== undefined) {
      harness.handlers.set(accessibilityLabel, onPress);
    }
    return (
      <button
        aria-busy={accessibilityState?.busy}
        aria-disabled={accessibilityState?.disabled}
        aria-label={accessibilityLabel}
        disabled={disabled}
        onClick={onPress}
      >
        {typeof children === "function" ? children({ pressed: false }) : children}
      </button>
    );
  },
  ActivityIndicator: () => <span data-spinner="true" />,
}));

import { MirrorInstalledApps } from "./MirrorInstalledApps";

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
  return {
    button,
    text: () => container.textContent ?? "",
    async render(overrides: Partial<Parameters<typeof MirrorInstalledApps>[0]> = {}) {
      await act(async () => {
        root.render(
          <MirrorInstalledApps
            offerId="offer-a"
            query=""
            fontScale={1}
            rowWidth={300}
            hidden={false}
            onOpened={() => {}}
            {...overrides}
          />,
        );
      });
    },
    /**
     * Two taps in one frame: both handlers run before React re-renders, as a
     * second tap sees the first tap's rendered props.
     */
    async tapTwiceInOneFrame(first: string, second: string = first) {
      await act(async () => {
        harness.handlers.get(first)!();
        harness.handlers.get(second)!();
      });
    },
    async press(label: string) {
      await act(async () => {
        button(label)!.click();
      });
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

beforeEach(() => {
  harness.available = true;
  harness.installedAsks = [];
  harness.openAsks = [];
  harness.handlers.clear();
  harness.request = async (opts) => {
    harness.installedAsks.push(opts);
    return [];
  };
  harness.open = async (opts) => {
    harness.openAsks.push(opts);
    return { outcome: "opened" };
  };
});

it("draws nothing without a live offer, when hidden, or without the native catalog", async () => {
  const ui = setup();
  try {
    await ui.render({ offerId: null });
    expect(ui.button("Open an app")).toBeNull();
    await ui.render({ hidden: true });
    expect(ui.button("Open an app")).toBeNull();
    harness.available = false;
    await ui.render();
    expect(ui.button("Open an app")).toBeNull();
    expect(harness.installedAsks).toEqual([]);
  } finally {
    await ui.dispose();
  }
});

it("asks the Mac once for two header taps in one frame", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.tapTwiceInOneFrame("Open an app");
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);
    // The guard clears with the answer: a later tap asks again.
    await ui.press("Open an app");
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }, { offerId: "offer-a" }]);
  } finally {
    await ui.dispose();
  }
});

it("narrows rows by search and keeps the header after an empty or failed answer", async () => {
  harness.request = async (opts) => {
    harness.installedAsks.push(opts);
    return [
      { id: "c1", app: "Safari" },
      { id: "c2", app: "Notes" },
      { id: "c3", app: "Xcode" },
    ];
  };
  const ui = setup();
  const safari = "Safari, no open window. Opens on your Mac.";
  const notes = "Notes, no open window. Opens on your Mac.";
  try {
    await ui.render({ query: "  sAf  " });
    await ui.press("Open an app");
    expect(ui.button(safari)).not.toBeNull();
    expect(ui.button(notes)).toBeNull();
    expect(ui.button("Xcode, no open window. Opens on your Mac.")).toBeNull();

    // A query that matches nothing hides the rows, not the way to ask again.
    await ui.render({ query: "no such app" });
    expect(ui.button(safari)).toBeNull();
    expect(ui.button("Open an app")).not.toBeNull();

    // An empty answer keeps the section mounted with a pressable header.
    await ui.render({ query: "" });
    harness.request = async (opts) => {
      harness.installedAsks.push(opts);
      return [];
    };
    await ui.press("Open an app");
    expect(harness.installedAsks.length).toBe(2);
    expect(ui.button(safari)).toBeNull();
    expect(ui.button("Open an app")?.disabled).toBe(false);

    // A failed answer also keeps the header pressable for another ask.
    harness.request = async (opts) => {
      harness.installedAsks.push(opts);
      throw new Error("no answer");
    };
    await ui.press("Open an app");
    expect(harness.installedAsks.length).toBe(3);
    expect(ui.button("Open an app")?.disabled).toBe(false);
    await ui.press("Open an app");
    expect(harness.installedAsks.length).toBe(4);
  } finally {
    await ui.dispose();
  }
});

it("opens only one app for two row taps in one frame", async () => {
  harness.request = async (opts) => {
    harness.installedAsks.push(opts);
    return [
      { id: "c1", app: "Safari" },
      { id: "c2", app: "Notes" },
    ];
  };
  let release: (() => void) | undefined;
  harness.open = async (opts) => {
    harness.openAsks.push(opts);
    await new Promise<void>((resolve) => {
      release = resolve;
    });
    return { outcome: "alreadyOpen" };
  };
  const ui = setup();
  const safari = "Safari, no open window. Opens on your Mac.";
  const notes = "Notes, no open window. Opens on your Mac.";
  try {
    await ui.render();
    await ui.press("Open an app");
    await ui.tapTwiceInOneFrame(safari, notes);
    expect(harness.openAsks).toEqual([{ offerId: "offer-a", choiceId: "c1" }]);
    // The opening row says so, and every row waits for it.
    expect(ui.text()).toContain("Opening…");
    expect(ui.button(notes)?.disabled).toBe(true);

    await act(async () => release?.());
    expect(ui.text()).toContain("Already open on your Mac.");
    // The guard clears with the Mac's answer: the next tap opens again.
    await ui.press(notes);
    expect(harness.openAsks).toEqual([
      { offerId: "offer-a", choiceId: "c1" },
      { offerId: "offer-a", choiceId: "c2" },
    ]);
    await act(async () => release?.());
  } finally {
    await ui.dispose();
  }
});
