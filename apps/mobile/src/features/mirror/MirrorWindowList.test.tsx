/**
 * The window list, now drawn on the overflow menu's Window page: the current
 * window, the Mac's siblings, a ready offer's choices, the Mac's own picker
 * and the pager, with every pick validated at delivery and honest states.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Sources, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorWindowList } from "./MirrorWindowList";

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLElement, () => void>(),
}));

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("react-native", () => ({
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div role={accessibilityRole} aria-label={accessibilityLabel}>
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ActivityIndicator: () => null,
  Platform: { OS: "ios", select: (options: { ios?: unknown }) => options.ios },
  Pressable: ({
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    children,
    disabled,
    onPress,
  }: {
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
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
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      disabled={disabled}
      onClick={onPress}
    >
      {typeof children === "function" ? children() : children}
    </button>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
  ),
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    children,
    accessibilityLabel,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button aria-label={accessibilityLabel} disabled={disabled} onClick={onPress}>
      {children}
    </button>
  ),
}));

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
  pageCount: 2,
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

type ListProps = Parameters<typeof MirrorWindowList>[0];

async function renderList(overrides: Partial<ListProps> = {}) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const props: ListProps = {
    sources: offeredSources,
    currentWindowLabel: null,
    liveOffer: undefined,
    disabled: false,
    canRequestWindow: false,
    windowEpoch: 0,
    getWindowEpoch: () => 0,
    isLive: () => true,
    onRequestWindow: () => {},
    onShareWindowId: () => {},
    onShareWindowChoice: () => {},
    requestWindowChoices: async () => deniedOffer,
    ...overrides,
  };
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<MirrorWindowList {...props} />);
  });
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  return {
    container,
    button,
    press: (label: string) => act(async () => button(label)!.click()),
    /** Invoke a row's captured press even after a rerender detached it. */
    stalePress: (node: HTMLElement) => act(async () => captured.presses.get(node)!()),
    async rerender(next: Partial<ListProps>) {
      Object.assign(props, next);
      await act(async () => {
        root.render(<MirrorWindowList {...props} />);
      });
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("lists a ready offer and dispatches the pick with its offer", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderList({ liveOffer: offerA, onShareWindowChoice });
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  expect(ui.button("Share Other, Notes")).not.toBeNull();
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
  await using ui = await renderList({ sources, liveOffer: offerA, onShareWindowChoice });
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-a",
    choiceId: "choice-1",
  });
});

it("refuses a pick when its opening is already dead", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderList({
    liveOffer: offerA,
    onShareWindowChoice,
    isLive: () => false,
  });
  expect(ui.button("Share Fixture, Draft")).not.toBeNull();
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).not.toHaveBeenCalled();
  expect(ui.container.textContent).toContain("The window list changed. Pick again.");
});

it("refuses a pick after the window catalog epoch moves", async () => {
  const onShareWindowChoice = vi.fn();
  let epoch = 3;
  await using ui = await renderList({
    liveOffer: offerA,
    onShareWindowChoice,
    windowEpoch: 3,
    getWindowEpoch: () => epoch,
  });
  epoch = 4;
  await ui.press("Share Fixture, Draft");
  expect(onShareWindowChoice).not.toHaveBeenCalled();
});

it("refuses a superseded offer with an honest notice and serves the fresh one", async () => {
  const onShareWindowChoice = vi.fn();
  await using ui = await renderList({ liveOffer: offerA, onShareWindowChoice });
  const stale = ui.button("Share Fixture, Draft")!;
  await ui.rerender({ liveOffer: offerB });
  // The old row is gone; pressing its captured callback must not share.
  expect(ui.button("Share Fixture, Draft")).toBeNull();
  expect(ui.button("Share Second, Plan")).not.toBeNull();
  await ui.stalePress(stale);
  expect(onShareWindowChoice).not.toHaveBeenCalled();
  expect(ui.container.textContent).toContain("The window list changed. Pick again.");
  await ui.press("Share Second, Plan");
  expect(onShareWindowChoice).toHaveBeenCalledExactlyOnceWith({
    offerId: "offer-b",
    choiceId: "choice-3",
  });
});

it("shares a sibling window by id and names the current window", async () => {
  const onShareWindowId = vi.fn();
  const sources: Sources = {
    screen: { offered: true, canControl: false, displays: [] },
    window: { offered: true },
    siblings: [{ windowId: 12, app: "Editor", title: "Stale entry" }],
  };
  await using ui = await renderList({
    sources,
    currentWindowLabel: "Editor — Draft",
    onShareWindowId,
  });
  expect(ui.button("Editor — Draft")).not.toBeNull();
  expect(ui.container.textContent).toContain("Sharing now");
  await ui.press("Share Editor, Stale entry");
  expect(onShareWindowId).toHaveBeenCalledExactlyOnceWith(12);
});

it("asks the Mac for its own picker only when the host offers one", async () => {
  const onRequestWindow = vi.fn();
  await using ui = await renderList({ canRequestWindow: true, onRequestWindow });
  await ui.press("Choose a window");
  expect(onRequestWindow).toHaveBeenCalledOnce();
  await using refused = await renderList({ canRequestWindow: false });
  expect(refused.button("Choose a window")).toBeNull();
});

it("names the loading, pending, denied and empty window states", async () => {
  await using loading = await renderList({ liveOffer: undefined });
  expect(loading.container.textContent).toContain("Loading windows…");

  await using pending = await renderList({
    liveOffer: { ...offerA, offerId: "offer-pending", phase: "pending", choices: [] },
  });
  expect(pending.container.textContent).toContain("Loading windows…");

  await using empty = await renderList({
    liveOffer: { ...offerA, offerId: "offer-empty", choices: [] },
  });
  expect(empty.container.textContent).toContain("No windows are available.");

  await using refused = await renderList({ liveOffer: deniedOffer });
  expect(refused.container.textContent).toContain("The Mac did not allow window sharing.");
});

it("pages the offer with Load more and keeps a failed page apart", async () => {
  const requestWindowChoices = vi
    .fn<ListProps["requestWindowChoices"]>()
    .mockRejectedValueOnce(new Error("network"))
    .mockResolvedValueOnce({
      ...offerA,
      choices: [{ id: "choice-9", app: "Later", title: "Page two", kind: "window" }],
    });
  await using ui = await renderList({ liveOffer: offerA, requestWindowChoices });
  expect(ui.button("Share Later, Page two")).toBeNull();
  // A failed page is a failure, never an empty offer: Retry names it.
  await ui.press("Load more windows");
  expect(ui.container.textContent).toContain("Couldn’t load the window list.");
  await ui.press("Retry loading windows");
  expect(requestWindowChoices).toHaveBeenLastCalledWith({ page: 1 });
  expect(ui.button("Share Later, Page two")).not.toBeNull();
  // Page two is loaded: no more Load more while pageCount is spent.
  expect(ui.button("Load more windows")).toBeNull();
});
