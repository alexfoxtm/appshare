// @vitest-environment jsdom

/**
 * End-to-end coverage for the AppShare Network / Tailscale Settings screen.
 *
 * Every case starts from a native-shaped bridge payload (the exact JSON the
 * engine projection would emit), runs it through the real settings management
 * model with no real engine, and asserts on the rendered screen. The network
 * native module itself is the only seam that is faked.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { createAppShareNetworkManagement } from "./appshareNetworkManagement";

const mocks = vi.hoisted(() => ({
  focus: null as (() => void) | null,
  management: null as unknown,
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

vi.mock("../../navigation/useNavigationContentClearance", () => ({
  useNavigationContentClearance: () => 0,
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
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
  ListRowLayout: ({
    label,
    detail,
    description,
    icon,
  }: {
    label: string;
    detail?: string;
    description?: string;
    icon?: string;
  }) => (
    <span data-icon={icon ?? undefined}>
      {detail ? `${label}: ${detail}` : label}
      {description ? ` ${description}` : ""}
    </span>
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

const ACCOUNT = {
  account: "ada@example.com",
  name: "iPad",
  tailnet: "example.ts.net",
  displayName: "Ada iPad",
  selfID: "node-abc123",
} as const;

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  let payload: Record<string, unknown> = {};
  const statusBox: { emit: (() => void) | null } = { emit: null };
  mocks.focus = null;
  mocks.management = createAppShareNetworkManagement(() => ({
    call: async () => JSON.stringify({ ok: true, state: "running", ...payload }),
    addListener: (_event: string, listener: () => void) => {
      statusBox.emit = listener;
      return () => {
        statusBox.emit = null;
      };
    },
  }));

  const container = document.createElement("div");
  const root = createRoot(container);
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find((item) => item.textContent === label) ?? null;
  return {
    statusBox,
    setPayload: (next: Record<string, unknown>) => {
      payload = next;
    },
    button,
    hasText: (text: string) => (container.textContent ?? "").includes(text),
    rowByIcon: (icon: string) =>
      container.querySelector(`[data-icon="${icon}"]`)?.textContent ?? null,
    async mount() {
      await act(async () => root.render(<SettingsAppShareNetworkRouteScreen />));
    },
    async focus() {
      await act(async () => {
        mocks.focus?.();
      });
    },
    async emitStatus() {
      const emit = statusBox.emit;
      if (!emit) throw new Error("expected a status subscription");
      await act(async () => {
        emit();
      });
    },
    async dispose() {
      await act(async () => root.unmount());
    },
  };
}

it("renders a full native status end to end: identity, direct path, endpoint, RTT and transport", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setPayload({
      ...ACCOUNT,
      accountSaved: true,
      autoStartConsent: true,
      canSignOut: true,
      generation: 7,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        via: "direct",
        region: null,
        peerEndpoint: "192.0.2.20:41641",
        tailnetAddress: "100.64.0.9",
        stale: false,
        rttMs: 24,
        sampleAgeMs: 800,
        transport: "tcp",
      },
    });
    await page.focus();

    // Identity row: login, tailnet and device exactly as native reported them.
    const identity = page.rowByIcon("person.crop.circle");
    expect(identity).toContain("Signed in");
    expect(identity).toContain("ada@example.com");
    expect(identity).toContain("example.ts.net");
    expect(identity).toContain("Ada iPad");

    // Path section: the reported direct route and its facts.
    expect(page.hasText("Connection path")).toBe(true);
    expect(page.hasText("Path: Direct")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("Tailnet IP: 100.64.0.9")).toBe(true);
    expect(page.hasText("Peer endpoint: 192.0.2.20:41641")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);
    expect(page.hasText("Direct connection to your Mac on the same network.")).toBe(true);

    // Quality section: the measured sample, nothing estimated.
    expect(page.hasText("Connection quality")).toBe(true);
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);

    // Nothing missing, stale or inferred beyond what native reported.
    expect(page.hasText("Not reported")).toBe(false);
    expect(page.hasText("Unknown")).toBe(false);
    expect(page.hasText("Stale")).toBe(false);
    expect(page.hasText("DERP")).toBe(false);

    // Stop keeps its proper stop icon, not a checkbox or square.
    const stop = page.button("Stop AppShare Network");
    expect(stop).not.toBeNull();
    expect(stop?.querySelector('[data-icon]')?.getAttribute("data-icon")).toBe("stop.fill");
    expect(stop?.querySelector('[role="checkbox"]')).toBeNull();
  } finally {
    await page.dispose();
  }
});

it("renders an overlay-only status without inferring a route or leaking addresses", async () => {
  const page = setup();
  try {
    await page.mount();
    // Even if a future native reply attached overlay addresses, the managed
    // projection drops them and the screen never renders them.
    page.setPayload({
      ...ACCOUNT,
      generation: 8,
      path: {
        kind: "overlay",
        interface: "cellular",
        localAddress: "100.64.0.9",
        peerAddress: "100.64.0.10",
        via: "unknown",
        region: null,
        peerEndpoint: null,
        tailnetAddress: null,
        stale: false,
        rttMs: null,
        sampleAgeMs: null,
        transport: "unknown",
      },
    });
    await page.focus();

    const identity = page.rowByIcon("person.crop.circle");
    expect(identity).toContain("ada@example.com");
    expect(identity).toContain("example.ts.net");
    expect(identity).toContain("Ada iPad");

    expect(page.hasText("Path: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.hasText("Tailnet IP: Not reported")).toBe(true);
    expect(page.hasText("Peer endpoint: Not reported")).toBe(true);
    expect(page.hasText("Your Mac is reached through AppShare Network.")).toBe(true);

    // No route is ever inferred from the kind or the underlay.
    expect(page.hasText("Path: Direct")).toBe(false);
    expect(page.hasText("DERP")).toBe(false);
    // No overlay address leaks beyond the local detail rule.
    expect(page.hasText("100.64.0.9")).toBe(false);
    expect(page.hasText("100.64.0.10")).toBe(false);
    expect(page.hasText("This device:")).toBe(false);
    expect(page.hasText("Mac:")).toBe(false);
    // No sample and no named transport: the quality section stays hidden.
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("Round trip")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("renders a partial legacy reply with Unknown and Not reported, never a guess", async () => {
  const page = setup();
  try {
    await page.mount();
    // An old reply carries none of the newer fields: no path, tailnet,
    // display name, node id or generation.
    page.setPayload({ account: "ada@example.com" });
    await page.focus();

    const identity = page.rowByIcon("person.crop.circle");
    expect(identity).toContain("Signed in");
    expect(identity).toContain("ada@example.com");
    expect(identity).toContain("Unknown");

    expect(page.hasText("Path: Not reported")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("Tailnet IP: Not reported")).toBe(true);
    expect(page.hasText("Peer endpoint: Not reported")).toBe(true);
    expect(page.hasText("AppShare Network hasn't reported a connection path.")).toBe(true);

    expect(page.hasText("Path: Direct")).toBe(false);
    expect(page.hasText("DERP")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("Round trip")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("drops a stale generation whole: no old route, address or sample reaches the screen", async () => {
  const page = setup();
  try {
    await page.mount();
    // A record from a retired attempt still attaches its old facts; the
    // projection must drop them whole instead of describing the stale path.
    page.setPayload({
      ...ACCOUNT,
      generation: 5,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        via: "direct",
        region: null,
        peerEndpoint: "192.0.2.20:41641",
        tailnetAddress: "100.64.0.9",
        stale: true,
        rttMs: 24,
        sampleAgeMs: 800,
        transport: "tcp",
      },
    });
    await page.focus();

    const identity = page.rowByIcon("person.crop.circle");
    expect(identity).toContain("ada@example.com");

    expect(page.hasText("Path: Not reported")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("This path was observed earlier and may be out of date.")).toBe(true);

    expect(page.hasText("Path: Direct")).toBe(false);
    expect(page.hasText("192.168.1.5")).toBe(false);
    expect(page.hasText("192.168.1.20")).toBe(false);
    expect(page.hasText("192.0.2.20:41641")).toBe(false);
    expect(page.hasText("100.64.0.9")).toBe(false);
    expect(page.hasText("24 ms")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
    expect(page.hasText("Connection quality")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("refuses malformed tokens: no inferred route, no URL identity, no guessed transport", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setPayload({
      state: "running",
      account: "https://login.tailscale.com/a/secret",
      name: "iPad",
      tailnet: "example.ts.net",
      displayName: "Ada iPad",
      selfID: "node/abc:123",
      generation: 9,
      path: {
        kind: "overlay",
        interface: "token-abc",
        localAddress: "100.64.0.9",
        peerAddress: "100.64.0.10",
        stale: false,
        via: "relay",
        region: "FRA",
        peerEndpoint: "mac.local:41641",
        tailnetAddress: "100.64.0.9/32",
        rttMs: -5,
        sampleAgeMs: "800",
        transport: "quic",
      },
    });
    await page.focus();

    // A login URL is never an identity label; the malformed node id is refused.
    const identity = page.rowByIcon("person.crop.circle");
    expect(page.hasText("login.tailscale.com")).toBe(false);
    expect(identity).toContain("Unknown");
    expect(identity).toContain("example.ts.net");
    expect(identity).toContain("Ada iPad");
    expect(page.hasText("node/abc")).toBe(false);

    // The overlay kind is valid; every malformed fact around it is refused.
    expect(page.hasText("Path: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("Path: Direct")).toBe(false);
    expect(page.hasText("DERP")).toBe(false);
    expect(page.hasText("FRA")).toBe(false);
    expect(page.hasText("Peer endpoint: Not reported")).toBe(true);
    expect(page.hasText("Tailnet IP: Not reported")).toBe(true);
    expect(page.hasText("100.64.0.9")).toBe(false);
    expect(page.hasText("100.64.0.10")).toBe(false);
    expect(page.hasText("mac.local")).toBe(false);

    // An invalid half-sample drops the pair; an unnamed transport is never
    // guessed, so the quality section stays hidden.
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("Round trip")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("replaces the cached Wi-Fi path when a network-change event fires (Wi-Fi to cellular)", async () => {
  const page = setup();
  try {
    await page.mount();
    page.setPayload({
      ...ACCOUNT,
      generation: 7,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        via: "direct",
        stale: false,
        rttMs: 24,
        sampleAgeMs: 800,
        transport: "tcp",
      },
    });
    await page.focus();
    expect(page.hasText("Path: Direct")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    const identityOnWifi = page.rowByIcon("person.crop.circle");
    expect(identityOnWifi).toContain("ada@example.com");

    // The link hands over to cellular: native emits, the screen rereads, and
    // the cached Wi-Fi path is replaced instead of lingering.
    page.setPayload({
      ...ACCOUNT,
      generation: 8,
      path: {
        kind: "overlay",
        interface: "cellular",
        via: "unknown",
        stale: false,
        rttMs: null,
        sampleAgeMs: null,
        transport: "unknown",
      },
    });
    await page.emitStatus();

    expect(page.hasText("Path: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(false);
    expect(page.hasText("Path: Direct")).toBe(false);
    expect(page.hasText("192.168.1.5")).toBe(false);
    expect(page.hasText("192.168.1.20")).toBe(false);
    // The same account renders exactly as it did on Wi-Fi.
    expect(page.rowByIcon("person.crop.circle")).toBe(identityOnWifi);
  } finally {
    await page.dispose();
  }
});
