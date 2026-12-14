// @vitest-environment jsdom

/**
 * Mounted regression for the Apple ticketless sign-out recovery ordering.
 *
 * The real Settings screen is rendered through the existing react-dom
 * renderer with its visual leaves reduced to plain host elements. A focus
 * refresh begun during a held logout must not settle the ticketless pending
 * result that the logout installs afterwards; only a newly initiated read may
 * recover it.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import {
  createAppShareNetworkManagement,
  type AppShareNetworkManagement,
  type AppShareSignInResult,
  type AppShareSignOutResult,
  type AppShareStatusRead,
} from "./appshareNetworkManagement";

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
    description,
    detail,
  }: {
    label: string;
    description?: string;
    detail?: string;
  }) => (
    <span>
      {detail ? `${label}: ${detail}` : label}
      {description ? ` ${description}` : null}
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
  const reads = [
    deferred<AppShareStatusRead>(),
    deferred<AppShareStatusRead>(),
    deferred<AppShareStatusRead>(),
  ];
  const logout = deferred<AppShareSignOutResult>();
  let readIndex = 0;
  let logoutCalls = 0;
  mocks.focus = null;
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
    [...container.querySelectorAll("button")].find((item) => item.textContent === label) ?? null;
  const notice = () => container.querySelector('[data-testid="notice"]')?.textContent ?? null;
  return {
    reads,
    logout,
    readCalls: () => readIndex,
    logoutCalls: () => logoutCalls,
    button,
    notice,
    text: () => container.textContent ?? "",
    hasText: (text: string) => (container.textContent ?? "").includes(text),
    async mount() {
      await act(async () => root.render(<SettingsAppShareNetworkRouteScreen />));
    },
    async focus() {
      await act(async () => {
        mocks.focus?.();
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
      await act(async () => root.unmount());
    },
  };
}

/**
 * Relay/direct path vocabulary and UDP are not observable by this app: the
 * overlay is loopback to the engine and the only measured sample is TLS over
 * TCP. The page may never present either as an inferred fact.
 */
function expectNoInferredPathFacts(page: ReturnType<typeof setup>) {
  const text = page.text();
  expect(text).not.toMatch(/relay/i);
  expect(text).not.toMatch(/direct/i);
  expect(text).not.toMatch(/udp/i);
}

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
          stale: false,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Mac session")).toBe(true);
    expect(page.hasText("Mac session: Connected")).toBe(true);
    expect(page.hasText("Path: Local network")).toBe(true);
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
          stale: false,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Path: AppShare Network")).toBe(true);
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
          stale: true,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("This session was observed earlier and may be out of date.")).toBe(true);
    expect(page.hasText("10.0.0.5")).toBe(false);
    expect(page.hasText("10.0.0.20")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("states the path as unknown when native reports no observation", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    expect(page.hasText("Path: Unknown")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("Mac session: Not connected")).toBe(true);
    expect(
      page.hasText(
        "Being signed in to AppShare Network doesn't connect a Mac. Open AppShare on a paired Mac to start a Mirror session.",
      ),
    ).toBe(true);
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
    expect(page.hasText("Path: Local network")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);
    expect(page.hasText("Stale")).toBe(false);
    expectNoInferredPathFacts(page);

    // The same local record on Ethernet names only the observed interface.
    reply = {
      path: {
        kind: "local",
        interface: "ethernet",
        localAddress: "10.0.0.5",
        peerAddress: "10.0.0.20",
        stale: false,
        rttMs: 12,
        sampleAgeMs: 300,
        transport: "tcp",
      },
    };
    await page.focus();
    expect(page.hasText("Interface: Ethernet")).toBe(true);
    expect(page.hasText("Round trip: 12 ms")).toBe(true);
    expect(page.hasText("Sample age: 300 ms ago")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);
    expectNoInferredPathFacts(page);

    // An old sample is marked stale instead of being passed off as current.
    reply = {
      generation: 5,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: false,
        rttMs: 40,
        sampleAgeMs: 120_000,
        transport: "tcp",
      },
    };
    await page.focus();
    expect(page.hasText("Sample age: 2 min ago · Stale")).toBe(true);
    expect(page.hasText("This sample is old and may not describe the current connection.")).toBe(
      true,
    );
    expectNoInferredPathFacts(page);

    // A regenerated generation is a new record: the old sample is replaced,
    // never merged into the new one.
    reply = {
      generation: 5,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: false,
        rttMs: 9,
        sampleAgeMs: 100,
        transport: "tcp",
      },
    };
    await page.focus();
    expect(page.hasText("Round trip: 9 ms")).toBe(true);
    expect(page.hasText("Sample age: 100 ms ago")).toBe(true);
    expect(page.hasText("24 ms")).toBe(false);
    expect(page.hasText("800 ms")).toBe(false);
    expect(page.hasText("2 min ago")).toBe(false);
    expectNoInferredPathFacts(page);

    // The engine generation changed. Native marks the old record stale; even
    // if it still attaches the old sample, nothing from it may survive.
    reply = {
      generation: 6,
      path: {
        kind: "local",
        interface: "wifi",
        localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20",
        stale: true,
        rttMs: 9,
        sampleAgeMs: 100,
        transport: "tcp",
      },
    };
    await page.focus();
    expect(page.hasText("This session was observed earlier and may be out of date.")).toBe(true);
    expect(page.hasText("192.168.1.5")).toBe(false);
    expect(page.hasText("192.168.1.20")).toBe(false);
    expect(page.hasText("9 ms")).toBe(false);
    expect(page.hasText("100 ms")).toBe(false);
    expect(page.hasText("Transport:")).toBe(false);
    expect(page.hasText("Mac session: Not confirmed")).toBe(true);
    expectNoInferredPathFacts(page);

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
    expectNoInferredPathFacts(page);

    // HomePathFacts.OVERLAY: the producer observes no interface, address,
    // transport or sample, so only the path kind is named.
    reply = {
      generation: 6,
      path: { kind: "overlay", interface: "unknown", stale: false },
    };
    await page.focus();
    expect(page.hasText("Path: AppShare Network")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("This device:")).toBe(false);
    expect(page.hasText("Mac:")).toBe(false);
    expect(page.hasText("Round trip")).toBe(false);
    expect(page.hasText("Sample age")).toBe(false);
    expect(page.hasText("Transport")).toBe(false);
    expect(page.hasText("Mac session: Connected")).toBe(true);
    expectNoInferredPathFacts(page);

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

    // Even a legacy reply that attaches a sample to the overlay cannot render
    // it: the overlay socket is loopback to the engine, not the Mac path.
    reply = {
      generation: 7,
      path: {
        kind: "overlay",
        interface: "unknown",
        localAddress: null,
        peerAddress: null,
        stale: false,
        rttMs: 40,
        sampleAgeMs: 120_000,
        transport: "udp",
      },
    };
    await page.focus();
    expect(page.hasText("Mac session: Connected")).toBe(true);
    expect(page.hasText("Round trip")).toBe(false);
    expect(page.hasText("Sample age")).toBe(false);
    expect(page.hasText("Transport")).toBe(false);
    expectNoInferredPathFacts(page);
  } finally {
    await page.dispose();
  }
});

