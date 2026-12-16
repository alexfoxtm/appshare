// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import {
  APP_SHARE_SAMPLE_FRESH_MS,
  createAppShareNetworkManagement,
  type AppShareNetworkManagement,
  type AppShareSignInResult,
  type AppShareSignOutResult,
  type AppShareStatusRead,
  type AppShareStopResult,
} from "./appshareNetworkManagement";

const mocks = vi.hoisted(() => ({
  confirm: vi.fn<(request: import("../../../components/ui/Dialog").ConfirmDialogRequest) => void>(),
  focus: null as (() => void) | null,
  blur: null as (() => void) | null,
  management: null as unknown,
  network: null as ((state: { type: string; isConnected: boolean }) => void) | null,
}));

vi.mock("../../../components/ui/Dialog", () => ({ confirm: mocks.confirm }));
vi.mock("@react-navigation/native", () => ({
  useFocusEffect: (callback: () => void | (() => void)) => {
    mocks.focus = () => {
      mocks.blur = callback() ?? null;
    };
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

vi.mock("expo-network", () => ({
  addNetworkStateListener: (listener: (state: { type: string; isConnected: boolean }) => void) => {
    mocks.network = listener;
    return {
      remove: () => {
        mocks.network = null;
      },
    };
  },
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
  AppText: ({ children, selectable }: { children?: ReactNode; selectable?: boolean }) => (
    <span data-testid={selectable ? "value" : "notice"}>{children}</span>
  ),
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
    meta,
    description,
    icon,
    labelAccessibilityRole,
    labelAccessibilityLiveRegion,
  }: {
    label: string;
    detail?: string;
    meta?: ReactNode;
    description?: string;
    icon?: string;
    labelAccessibilityRole?: "header";
    labelAccessibilityLiveRegion?: "polite" | "assertive";
  }) => (
    <span data-icon={icon ?? undefined}>
      <span data-label role={labelAccessibilityRole} aria-live={labelAccessibilityLiveRegion}>
        {label}
      </span>
      {detail ? `: ${detail}` : ""}
      {description ? ` ${description}` : ""}
      {meta ? <>: {meta}</> : null}
    </span>
  ),
}));
vi.mock("../../../components/ui/RowPressable", () => ({
  RowPressable: ({
    onPress,
    children,
    accessibilityLabel,
    accessibilityState,
    disabled,
  }: {
    onPress: () => void;
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { disabled?: boolean; busy?: boolean };
    disabled?: boolean;
  }) => (
    <button
      type="button"
      aria-label={accessibilityLabel}
      aria-busy={accessibilityState?.busy}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      disabled={disabled}
      onClick={onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../../components/ui/ScreenScrollView", () => ({
  ScreenScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
// The page only asks whether the Duo rail owns the right band; the real rail
// and its geometry are pinned in DuoEdgeRail.test.tsx.
vi.mock("../../../components/ui/DuoEdgeRail", () => ({ useDuoEdgeRail: () => false }));
vi.mock("../components/SettingsScreen", () => ({
  SettingsScreen: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../components/SettingsSection", () => ({
  SettingsSection: ({
    title,
    footer,
    footerAccessibilityLiveRegion,
    children,
  }: {
    title?: string;
    footer?: string;
    footerAccessibilityLiveRegion?: "polite" | "assertive";
    children?: ReactNode;
  }) => (
    <div>
      {title}
      {children}
      {footer ? (
        <span data-testid="section-footer" aria-live={footerAccessibilityLiveRegion}>
          {footer}
        </span>
      ) : null}
    </div>
  ),
}));
vi.mock("./useAppShareNetworkManagement", () => ({
  useAppShareNetworkManagement: () => mocks.management,
}));

import { SettingsAppShareNetworkRouteScreen } from "./SettingsAppShareNetworkRouteScreen";

type Deferred<T> = { readonly promise: Promise<T>; readonly resolve: (value: T) => void };

function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}

const SIGNED_IN = {
  kind: "status",
  status: {
    state: "running",
    account: null,
    name: null,
    tailnet: null,
    displayName: null,
    selfID: null,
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
      via: "unknown",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
      stale: false,
      rttMs: null,
      sampleAgeMs: null,
      transport: "unknown",
    },
  },
} as const satisfies AppShareStatusRead;

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const reads = [
    deferred<AppShareStatusRead>(),
    deferred<AppShareStatusRead>(),
    deferred<AppShareStatusRead>(),
  ];
  const logout = deferred<AppShareSignOutResult>();
  let readIndex = 0;
  let logoutCalls = 0;
  let disposed = false;
  mocks.focus = null;
  mocks.blur = null;
  mocks.network = null;
  mocks.management = {
    isAvailable: () => true,
    readStatus: () => {
      const next = reads[readIndex];
      readIndex += 1;
      if (!next) throw new Error("unexpected status read");
      return next.promise;
    },
    signOut: () => {
      logoutCalls += 1;
      return logout.promise;
    },
  } satisfies AppShareNetworkManagement;

  const container = document.createElement("div");
  const root = createRoot(container);
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (item) => item.getAttribute("aria-label") === label || item.textContent === label,
    ) ?? null;
  const notice = () => container.querySelector('[data-testid="notice"]')?.textContent ?? null;
  const labelState = (text: string) => {
    const label = [...container.querySelectorAll("[data-label]")].find(
      (item) => item.textContent === text,
    );
    return label
      ? { role: label.getAttribute("role"), live: label.getAttribute("aria-live") }
      : null;
  };
  const footerLive = (text: string) =>
    [...container.querySelectorAll('[data-testid="section-footer"]')]
      .find((item) => item.textContent === text)
      ?.getAttribute("aria-live") ?? null;
  const buttons = () =>
    [...container.querySelectorAll("button")].map((item) => item.textContent ?? "");
  return {
    reads,
    logout,
    readCalls: () => readIndex,
    logoutCalls: () => logoutCalls,
    button,
    buttons,
    notice,
    labelState,
    footerLive,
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
    async blur() {
      await act(async () => {
        mocks.blur?.();
        mocks.blur = null;
      });
    },
    async network(state: { readonly type: string; readonly isConnected: boolean }) {
      await act(async () => {
        mocks.network?.(state);
      });
    },
    async click(label: string) {
      const target = button(label);
      if (!target) throw new Error(`missing button ${label}`);
      await act(async () => {
        target.click();
      });
    },
    async deliver<T>(item: Deferred<T>, value: T) {
      await act(async () => {
        item.resolve(value);
        await item.promise;
      });
    },
    async dispose() {
      if (disposed) return;
      disposed = true;
      await act(async () => root.unmount());
    },
  };
}

it("does not sign out a replacement account through an earlier confirmation", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    await page.click("Sign Out");
    const prompt = mocks.confirm.mock.lastCall?.[0];
    expect(prompt?.destructive).toBe(true);
    expect(page.logoutCalls()).toBe(0);
    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, account: "other@example.com" },
    });
    await act(async () => prompt?.onConfirm());
    expect(page.logoutCalls()).toBe(0);
  } finally {
    await page.dispose();
  }
});

