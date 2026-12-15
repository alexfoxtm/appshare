/** The Window picker validates live offers. A remembered screen is only a preselection. */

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
    ActivityIndicator: () => <span data-spinner="true" />,
    Platform: { OS: "ios" },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: vi.fn(),
      announceForAccessibility: vi.fn(),
    },
    Animated: { createAnimatedComponent: <T,>(component: T) => component },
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
      children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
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
        {typeof children === "function" ? children({ pressed: false }) : children}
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
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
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

const pendingOffer: WindowOffer = {
  offerId: "pending",
  phase: "pending",
  catalog: "running",
  choices: [],
  page: 0,
  pageCount: 0,
};

const emptyOffer: WindowOffer = {
  offerId: "empty",
  phase: "ready",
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
    picker: "windows" as const,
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
  expect(ui.container.textContent).toContain("The window list changed. Pick again.");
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
    picker: "screens",
    rememberedDisplayId: "b",
    onShareScreen,
  });
  expect(ui.button("Desk, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("Desk, selected")?.textContent).toContain("Last used");
  expect(ui.button("Studio, selected")).toBeNull();
  // Preselection is paint only: opening the card shares nothing.
  expect(onShareScreen).not.toHaveBeenCalled();
});

it("names the loading, empty and refused window states", async () => {
  await using loading = await renderCard({ liveOffer: undefined });
  expect(loading.container.textContent).toContain("Loading windows…");
  expect(loading.button("Share a window")).not.toBeNull();

  await using pending = await renderCard({
    liveOffer: { ...offerA, offerId: "offer-pending", phase: "pending", choices: [] },
  });
  expect(pending.container.textContent).toContain("Loading windows…");

  await using empty = await renderCard({
    liveOffer: { ...offerA, offerId: "offer-empty", choices: [] },
  });
  expect(empty.container.textContent).toContain("No windows are available.");

  await using refused = await renderCard({ liveOffer: deniedOffer });
  expect(refused.container.textContent).toContain("The Mac did not allow window sharing.");
});

it("speaks the detail so same-named window choices stay distinct", async () => {
  const onShareWindowChoice = vi.fn();
  const detailed: WindowOffer = {
    offerId: "offer-detail",
    phase: "ready",
    catalog: "running",
    choices: [
      { id: "choice-min", app: "Fixture", title: "Draft", detail: "Minimized", kind: "window" },
      { id: "choice-plain", app: "Fixture", title: "Draft", kind: "window" },
      { id: "choice-blank", app: "Fixture", title: "Draft", detail: "  ", kind: "window" },
    ],
    page: 0,
    pageCount: 1,
  };
  await using ui = await renderCard({ liveOffer: detailed, onShareWindowChoice });
  // The detailed choice carries its visible detail in the spoken name, while
  // empty or blank details fall back to the plain app + title name.
  expect(ui.button("Share Fixture, Draft, Minimized")).not.toBeNull();
  expect(ui.container.textContent).toContain("Fixture · Minimized");
  await ui.press("Share Fixture, Draft, Minimized");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-detail",
    choiceId: "choice-min",
  });
});

it("speaks the detail in the window chooser rows too", async () => {
  const paged: WindowOffer = {
    offerId: "offer-paged",
    phase: "ready",
    catalog: "running",
    choices: [
      { id: "choice-min", app: "Fixture", title: "Draft", detail: "Minimized", kind: "window" },
      { id: "choice-plain", app: "Fixture", title: "Draft", kind: "window" },
    ],
    page: 0,
    pageCount: 1,
  };
  await using ui = await renderCard({ requestWindowChoices: async () => paged });
  await ui.press("Share a window");
  expect(ui.button("Share Fixture, Draft, Minimized")).not.toBeNull();
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
});

it("keeps a denied page a refusal, not an empty list", async () => {
  await using ui = await renderCard({ requestWindowChoices: async () => deniedOffer });
  await ui.press("Share a window");
  expect(ui.container.textContent).toContain("The Mac did not allow window sharing.");
  expect(ui.container.textContent).not.toContain("No windows are available.");
  // A refusal is terminal: no spinner keeps waiting on it.
  expect(ui.container.querySelector('section[role="dialog"] [data-spinner="true"]')).toBeNull();
});

it("keeps a pending page waiting with a spinner, not an empty list", async () => {
  await using ui = await renderCard({ requestWindowChoices: async () => pendingOffer });
  await ui.press("Share a window");
  expect(ui.container.textContent).toContain("Loading windows…");
  expect(ui.container.querySelector('section[role="dialog"] [data-spinner="true"]')).not.toBeNull();
  expect(ui.container.textContent).not.toContain("No windows are available.");
  expect(ui.container.textContent).not.toContain("The Mac did not allow window sharing.");
});

it("names a ready page with no windows as empty and stops waiting", async () => {
  await using ui = await renderCard({ requestWindowChoices: async () => emptyOffer });
  await ui.press("Share a window");
  expect(ui.container.textContent).toContain("No windows are available.");
  expect(ui.container.querySelector('section[role="dialog"] [data-spinner="true"]')).toBeNull();
  expect(ui.container.textContent).not.toContain("The Mac did not allow window sharing.");
});

it("closes the sheet when the live offer goes away, and stops its rows", async () => {
  await using ui = await renderCard({
    liveOffer: pendingOffer,
    requestWindowChoices: async () => ({ ...offerA, pageCount: 2 }),
  });
  await ui.press("Share a window");
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  await ui.rerender({ liveOffer: undefined });
  expect(ui.container.textContent).toContain("The window list closed.");
  // Stale rows no longer act, and no further page is offered.
  expect(ui.button("Share Fixture, Draft")).toBeNull();
  expect(ui.button("Fixture, Draft (not ready)")?.disabled).toBe(true);
  expect(ui.button("Load more windows")).toBeNull();
  expect(ui.container.querySelector('section[role="dialog"] [data-spinner="true"]')).toBeNull();
});