it("shows a half sample as Unavailable instead of inventing the missing age", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    // The projection drops a half sample as one unordered pair, but if a
    // status carries only the round trip the page must show the half it has
    // and label the missing half Unavailable, never estimate it.
    await page.deliver(page.reads[0]!, {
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
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: Unavailable")).toBe(true);
    expect(page.hasText("Transport: Unknown")).toBe(true);
    expectNoInferredPathFacts(page);
  } finally {
    await page.dispose();
  }
});

it("keeps the overlay account separate from a Mac session", async () => {
  const page = setup();
  try {
    await page.mount();
    await page.focus();
    await page.deliver(page.reads[0]!, SIGNED_IN);
    // The overlay's own state is ready...
    expect(page.hasText("Signed in")).toBe(true);
    expect(page.hasText("AppShare Network is connected on this device.")).toBe(true);
    // ...but it never implies a Mac is reachable.
    expect(page.hasText("Mac session: Not connected")).toBe(true);
    expect(page.hasText("Path: Unknown")).toBe(true);
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(
      page.hasText(
        "Being signed in to AppShare Network doesn't connect a Mac. Open AppShare on a paired Mac to start a Mirror session.",
      ),
    ).toBe(true);
    expect(page.hasText("Mac session: Connected")).toBe(false);
    expect(page.hasText("Connected to your Mac")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("shows a connected Mac session beside the overlay account", async () => {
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
          stale: false,
          rttMs: 24,
          sampleAgeMs: 800,
          transport: "tcp",
        },
      },
    });
    // Both facts are named: the overlay account and the live Mac session.
    expect(page.hasText("Signed in")).toBe(true);
    expect(page.hasText("Mac session: Connected")).toBe(true);
    expect(page.hasText("Path: Local network")).toBe(true);
    expect(page.hasText("Interface: Wi-Fi")).toBe(true);
    expect(page.hasText("This device: 192.168.1.5")).toBe(true);
    expect(page.hasText("Mac: 192.168.1.20")).toBe(true);
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: 800 ms ago")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(true);
    expectNoInferredPathFacts(page);
  } finally {
    await page.dispose();
  }
});

it("marks a stale sample with its age and a stale session as unconfirmed", async () => {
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
          stale: false,
          rttMs: 40,
          sampleAgeMs: 120_000,
          transport: "tcp",
        },
      },
    });
    expect(page.hasText("Sample age: 2 min ago · Stale")).toBe(true);
    expect(page.hasText("This sample is old and may not describe the current connection.")).toBe(
      true,
    );

    // A record from a retired generation is not a live session: it is marked,
    // keeps no sample, and still shows no address.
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
          stale: true,
          rttMs: null,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Mac session: Not confirmed")).toBe(true);
    expect(page.hasText("This session was observed earlier and may be out of date.")).toBe(true);
    expect(page.hasText("Round trip")).toBe(false);
    expect(page.hasText("192.168.1.5")).toBe(false);
  } finally {
    await page.dispose();
  }
});

it("names unknown fields as Unknown instead of guessing", async () => {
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
          interface: "unknown",
          localAddress: null,
          peerAddress: null,
          stale: false,
          rttMs: 24,
          sampleAgeMs: null,
          transport: "unknown",
        },
      },
    });
    expect(page.hasText("Interface: Unknown")).toBe(true);
    expect(page.hasText("Round trip: 24 ms")).toBe(true);
    expect(page.hasText("Sample age: Unavailable")).toBe(true);
    expect(page.hasText("Transport: Unknown")).toBe(true);
    expect(page.hasText("Transport: TCP")).toBe(false);
    expect(page.hasText("This device:")).toBe(false);
    expect(page.hasText("Mac:")).toBe(false);

    // No path at all is Unknown, never a claimed connection.
    await page.focus();
    await page.deliver(page.reads[1]!, SIGNED_IN);
    expect(page.hasText("Path: Unknown")).toBe(true);
    expect(page.hasText("Mac session: Not connected")).toBe(true);
  } finally {
    await page.dispose();
  }
});