it("keeps a ticketless pending recovery when a focus refresh begun during logout lands late", async () => {
  const page = setup();
  try {
    await page.mount();

    // Initial focus read: a signed-in Apple account.
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    expect(page.button("Sign Out")).not.toBeNull();

    // Logout is held.
    await page.click("Sign Out");
    await act(async () => mocks.confirm.mock.lastCall?.[0].onConfirm());

    // Focus refresh begins while logout is still in flight; its read is held.
    await page.focus();

    // Logout settles as ticketless pending, with no status attached.
    await page.deliver(page.logout, {
      kind: "pending",
      generation: null,
      status: null,
    });
    expect(page.button("Check status")).not.toBeNull();

    // The older refresh read lands after the settlement.
    await page.deliver(page.reads[1]!, SIGNED_IN);
    // It must not consume the ticket, re-offer Sign Out or show Unavailable.
    expect(page.button("Check status")).not.toBeNull();
    expect(page.button("Sign Out")).toBeNull();
    expect(page.hasText("Unavailable")).toBe(false);
    expect(page.hasText("Checking AppShare Network…")).toBe(false);
    expect(page.hasText("Signed in")).toBe(true);
    // The pending notice is untouched: the stale read settled nothing.
    expect(page.notice()).toBe(
      "AppShare Network is still finishing. Check the status before trying again.",
    );

    // Only a newly initiated post-settlement read recovers it, as unconfirmed.
    await page.click("Check status");
    await page.deliver(page.reads[2]!, SIGNED_IN);
    expect(page.button("Check status")).toBeNull();
    expect(page.button("Sign Out")).not.toBeNull();
    expect(page.notice()).toBe("Couldn't confirm the sign-out. Check the account state.");

    expect(page.readCalls()).toBe(3);
    expect(page.logoutCalls()).toBe(1);
  } finally {
    await page.dispose();
  }
});

it("offers sign-out for an unknown account and displays a later account apart from the exact logout warning", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        autoStartConsent: true,
        canSignOut: true,
      },
    });
    expect(page.hasText("Account state unknown")).toBe(true);
    await page.click("Sign Out");
    await act(async () => mocks.confirm.mock.lastCall?.[0].onConfirm());
    await page.deliver(page.logout, { kind: "pending", generation: 10, status: null });

    await page.click("Check status");
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        generation: 11,
        accountSaved: true,
        lastLogout: {
          kind: "removed",
          generation: 10,
          removal: { marker: "remote-revocation-unconfirmed", remoteRevoked: false },
        },
      },
    });
    expect(page.button("Check status")).toBeNull();
    expect(page.button("Sign Out")).not.toBeNull();
    expect(page.hasText("Signed in")).toBe(true);
    expect(page.notice()).toBe(
      "The sign-out completed on this device. Remote sign-out couldn't be confirmed.",
    );
    expect(page.readCalls()).toBe(2);
    expect(page.logoutCalls()).toBe(1);
  } finally {
    await page.dispose();
  }
});

