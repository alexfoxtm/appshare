// @vitest-environment jsdom

/**
 * iOS-parity fixture for the AppShare Network Settings screen.
 *
 * The screen is shared JavaScript: the identity row, path/interface/transport
 * rows, unknown/stale states and the Stop row render the same rows on iOS and
 * Android. The Platform-inlined branches around this screen are visual only:
 * ListRowLayout draws its icon at 22pt on iOS vs 24pt on Android, and
 * SymbolView backs the same SF-symbol names with native glyphs on iOS vs the
 * Tabler mapping in AppSymbol.android.tsx on Android (every name used here is
 * mapped there: person.crop.circle, point.3.connected.trianglepath.dotted,
 * timer, stop.fill, person.fill.xmark, wifi.slash, exclamationmark.triangle,
 * arrow.clockwise, xmark). This file pins the iOS side: the exact icon names
 * the screen passes down, the row text, and the Stop flow, on both iPhone and
 * iPad insets (the screen itself never branches on device class; only outer
 * chrome padding does).
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { AppShareNetworkManagement, AppShareStatusRead } from "./appshareNetworkManagement";

const mocks = vi.hoisted(() => ({
  focus: null as (() => void) | null,
  management: null as unknown,
  insets: { top: 47, bottom: 34, left: 0, right: 0 },
}));

vi.mock("@react-navigation/native", () => ({
  useFocusEffect: (callback: () => void) => {
    mocks.focus = callback;
  },
}));

vi.mock("react-native", () => ({
  AccessibilityInfo: { announceForAccessibility: () => {} },
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove: () => {} }),
  },
  Platform: { OS: "ios" },
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => mocks.insets,
}));

vi.mock("../../../components/ui/AppActivityIndicator", () => ({
  AppActivityIndicator: () => null,
}));
vi.mock("../../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span data-testid="notice">{children}</span>,
}));
vi.mock("../../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button type="button" onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../../components/ui/ListRowLayout", () => ({
  ListRowLayout: ({ icon, label, detail }: { icon?: string; label: string; detail?: string }) => (
    <span data-icon={icon ?? ""}>{detail ? `${label}: ${detail}` : label}</span>
  ),
}));
vi.mock("../../../components/ui/RowPressable", () => ({
  RowPressable: ({ onPress, children }: { onPress: () => void; children?: ReactNode }) => (
    <button type="button" onClick={onPress}>
      {children}
    </button>
  ),
}));
vi.mock("../../../components/ui/ScreenScrollView", () => ({
  ScreenScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../components/SettingsScreen", () => ({
  SettingsScreen: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../components/SettingsSection", () => ({
  SettingsSection: ({
    title,
    footer,
    children,
  }: {
    title?: string;
    footer?: string;
    children?: ReactNode;
  }) => (
    <div>
      {title}
      {children}
      {footer}
    </div>
  ),
}));
vi.mock("./useAppShareNetworkManagement", () => ({
  useAppShareNetworkManagement: () => mocks.management,
}));

import { SettingsAppShareNetworkRouteScreen } from "./SettingsAppShareNetworkRouteScreen";

const SIGNED_IN = {
  kind: "status",
  status: {
    state: "running",
    account: null,
    name: null,
    accountSaved: null,
    autoStartConsent: null,
    canSignOut: null,
    signOutFailure: null,
    generation: null,
    lastLogout: undefined,
    path: {
      kind: "unknown",
      interface: "unknown",
      localAddress: null,
      peerAddress: null,
      stale: false,
      rttMs: null,
      sampleAgeMs: null,
      transport: "unknown",
    },
  },
} as const satisfies AppShareStatusRead;

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  let read: Promise<AppShareStatusRead> = Promise.resolve(SIGNED_IN);
  mocks.focus = null;
  mocks.insets = { top: 47, bottom: 34, left: 0, right: 0 };
  mocks.management = {
    isAvailable: () => true,
    readStatus: () => read,
    stop: async () => ({ kind: "stopped", status: { ...SIGNED_IN.status, state: "stopped" } }),
    signOut: async () => ({ kind: "unavailable" }),
  } satisfies AppShareNetworkManagement;

  const container = document.createElement("div");
  const root = createRoot(container);
  const text = () => container.textContent ?? "";
  const hasText = (value: string) => text().includes(value);
  const icons = () =>
    [...container.querySelectorAll("[data-icon]")].map(
      (item) => item.getAttribute("data-icon") ?? "",
    );
  return {
    setRead: (next: AppShareStatusRead) => {
      read = Promise.resolve(next);
    },
    text,
    hasText,
    icons,
    withInsets(insets: { top: number; bottom: number; left: number; right: number }) {
      mocks.insets = insets;
    },
    async mount() {
      await act(async () => root.render(<SettingsAppShareNetworkRouteScreen />));
    },
    async focus() {
      await act(async () => {
        mocks.focus?.();
      });
    },
    async click(label: string) {
      const target =
        [...container.querySelectorAll("button")].find((item) =>
          (item.textContent ?? "").includes(label),
        ) ?? null;
      if (!target) throw new Error(`missing button ${label}`);
      await act(async () => {
        target.click();
      });
    },
    async dispose() {
      await act(async () => root.unmount());
    },
  };
}

it("renders the iOS identity, path and transport rows with the shared SF-symbol names", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setRead({
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          stale: false,
          rttMs: 24,
          sampleAgeMs: 800,
          transport: "tcp",
        },
      },
    });
    await page.focus();
    // Identity row.
    expect(page.hasText("Signed in")).toBe(true);
    expect(page.icons()).toContain("person.crop.circle");
    // Path rows: the local path names both ends.
    expect(page.hasText("Connection path")).toBe(true);
    expect(page.hasText("Path: Local network")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);
    expect(page.icons()).toContain("point.3.connected.trianglepath.dotted");
    // Transport rows: exactly the native-measured sample.
    expect(page.hasText("Connection quality")).toBe(true);
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);
    expect(page.icons()).toContain("timer");
    // Stop row: the shared stop glyph, available while running.
    expect(page.icons()).toContain("stop.fill");
    expect(page.hasText("Stop AppShare Network")).toBe(true);
  } finally {
    await page.dispose();
  }
});

it("states unknown path facts explicitly and offers no Stop row without evidence", async () => {
  const page = setup();
  try {
    await page.mount();
    // An error state with no account evidence reads as unknown, like the
    // existing suite's unknown-account vector.
    page.setRead({
      kind: "status",
      status: { ...SIGNED_IN.status, state: "error" },
    });
    await page.focus();
    expect(page.hasText("Account state unknown")).toBe(true);
    expect(page.hasText("Path: Not reported")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("AppShare Network hasn't reported a connection path.")).toBe(true);
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.icons()).not.toContain("stop.fill");
  } finally {
    await page.dispose();
  }
});

it("withholds addresses for overlay and stale observations on iOS exactly as on Android", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setRead({
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "overlay",
          interface: "cellular",
          localAddress: null,
          peerAddress: null,
          stale: false,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    await page.focus();
    expect(page.hasText("Path: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.hasText("This device:")).toBe(false);

    page.setRead({
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "ethernet",
          localAddress: "10.0.0.5",
          peerAddress: "10.0.0.20",
          stale: true,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    await page.focus();
    expect(page.hasText("This path was observed earlier and may be out of date.")).toBe(true);
    expect(page.hasText("10.0.0.5")).toBe(false);
    expect(page.hasText("10.0.0.20")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("stops the network from the iOS Stop row and announces it", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setRead(SIGNED_IN);
    await page.focus();
    expect(page.icons()).toContain("stop.fill");
    await page.click("Stop AppShare Network");
    expect(page.hasText("AppShare Network is stopped.")).toBe(true);
  } finally {
    await page.dispose();
  }
});

it("renders the same iOS rows on iPad insets", async () => {
  const page = setup();
  try {
    // iPad portrait safe area: the screen content must not change with it.
    page.withInsets({ top: 24, bottom: 20, left: 0, right: 0 });
    await page.mount();
    page.setRead({
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          stale: false,
          rttMs: 24,
          sampleAgeMs: 800,
          transport: "tcp",
        },
      },
    });
    await page.focus();
    const pad = page.text();
    for (const row of [
      "Signed in",
      "Path: Local network",
      "Interface: Wi-Fi",
      "This device: 192.168.1.5",
      "Mac: 192.168.1.20",
      "Round trip: 24 ms",
      "Transport: TCP",
      "Stop AppShare Network",
    ]) {
      expect(pad.includes(row), row).toBe(true);
    }
    expect(page.icons()).toContain("stop.fill");
  } finally {
    await page.dispose();
  }
});
