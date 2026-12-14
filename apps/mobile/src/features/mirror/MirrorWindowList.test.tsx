/**
 * Round-4 window list: the Display card lists a ready offer's windows
 * inline (no chooser step), validates every pick, preselects the remembered
 * display without sharing, states the one-at-a-time display rule, labels
 * the remembered row as remembered, and names its honest states.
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
    Platform: { OS: "ios" },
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
    rememberedDisplayId: "b",
    onShareScreen,
  });
  // Preselection paints selected but reads remembered: it is not a share.
  expect(ui.button("Desk, remembered")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("Desk, selected")).toBeNull();
  expect(ui.button("Studio, selected")).toBeNull();
  expect(ui.button("Studio, remembered")).toBeNull();
  expect(ui.container.textContent).toContain("Remembered. Tap to share.");
  // Preselection is paint only: opening the card shares nothing.
  expect(onShareScreen).not.toHaveBeenCalled();
});

it("states the one-at-a-time rule only when the Mac offers displays", async () => {
  const note = "One display at a time. Choosing another replaces the current share.";
  const withScreens: Sources = {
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
  await using ui = await renderCard({ sources: withScreens, currentDisplayId: "a" });
  expect(ui.container.textContent).toContain(note);

  // The default start action names no displays: there is no rule to state.
  const withoutScreens: Sources = {
    screen: { offered: true, canControl: false, displays: [] },
    window: { offered: false },
    siblings: [],
  };
  await using fallback = await renderCard({ sources: withoutScreens });
  expect(fallback.container.textContent).not.toContain(note);

  // A window-only Mac offers no displays: the note and the Screens copy are
  // absent while its window rows still render.
  const windowOnly: Sources = {
    screen: { offered: false, canControl: false, displays: [] },
    window: { offered: true },
    siblings: [],
  };
  await using windowsOnly = await renderCard({ sources: windowOnly, liveOffer: offerA });
  expect(windowsOnly.container.textContent).not.toContain(note);
  expect(windowsOnly.container.textContent).not.toContain("Screens");
  expect(windowsOnly.button("Share Fixture, Draft")).not.toBeNull();
  expect(windowsOnly.button("Share Other, Notes")).not.toBeNull();
});

it("switching displays shares the new one: one share replaces the last", async () => {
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
  await using ui = await renderCard({ sources, currentDisplayId: "a", onShareScreen });
  expect(ui.button("Studio, selected")?.getAttribute("aria-selected")).toBe("true");
  await ui.press("Desk");
  // A single share of the new display: the host replaces, never adds.
  expect(onShareScreen).toHaveBeenCalledExactlyOnceWith("b", "Desk");
  // The device-side switch itself is not observable here; the card is
  // controlled, so replay the host's post-switch state: exactly one selected
  // row, and the new current display never reads as remembered.
  await ui.rerender({ currentDisplayId: "b", rememberedDisplayId: "b" });
  expect(ui.button("Desk, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("Studio, selected")).toBeNull();
  expect(ui.button("Desk, remembered")).toBeNull();
  expect(ui.button("Studio, remembered")).toBeNull();
  // Labels are derived independently of the selected state: read Studio's
  // state directly so both rows cannot stay selected.
  const studio = ui.button("Studio");
  expect(studio).not.toBeNull();
  expect(studio?.getAttribute("aria-selected")).toBe("false");
  expect(studio?.textContent).not.toContain("Remembered");
});

it("labels the remembered display as remembered, distinct from the current share", async () => {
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
    currentDisplayId: "a",
    rememberedDisplayId: "b",
    onShareScreen,
  });
  expect(ui.button("Studio, selected")?.getAttribute("aria-selected")).toBe("true");
  const remembered = ui.button("Desk, remembered");
  expect(remembered).not.toBeNull();
  expect(remembered?.getAttribute("aria-selected")).toBe("false");
  expect(ui.button("Desk, selected")).toBeNull();
  expect(ui.container.textContent).toContain("Remembered");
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