it("reads the engine after Cancel and ignores the old sign-in completion", async () => {
  const page = setup();
  const signIn = deferred<AppShareSignInResult>();
  const cancel = vi.fn();
  const engine = mocks.management as AppShareNetworkManagement;
  mocks.management = {
    ...engine,
    beginSignIn: () => ({ requestId: "first", cancel, result: signIn.promise }),
    stop: async () => ({ kind: "stopped", status: null }),
  } satisfies AppShareNetworkManagement;
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "stopped" },
    });
    await page.click("Sign In");
    await page.click("Cancel");
    expect(cancel).toHaveBeenCalledTimes(1);
    expect(page.readCalls()).toBe(2);
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "starting" },
    });
    expect(page.button("Stop AppShare Network")).not.toBeNull();
    await page.deliver(signIn, { kind: "connected" });
    expect(page.readCalls()).toBe(2);
    expect(page.button("Stop AppShare Network")).not.toBeNull();
    expect(page.hasText("AppShare Network is connected.")).toBe(false);
    expect(page.logoutCalls()).toBe(0);
  } finally {
    await page.dispose();
  }
});

it("never claims a sign-in success over a later failed read", async () => {
  const page = setup();
  const signIn = deferred<AppShareSignInResult>();
  const engine = mocks.management as AppShareNetworkManagement;
  mocks.management = {
    ...engine,
    beginSignIn: () => ({ requestId: "one", cancel: () => {}, result: signIn.promise }),
  } satisfies AppShareNetworkManagement;
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "stopped" },
    });
    await page.click("Sign In");
    // The sign-in settles connected, but the read it triggers has failed:
    // the later read supersedes the success phase instead of being overridden.
    await page.deliver(signIn, { kind: "connected" });
    await page.deliver(page.reads[1]!, { kind: "failed", code: "invalid-reply" });
    expect(page.hasText("AppShare Network is connected.")).toBe(false);
    expect(page.hasText("Couldn't read the account")).toBe(true);
    expect(page.button("Try again")).not.toBeNull();
  } finally {
    await page.dispose();
  }
});

