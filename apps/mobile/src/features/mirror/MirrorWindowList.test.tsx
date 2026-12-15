/**
 * Round-4 window list: the Display card lists a ready offer's windows
 * inline (no chooser step), validates every pick, preselects the remembered
 * display without sharing, and names its honest states.
 */

import { act, type ReactNode, type RefObject } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Sources, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
}));

vi.mock("react-native", () => {
  const View = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  return {
    View,
    ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    ActivityIndicator: () => null,
    Platform: { OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios" },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: vi.fn(),
      announceForAccessibility: vi.fn(),
    },
    Pressable: ({
      accessibilityLabel,
      accessibilityHint,
      accessibilityRole,
      accessibilityState,
      children,
      disabled,
      onPress,
    }: {
      accessibilityLabel?: string;
      accessibilityHint?: string;
      accessibilityRole?: string;
      accessibilityState?: {
        checked?: boolean | "mixed";
        disabled?: boolean;
        selected?: boolean;
      };
      children?: ReactNode | (() => ReactNode);
      disabled?: boolean;
      onPress?: () => void;
    }) => (
      <button
        ref={(node) => {
          if (node && onPress) captured.presses.set(node, onPress);
        }}
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        aria-description={accessibilityHint}
        aria-selected={accessibilityState?.selected}
        aria-checked={accessibilityState?.checked}
        disabled={disabled}
        onClick={onPress}
      >
        {typeof children === "function" ? children() : children}
      </button>
    ),
  };
});

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));

vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children?: ReactNode }) => children,
}));

vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    accessibilityLiveRegion,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "assertive" | "off" | "polite";
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children?: ReactNode }) => children,
}));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children }: { children?: ReactNode }) => <section role="dialog">{children}</section>,
}));
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));

const deniedOffer: WindowOffer = {
  offerId: "denied",
  phase: "denied",
  catalog: "running",
  choices: [],
  page: 0,
  pageCount: 0,
};

const offerA: WindowOffer = {
  offerId: "offer-a",
  phase: "ready",
  catalog: "running",
  choices: [
    { id: "choice-1", app: "Fixture", title: "Draft", kind: "window" },
    { id: "choice-2", app: "Other", title: "Notes", kind: "window" },
  ],
  page: 0,
  pageCount: 1,
};

const offerB: WindowOffer = {
  offerId: "offer-b",
  phase: "ready",
  catalog: "running",
  choices: [{ id: "choice-3", app: "Second", title: "Plan", kind: "window" }],
  page: 0,
  pageCount: 1,
};

const offeredSources: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: true },
  siblings: [],
};

type CardProps = Omit<Parameters<typeof MirrorDisplayPopover>[0], "cardStyle"> &
  Partial<Pick<Parameters<typeof MirrorDisplayPopover>[0], "cardStyle">>;

async function renderCard(overrides: Partial<CardProps> = {}) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  let epoch = overrides.windowEpoch ?? 0;
  const props = {
    sources: offeredSources,
    windowEpoch: epoch,
    getWindowEpoch: () => epoch,
    currentDisplayId: undefined,
    currentWindowLabel: null,
    unavailableNotice: null,
    showSplitToggle: false,
    splitAtFold: false,
    onSplitChange: () => {},
    disabled: false,
    liveOffer: undefined,
    reconnecting: false,
    onShareScreen: () => {},
    onRequestWindow: null,
    onShareWindowId: () => {},
    onShareWindowChoice: () => {},
    requestWindowChoices: async () => deniedOffer,
    isOpeningLive: () => true,
    onClose: () => {},
    ...overrides,
    cardStyle: { width: 360 },
  };
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<MirrorDisplayPopover {...props} />);
  });
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  return {
    container,
    button,
    press: (label: string) => act(async () => button(label)!.click()),
    pick: (label: string) => captured.presses.get(button(label)!)!,
    async rerender(next: Partial<CardProps>) {
      Object.assign(props, next);
      if (next.windowEpoch !== undefined) epoch = next.windowEpoch;
      await act(async () => {
        root.render(<MirrorDisplayPopover {...props} />);
      });
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

/**
 * One window state in the house pattern: a short title with the header role
 * in a polite live region, and one detail line under it.
 */
function expectState(container: HTMLElement, title: string, detail: string) {
  const heading = [...container.querySelectorAll<HTMLElement>("[role='header']")].find(
    (candidate) => candidate.textContent === title,
  );
  expect(heading, title).toBeDefined();
  expect(heading!.getAttribute("aria-live")).toBe("polite");
  expect(heading!.parentElement?.textContent).toContain(detail);
}

it("lists a ready offer inline and validates the pick at delivery", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderCard({ liveOffer: offerA, onShareWindowChoice });
  // The offer is already shareable: rows render with no chooser step.
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  expect(ui.button("Share Other, Notes")).not.toBeNull();
  expect(ui.button("Share a window")).toBeNull();
  expect(ui.container.querySelector('section[role="dialog"]')).toBeNull();
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-a",
    choiceId: "choice-1",
  });
});

it("lists a ready offer even when the legacy offered flag is off", async () => {
  const onShareWindowChoice = vi.fn();
  // Both native publishers send offered:false beside a ready window.offer.
  const sources: Sources = {
    screen: { offered: true, canControl: false, displays: [] },
    window: { offered: false, offer: offerA },
    siblings: [],
  };
  await using ui = await renderCard({ sources, liveOffer: offerA, onShareWindowChoice });
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  expect(ui.button("Share Other, Notes")).not.toBeNull();
  expect(ui.button("Share a window")).toBeNull();
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-a",
    choiceId: "choice-1",
  });
});