it("shows the observed path and withholds addresses for overlay or stale observations", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: false,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Connection path")).toBe(true);
    expect(page.hasText("Connection: Local network")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);

    // The overlay path is managed by AppShare Network: no address rows.
    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "overlay",
          interface: "cellular",
          localAddress: null,
          peerAddress: null,
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: false,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Connection: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.hasText("192.168.1.5")).toBe(false);

    // A stale observation says so and stops claiming addresses.
    await page.focus();
    await page.deliver(page.reads[2]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "ethernet",
          localAddress: "10.0.0.5",
          peerAddress: "10.0.0.20",
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: true,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Open a saved Mac to check the connection.")).toBe(true);
    expect(page.hasText("Connection: Not confirmed")).toBe(true);
    expect(page.hasText("Interface: Ethernet")).toBe(false);
    expect(page.hasText("10.0.0.5")).toBe(false);
    expect(page.hasText("10.0.0.20")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("states the path as unavailable when native reports no observation", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    expect(page.hasText("Connection: No Mac connection reported")).toBe(true);
    expect(
      page.hasText(
        "Open a saved Mac or add one. Can’t connect? Wake your Mac and check both accounts.",
      ),
    ).toBe(true);
    // No placeholder rows for facts native never reported.
    expect(page.hasText("Interface")).toBe(false);
    expect(page.hasText("Peer endpoint")).toBe(false);
    expect(page.hasText("Tailnet IP")).toBe(false);
    expect(page.hasText("Not reported")).toBe(false);
    expect(page.hasText("Unknown")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("shows only native-measured latency and clears it when the engine generation changes", async () => {
  const page = setup();
  // A real management model over native-shaped bridge replies: the UI is
  // asserted on what the native status actually reported, projection included.
  let reply: Record<string, unknown> = {};
  mocks.management = createAppShareNetworkManagement(() => ({
    call: async () =>
      JSON.stringify({
        ok: true,
        state: "running",
        peers: [],
        name: null,
        account: null,
        remoteRevoked: false,
        accountSaved: null,
        autoStartConsent: null,
        canSignOut: null,
        failure: null,
        generation: 4,
        lastLogout: null,
        ...reply,
      }),
  }));
  try {
    await page.mount();

    // Fresh sample from the measured local session open.
    reply = {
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
    };
    await page.focus();
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);
    expect(page.hasText("Stale")).toBe(false);

    // The engine generation changed. Native marks the old record stale; even
    // if it still attaches the old sample, nothing from it may survive.
    reply = {
      generation: 5,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: true,
        rttMs: 24,
        sampleAgeMs: 800,
        transport: "tcp",
      },
    };
    await page.focus();
    expect(page.hasText("24 ms")).toBe(false);
    expect(page.hasText("800 ms")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
    expect(page.hasText("Connection quality")).toBe(false);

    // A regressed age is not an ordered sample: the pair is dropped whole.
    reply = {
      generation: 6,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: false,
        rttMs: 31,
        sampleAgeMs: -1,
        transport: "udp",
      },
    };
    await page.focus();
    expect(page.hasText("31 ms")).toBe(false);
    expect(page.hasText("Transport: UDP")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);

    // An already-expired arrival projects exactly like a fresh sample that
    // aged out while idle: stale with no sample, no LAN addresses, and no
    // route claim. The overlay address is never rendered either way.
    reply = {
      generation: 6,
      path: {
        kind: "overlay",
        interface: "cellular",
        localAddress: "100.64.0.9",
        peerAddress: "100.64.0.10",
        stale: false,
        rttMs: 40,
        sampleAgeMs: 120_000,
        transport: "udp",
      },
    };
    await page.focus();
    expect(page.hasText("Connection: Not confirmed")).toBe(true);
    expect(page.hasText("Open a saved Mac to check the connection.")).toBe(true);
    expect(page.hasText("Round trip")).toBe(false);
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("40 ms")).toBe(false);
    expect(page.hasText("2 min")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
    expect(page.hasText("100.64.0.9")).toBe(false);
    expect(page.hasText("100.64.0.10")).toBe(false);

    // The same holds for a local arrival: an already-expired sample hides the
    // LAN addresses, exactly as the idle timer does for a fresh sample.
    reply = {
      generation: 6,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: false,
        rttMs: 40,
        sampleAgeMs: 120_000,
        transport: "udp",
      },
    };
    await page.focus();
    expect(page.hasText("Connection: Not confirmed")).toBe(true);
    expect(page.hasText("Open a saved Mac to check the connection.")).toBe(true);
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("40 ms")).toBe(false);
    expect(page.hasText("192.168.1.5")).toBe(false);
    expect(page.hasText("192.168.1.20")).toBe(false);

    // No transport reported: Unknown, never a guessed TCP or UDP.
    reply = {
      generation: 7,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: false,
        rttMs: 18,
        sampleAgeMs: 400,
      },
    };
    await page.focus();
    expect(page.hasText("Round trip: 18 ms")).toBe(true);
    expect(page.hasText("Transport: Unknown")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(false);
    expect(page.hasText("Transport: UDP")).toBe(false);

    // A native path with no sample at all stays explicitly unavailable.
    reply = {
      generation: 7,
      path: {
        kind: "overlay",
        interface: "cellular",
        localAddress: null,
        peerAddress: null,
        stale: false,
      },
    };
    await page.focus();
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("Round trip")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("expires a shown sample at the freshness window, re-arms on refresh and cancels on blur", async () => {
  vi.useFakeTimers();
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: false,
          rttMs: 24,
          sampleAgeMs: 800,
          transport: "tcp",
        },
      },
    });
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);
    expect(page.hasText("Connection: Local network")).toBe(true);

    // One millisecond short of the window the reported sample still stands.
    await act(async () => {
      vi.advanceTimersByTime(APP_SHARE_SAMPLE_FRESH_MS - 800 - 1);
    });
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);

    // Crossing it drops the sample and the addresses; the path reads stale.
    await act(async () => {
      vi.advanceTimersByTime(1);
    });
    expect(page.hasText("800 ms")).toBe(false);
    expect(page.hasText("Connection quality")).toBe(false);
    expect(page.hasText("This device: 192.168.1.5")).toBe(false);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(false);
    expect(page.hasText("Connection: Not confirmed")).toBe(true);
    expect(page.hasText("Open a saved Mac to check the connection.")).toBe(true);

    // A refresh is a new observation: the display is fresh again and the
    // expired one's timer is gone.
    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: false,
          rttMs: 20,
          sampleAgeMs: 300,
          transport: "tcp",
        },
      },
    });
    expect(page.hasText("Sample age: 300 ms ago")).toBe(true);
    expect(page.hasText("Round trip: 20 ms")).toBe(true);
    expect(page.hasText("Connection: Local network")).toBe(true);
    expect(page.hasText("Not confirmed")).toBe(false);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);

    // Past the first deadline again: only the refreshed observation's own
    // deadline may expire it, so nothing flips here.
    await act(async () => {
      vi.advanceTimersByTime(1_000);
    });
    expect(page.hasText("Sample age: 300 ms ago")).toBe(true);
    expect(page.hasText("Connection: Local network")).toBe(true);

    // Its own deadline still does.
    await act(async () => {
      vi.advanceTimersByTime(APP_SHARE_SAMPLE_FRESH_MS - 300 - 1_000);
    });
    expect(page.hasText("300 ms")).toBe(false);
    expect(page.hasText("Connection: Not confirmed")).toBe(true);

    // A blur cancels the pending expiry: time passing off screen never flips
    // the display, and no timer is left behind.
    await page.focus();
    await page.deliver(page.reads[2]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          kind: "local",
          interface: "wifi",
          localAddress: "192.168.1.5",
          peerAddress: "192.168.1.20",
          via: "unknown",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
          stale: false,
          rttMs: 18,
          sampleAgeMs: 200,
          transport: "tcp",
        },
      },
    });
    expect(page.hasText("Sample age: 200 ms ago")).toBe(true);
    expect(vi.getTimerCount()).toBe(1);
    await page.blur();
    expect(vi.getTimerCount()).toBe(0);
    await act(async () => {
      vi.advanceTimersByTime(APP_SHARE_SAMPLE_FRESH_MS);
    });
    expect(page.hasText("Sample age: 200 ms ago")).toBe(true);

    // Unmounting leaves nothing scheduled either.
    await page.dispose();
    expect(vi.getTimerCount()).toBe(0);
  } finally {
    await page.dispose();
    vi.useRealTimers();
  }
});

it("renders one deterministic account identity on Wi-Fi and on cellular", async () => {
  const page = setup();
  try {
    await page.mount();
    const identified = (pathInterface: "wifi" | "cellular"): AppShareStatusRead => ({
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "running",
        account: "ada@example.com",
        name: "iPad",
        tailnet: "example.ts.net",
        displayName: "Ada iPad",
        selfID: "node-abc123",
        path: { ...SIGNED_IN.status.path, kind: "overlay", interface: pathInterface },
      },
    });
    await page.focus();
    await page.deliver(page.reads[0]!, identified("wifi"));
    const onWifi = page.rowByIcon("person.crop.circle");
    expect(onWifi).toContain("ada@example.com · example.ts.net");
    expect(onWifi).toContain("This device · Ada iPad");
    expect(page.hasText("has this device's sign-in")).toBe(false);

    // The handover to cellular reports the same identity under a new
    // underlay: the account row must read exactly as it did on Wi-Fi.
    await page.focus();
    await page.deliver(page.reads[1]!, identified("cellular"));
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.rowByIcon("person.crop.circle")).toBe(onWifi);
    expect(page.hasText("ada@example.com")).toBe(true);

    // Tailnet-only fallback: no orphan separator or Unknown, and the generic
    // host token becomes the product spelling instead of masking the device.
    await page.focus();
    await page.deliver(page.reads[2]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        account: null,
        tailnet: "example.ts.net",
        displayName: null,
        name: "iphone",
        selfID: "node-abc123",
      },
    });
    const tailnetOnly = page.rowByIcon("person.crop.circle");
    expect(tailnetOnly).toContain("Tailnet · example.ts.net");
    expect(tailnetOnly).toContain("This device · iPhone");
    expect(tailnetOnly).not.toContain("Unknown");
    expect(tailnetOnly).not.toContain("node-abc123");
    expect(tailnetOnly).not.toContain("· ·");
    expect(page.hasText("Connected to AppShare Network.")).toBe(true);
  } finally {
    await page.dispose();
  }
});

it("keeps the generated node hostname out of the account row", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        account: "Unknown",
        tailnet: "example.ts.net",
        displayName: "iphone",
        name: "appshare-ipad-iphone-0123456789abcdef",
        selfID: "node-abc123",
      },
    });
    const row = page.rowByIcon("person.crop.circle");
    expect(row).toContain("Tailnet · example.ts.net");
    expect(row).toContain("This device · iPhone");
    expect(row).not.toContain("appshare-ipad-iphone");
    expect(row).not.toContain("Unknown");
  } finally {
    await page.dispose();
  }
});