it("refuses a pick when its opening is already dead", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderCard({
    liveOffer: offerA,
    onShareWindowChoice,
    isOpeningLive: () => false,
  });
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).not.toHaveBeenCalled();
});

it("refuses a superseded offer with an honest notice and serves the fresh one", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderCard({ liveOffer: offerA, onShareWindowChoice });
  const stalePick = ui.pick("Share Fixture, Draft");
  await ui.rerender({ liveOffer: offerB });
  // The old row is gone; pressing its captured callback must not share.
  expect(ui.button("Share Fixture, Draft")).toBeNull();
  expect(ui.button("Share Second, Plan")).not.toBeNull();
  await act(async () => {
    stalePick();
  });
  expect(onShareWindowChoice).not.toHaveBeenCalled();
  expectState(ui.container, "The window list changed", "The list you saw is no longer live.");
  await ui.press("Share Second, Plan");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-b",
    choiceId: "choice-3",
  });
});

it("preselects the remembered display without sharing on open", async () => {
  const onShareScreen = vi.fn();
  const sources: Sources = {
    screen: {
      offered: true,
      canControl: false,
      displays: [
        { id: "a", name: "Studio" },
        { id: "b", name: "Desk" },
      ],
    },
    window: { offered: false },
    siblings: [],
  };
  await using ui = await renderCard({
    sources,
    rememberedDisplayId: "b",
    onShareScreen,
  });
  expect(ui.button("Desk, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("Studio, selected")).toBeNull();
  // Preselection is paint only: opening the card shares nothing.
  expect(onShareScreen).not.toHaveBeenCalled();
});

it("names an absent window offer with its one next step", async () => {
  await using ui = await renderCard();
  expectState(ui.container, "Waiting for windows", "Choose Share a window to ask the Mac.");
  // The chooser row is the one action that can run without an offer.
  expect(ui.button("Share a window")).not.toBeNull();
});

it("names a pending offer without inventing a cause", async () => {
  await using ui = await renderCard({
    liveOffer: { ...offerA, offerId: "offer-pending", phase: "pending", choices: [] },
  });
  expectState(ui.container, "Waiting for the Mac", "The Mac is preparing its window list.");
});

it("names a ready offer that lists no windows", async () => {
  await using ui = await renderCard({
    liveOffer: { ...offerA, offerId: "offer-empty", choices: [] },
  });
  expectState(ui.container, "No windows to share", "The Mac isn’t offering any windows right now.");
});

it("names a refused offer and keeps one action that can run", async () => {
  await using ui = await renderCard({ liveOffer: deniedOffer });
  expectState(ui.container, "Can’t list windows", "The Mac did not allow window sharing.");
  expect(ui.button("Try again")).toBeNull();
  expect(ui.button("Share a window")).not.toBeNull();
});

it("names a reconnect as native's retry and draws no competing action", async () => {
  await using ui = await renderCard({ reconnecting: true, liveOffer: offerA });
  expectState(ui.container, "Reconnecting…", "The connection to the Mac dropped.");
  // The held offer belongs to the dead link: neither its rows nor the chooser
  // row may compete with the retry native already owns.
  expect(ui.button("Share Fixture, Draft")).toBeNull();
  expect(ui.button("Share a window")).toBeNull();
  expect(ui.button("Try again")).toBeNull();
});

const pagedOffer: WindowOffer = {
  offerId: "offer-paged",
  phase: "ready",
  catalog: "running",
  choices: [{ id: "choice-1", app: "Fixture", title: "Draft", kind: "window" }],
  page: 0,
  pageCount: 2,
};

it("states a failed page load and retries only when asked", async () => {
  const requestWindowChoices = vi
    .fn<() => Promise<WindowOffer>>()
    .mockResolvedValueOnce(pagedOffer)
    .mockRejectedValueOnce(new Error("native refused"))
    .mockResolvedValueOnce({
      ...pagedOffer,
      page: 1,
      choices: [{ id: "choice-2", app: "Fixture", title: "Notes", kind: "window" }],
    });
  await using ui = await renderCard({ requestWindowChoices });
  await ui.press("Share a window");
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  await ui.press("Load more windows");
  expectState(
    ui.container,
    "Couldn’t load more windows",
    "The rest of the window list didn’t arrive.",
  );
  // No automatic retry: the failure stands until the person acts.
  expect(requestWindowChoices).toHaveBeenCalledTimes(2);
  await act(async () => {});
  expect(requestWindowChoices).toHaveBeenCalledTimes(2);
  await ui.press("Try again");
  expect(requestWindowChoices).toHaveBeenCalledTimes(3);
  expect(requestWindowChoices).toHaveBeenLastCalledWith({ page: 1 });
  expect(ui.button("Share Fixture, Notes")).not.toBeNull();
});

it("names the chooser's waiting, empty and refused offers", async () => {
  await using pending = await renderCard({
    requestWindowChoices: async () => ({ ...offerA, phase: "pending", choices: [] }),
  });
  await pending.press("Share a window");
  expectState(pending.container, "Waiting for the Mac", "The Mac is preparing its window list.");

  await using empty = await renderCard({
    requestWindowChoices: async () => ({ ...offerA, offerId: "chooser-empty", choices: [] }),
  });
  await empty.press("Share a window");
  expectState(
    empty.container,
    "No windows to share",
    "The Mac isn’t offering any windows right now.",
  );

  await using refused = await renderCard({
    requestWindowChoices: async () => deniedOffer,
  });
  await refused.press("Share a window");
  expectState(refused.container, "Can’t list windows", "The Mac did not allow window sharing.");
});