it("rereads on a native status event so a link change replaces the cached path", async () => {
  const page = setup();
  const statusBox: { emit: (() => void) | null } = { emit: null };
  const base = mocks.management as AppShareNetworkManagement;
  mocks.management = {
    ...base,
    subscribeStatus: (listener: () => void) => {
      statusBox.emit = listener;
      return () => {
        statusBox.emit = null;
      };
    },
  };
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: { ...SIGNED_IN.status.path, kind: "local", interface: "wifi" },
      },
    });
    expect(page.hasText("Connection: Local network")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);

    // The link hands over to cellular: native emits, the screen rereads, and
    // the cached Wi-Fi path is replaced instead of lingering.
    const emitStatus = statusBox.emit;
    if (!emitStatus) throw new Error("expected a status subscription");
    emitStatus();
    expect(page.readCalls()).toBe(2);
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: { ...SIGNED_IN.status.path, kind: "overlay", interface: "cellular" },
      },
    });
    expect(page.hasText("Connection: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Cellular")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("shows the reported route and never infers relay or direct", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          ...SIGNED_IN.status.path,
          kind: "overlay",
          interface: "cellular",
          via: "derp",
          region: "fra",
          peerEndpoint: "192.0.2.20:41641",
          tailnetAddress: "100.64.0.9",
        },
      },
    });
    expect(page.hasText("Connection: DERP relay")).toBe(true);
    expect(page.hasText("fra")).toBe(true);
    expect(page.hasText("Peer endpoint: 192.0.2.20:41641")).toBe(true);
    expect(page.hasText("Tailnet IP: 100.64.0.9")).toBe(true);

    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          ...SIGNED_IN.status.path,
          kind: "local",
          interface: "wifi",
          via: "direct",
          region: null,
          peerEndpoint: null,
          tailnetAddress: null,
        },
      },
    });
    expect(page.hasText("Connection: Local network · Direct")).toBe(true);

    // A path with no reported route claims no route: no Direct, no DERP.
    await page.focus();
    await page.deliver(page.reads[2]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: { ...SIGNED_IN.status.path, kind: "local", interface: "wifi" },
      },
    });
    expect(page.hasText("Connection: Local network")).toBe(true);
    expect(page.hasText("Connection: Direct")).toBe(false);
    expect(page.hasText("DERP relay")).toBe(false);
    expect(page.hasText("Peer endpoint")).toBe(false);
    expect(page.hasText("Tailnet IP")).toBe(false);
  } finally {
    await page.dispose();
  }
});

function withEngineActions(overrides: Partial<AppShareNetworkManagement> = {}) {
  const engine = mocks.management as AppShareNetworkManagement;
  mocks.management = {
    ...engine,
    beginSignIn: () => ({
      requestId: "test",
      cancel: () => {},
      result: Promise.resolve<AppShareSignInResult>({ kind: "cancelled" }),
    }),
    stop: async () => ({ kind: "stopped", status: null }),
    ...overrides,
  } satisfies AppShareNetworkManagement;
}

it("states checking as a live header with no action", async () => {
  const page = setup();
  // Real engine actions exist; checking still offers none.
  withEngineActions();
  try {
    await page.mount();
    expect(page.labelState("Checking AppShare Network…")).toEqual({
      role: "header",
      live: "polite",
    });
    expect(page.buttons()).toEqual([]);
  } finally {
    await page.dispose();
  }
});

it("states an unavailable build once, as a live header and detail, with no action", async () => {
  const page = setup();
  // Real engine actions exist; an unavailable build still offers none.
  withEngineActions();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, { kind: "unavailable" });
    expect(page.labelState("Unavailable")).toEqual({ role: "header", live: "polite" });
    expect(page.footerLive("AppShare Network isn't available in this build.")).toBe("polite");
    expect(page.buttons()).toEqual([]);
  } finally {
    await page.dispose();
  }
});

it("states an unreadable account and retries it on demand", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, { kind: "failed", code: "invalid-reply" });
    expect(page.labelState("Couldn't read the account")).toEqual({
      role: "header",
      live: "polite",
    });
    expect(page.footerLive("AppShare Network didn't report the account state.")).toBe("polite");
    expect(page.buttons()).toEqual(["Try again"]);
    await page.click("Try again");
    expect(page.readCalls()).toBe(2);
  } finally {
    await page.dispose();
  }
});

it("keeps only Check status when a pending sign-out read is unreadable", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    await page.click("Sign Out");
    await act(async () => mocks.confirm.mock.lastCall?.[0].onConfirm());
    await page.deliver(page.logout, { kind: "pending", generation: 10, status: null });
    expect(page.buttons()).toEqual(["Check status"]);

    // The recovery read is unreadable: the ticket is kept and reread only
    // through Check status, never through a second generic Try again.
    await page.click("Check status");
    await page.deliver(page.reads[1]!, { kind: "failed", code: "invalid-reply" });
    expect(page.labelState("Couldn't read the account")).toEqual({
      role: "header",
      live: "polite",
    });
    expect(page.buttons()).toEqual(["Check status"]);
    expect(page.button("Try again")).toBeNull();
    expect(page.notice()).toBe("Couldn't read the account. Try again.");

    // Check status stays the one recovery action and rereads again.
    await page.click("Check status");
    expect(page.readCalls()).toBe(3);
  } finally {
    await page.dispose();
  }
});

it("states a signed-out device and offers only Sign In, never Stop", async () => {
  const page = setup();
  withEngineActions();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "needsLogin", accountSaved: false },
    });
    expect(page.labelState("Not signed in")).toEqual({ role: "header", live: "polite" });
    expect(page.footerLive("For remote access, use the same account as your Mac.")).toBe("polite");
    expect(page.buttons()).toEqual(["Sign In"]);
    expect(page.hasText("Stop AppShare Network")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("states a stopped engine while signed in and offers Start", async () => {
  const page = setup();
  withEngineActions();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        account: "ada@example.com",
        tailnet: "example.ts.net",
        accountSaved: true,
      },
    });
    expect(page.labelState("Signed in")).toEqual({ role: "header", live: "polite" });
    expect(page.footerLive("Start AppShare Network for remote access.")).toBe("polite");
    expect(page.button("Start")).not.toBeNull();
    expect(page.button("Sign In")).toBeNull();
  } finally {
    await page.dispose();
  }
});

it("matches a stopped footer to the action actually offered", async () => {
  const page = setup();
  withEngineActions();
  try {
    await page.mount();
    await page.focus();
    // A cancelled first sign-in leaves the engine stopped with no account:
    // the button is Sign In, so the footer must not tell the user to Start.
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "stopped", accountSaved: false },
    });
    expect(page.footerLive("For remote access, use the same account as your Mac.")).toBe("polite");
    expect(page.hasText("Start it to connect")).toBe(false);
    expect(page.button("Sign In")).not.toBeNull();

    // With a saved account the same state offers Start, and the footer says so.
    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        account: "ada@example.com",
        tailnet: "example.ts.net",
        accountSaved: true,
      },
    });
    expect(page.footerLive("Start AppShare Network for remote access.")).toBe("polite");
    expect(page.button("Start")).not.toBeNull();
    expect(page.button("Sign In")).toBeNull();
  } finally {
    await page.dispose();
  }
});

it("does not tell a stopped device to Start when no Start action exists", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        account: "ada@example.com",
        tailnet: "example.ts.net",
        accountSaved: true,
      },
    });
    expect(page.footerLive("AppShare Network is stopped.")).toBe("polite");
    expect(page.hasText("Start it to connect")).toBe(false);
    expect(page.button("Start")).toBeNull();
  } finally {
    await page.dispose();
  }
});

it("states an engine error honestly and retries it instead of claiming a cause", async () => {
  // A taken port or a down tunnel both reach JS as the engine's error state:
  // native reports no cause, so the screen must not name one.
  const page = setup();
  withEngineActions();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, state: "error" },
    });
    expect(page.labelState("Account state unknown")).toEqual({
      role: "header",
      live: "polite",
    });
    expect(page.footerLive("AppShare Network reported an error.")).toBe("polite");
    expect(page.buttons()).toEqual(["Try again"]);
    expect(page.hasText("port in use")).toBe(false);
    expect(page.hasText("VPN")).toBe(false);
    expect(page.hasText("relay")).toBe(false);

    // A signed-in error still retries; it never falls back to Start or Sign In.
    await page.focus();
    await page.deliver(page.reads[1]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        state: "error",
        account: "ada@example.com",
        tailnet: "example.ts.net",
        accountSaved: true,
      },
    });
    expect(page.button("Try again")).not.toBeNull();
    expect(page.button("Start")).toBeNull();
    expect(page.button("Sign In")).toBeNull();
  } finally {
    await page.dispose();
  }
});

it("marks a stale path as unconfirmed and never as relay or direct", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          ...SIGNED_IN.status.path,
          kind: "local",
          interface: "wifi",
          via: "derp",
          region: "fra",
          stale: true,
        },
      },
    });
    expect(page.hasText("Connection: Not confirmed")).toBe(true);
    expect(page.hasText("Connection: DERP")).toBe(false);
    expect(page.hasText("fra")).toBe(false);
    expect(page.hasText("Connection: Direct")).toBe(false);
    expect(page.footerLive("Open a saved Mac to check the connection.")).toBe("polite");
  } finally {
    await page.dispose();
  }
});

it("withholds every stale or expired route diagnostic, not only the addresses", async () => {
  const page = setup();
  const endpoint = "[2001:db8:1234:5678:9abc:def0:1234:5678]:41641";
  const path = {
    ...SIGNED_IN.status.path,
    kind: "local",
    interface: "wifi",
    via: "derp",
    region: "retired-region",
    peerEndpoint: endpoint,
    tailnetAddress: "100.64.0.10",
    localAddress: "192.0.2.10",
    peerAddress: "192.0.2.20",
    stale: false,
    rttMs: 20,
    sampleAgeMs: 10,
    transport: "tcp",
  } as const;
  const facts = [
    path.region,
    path.peerEndpoint,
    path.tailnetAddress,
    path.localAddress,
    path.peerAddress,
    "Connection quality",
    "Interface: Wi-Fi",
  ];
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: { ...SIGNED_IN.status, path },
    });
    for (const fact of facts) expect(page.hasText(fact), fact).toBe(true);

    // Already past the freshness window on arrival, then flagged stale by
    // native: neither may keep a diagnostic the projection dropped.
    const changes = [{ sampleAgeMs: APP_SHARE_SAMPLE_FRESH_MS + 1 }, { stale: true }];
    for (const [index, change] of changes.entries()) {
      await page.focus();
      await page.deliver(page.reads[index + 1]!, {
        kind: "status",
        status: { ...SIGNED_IN.status, path: { ...path, ...change } },
      });
      for (const fact of facts) expect(page.hasText(fact), fact).toBe(false);
      expect(page.hasText("Connection: Not confirmed")).toBe(true);
      expect(page.hasText("Peer endpoint")).toBe(false);
      expect(page.hasText("Tailnet IP")).toBe(false);
    }
  } finally {
    await page.dispose();
  }
});

it("states a missing peer path as unavailable with no inferred route", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    expect(page.hasText("Connection: No Mac connection reported")).toBe(true);
    expect(
      page.footerLive(
        "Open a saved Mac or add one. Can’t connect? Wake your Mac and check both accounts.",
      ),
    ).toBe("polite");
    // Absent facts are omitted, not repeated as placeholders.
    expect(page.hasText("Peer endpoint")).toBe(false);
    expect(page.hasText("Tailnet IP")).toBe(false);
    expect(page.hasText("Not reported")).toBe(false);
    expect(page.hasText("Direct")).toBe(false);
    expect(page.hasText("DERP")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("stops with an enclosed Stop mark, one guarded operation and no checkbox semantics", async () => {
  const page = setup();
  const held = deferred<AppShareStopResult>();
  let stopCalls = 0;
  withEngineActions({
    stop: () => {
      stopCalls += 1;
      return held.promise;
    },
  });
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, {
      kind: "status",
      status: {
        ...SIGNED_IN.status,
        path: {
          ...SIGNED_IN.status.path,
          kind: "overlay",
          interface: "cellular",
          via: "derp",
          region: "fra",
          peerEndpoint: "192.0.2.20:41641",
        },
      },
    });
    const stop = page.button("Stop AppShare Network");
    expect(stop).not.toBeNull();
    // The enclosed mark, not a bare square and not a checkbox.
    expect(stop?.querySelector("[data-icon]")?.getAttribute("data-icon")).toBe("stop.circle.fill");
    expect(stop?.querySelector('[role="checkbox"]')).toBeNull();
    // The row keeps its visible and accessible name.
    expect(stop?.getAttribute("aria-label")).toBe("Stop AppShare Network");
    expect(page.hasText("Stop AppShare Network")).toBe(true);

    // Activating twice against a held engine sends exactly one stop.
    await page.click("Stop AppShare Network");
    expect(stopCalls).toBe(1);
    const busy = page.button("Stop AppShare Network");
    expect(busy?.getAttribute("aria-busy")).toBe("true");
    expect(busy?.hasAttribute("disabled")).toBe(true);
    await page.click("Stop AppShare Network");
    expect(stopCalls).toBe(1);
    expect(page.logoutCalls()).toBe(0);

    // A confirmed stop keeps the saved account, offers Start and drops the
    // old overlay facts from the applied status.
    await page.deliver(held, {
      kind: "stopped",
      status: {
        ...SIGNED_IN.status,
        state: "stopped",
        account: "ada@example.com",
        tailnet: "example.ts.net",
        accountSaved: true,
      },
    });
    expect(page.hasText("Signed in")).toBe(true);
    expect(page.button("Start")).not.toBeNull();
    expect(page.hasText("Connection: DERP relay")).toBe(false);
    expect(page.hasText("fra")).toBe(false);
    expect(page.hasText("192.0.2.20:41641")).toBe(false);
    expect(page.hasText("AppShare Network is stopped.")).toBe(true);
  } finally {
    await page.dispose();
  }
});

it("rereads the status after a network handover while the screen stays focused", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);

    // The platform monitor reports the current path when it starts: not a change.
    await page.network({ type: "WIFI", isConnected: true });
    expect(page.readCalls()).toBe(1);

    // A Wi-Fi to cellular handover neither blurs the screen nor backgrounds
    // the app, so only the path monitor can announce it.
    await page.network({ type: "CELLULAR", isConnected: true });
    expect(page.readCalls()).toBe(2);
    await page.deliver(page.reads[1]!, SIGNED_IN);
    expect(page.hasText("Signed in")).toBe(true);

    // Leaving the screen releases the monitor: a late event reads nothing.
    await page.blur();
    await page.network({ type: "WIFI", isConnected: true });
    expect(page.readCalls()).toBe(2);
  } finally {
    await page.dispose();
  }
});
