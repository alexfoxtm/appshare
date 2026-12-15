/**
 * Ferry Display picker contract: one compact screens-only menu anchored to
 * the Display chip (Galaxy Fold, iPhone, iPad), with the remembered row
 * distinct and dismissal outside the card.
 *
 * Covers the brief's test list: width clamp, screens-only rows, remembered
 * row, checkmark, dismissal, and the no-heading contract.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Sources } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { FERRY_PICKER, ferryPickerLeft, ferryPickerWidth } from "./mirrorLayout.ts";

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
}));

vi.mock("react-native", () => {
  const View = ({
    children,
    className,
    testID,
  }: {
    children?: ReactNode;
    className?: string;
    testID?: string;
  }) => (
    <div data-class={className} data-testid={testID}>
      {children}
    </div>
  );
  return {
    View,
    ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    Platform: { OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios" },
    Pressable: ({
      accessibilityLabel,
      accessibilityState,
      children,
      className,
      disabled,
      onPress,
    }: {
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean; disabled?: boolean };
      children?: ReactNode;
      className?: string;
      disabled?: boolean;
      onPress?: () => void;
    }) => (
      <button
        ref={(node) => {
          if (node && onPress) captured.presses.set(node, onPress);
        }}
        role="button"
        aria-label={accessibilityLabel}
        aria-selected={accessibilityState?.selected}
        aria-disabled={accessibilityState?.disabled}
        data-class={className}
        disabled={disabled}
        onClick={onPress}
      >
        {children}
      </button>
    ),
  };
});

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children, className }: { children?: ReactNode; className?: string }) => (
    <span data-class={className}>{children}</span>
  ),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    size,
    tintColorClassName,
  }: {
    name: string;
    size?: number;
    tintColorClassName?: string;
  }) => <span data-symbol={name} data-size={size} data-tint={tintColorClassName} />,
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    className,
    role,
    accessibilityLabel,
    onAccessibilityEscape,
  }: {
    children?: ReactNode;
    className?: string;
    role?: string;
    accessibilityLabel?: string;
    onAccessibilityEscape?: () => void;
  }) => (
    <div
      role={role}
      aria-label={accessibilityLabel}
      data-class={className}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
}));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children?: ReactNode }) => children,
}));

const screens: Sources = {
  screen: {
    offered: true,
    canControl: false,
    displays: [
      { id: "a", name: "Studio" },
      { id: "b", name: "Desk" },
    ],
  },
  // Windows on offer must never surface in the screens-only menu.
  window: {
    offered: true,
    offer: {
      offerId: "fixture-offer",
      phase: "ready",
      catalog: "running",
      choices: [{ id: "choice-1", app: "Editor", title: "Draft", kind: "window" }],
      page: 0,
      pageCount: 1,
    },
  },
  siblings: [{ windowId: 12, app: "Editor", title: "Stale entry" }],
};

type CardProps = Parameters<typeof MirrorDisplayPopover>[0];

async function renderCard(overrides: Partial<CardProps> = {}) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const props: CardProps = {
    cardStyle: { width: 288 },
    sources: screens,
    currentDisplayId: undefined,
    rememberedDisplayId: undefined,
    unavailableNotice: null,
    disabled: false,
    onShareScreen: () => {},
    onClose: () => {},
    ...overrides,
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
    menu: () => container.querySelector<HTMLElement>('[role="menu"]'),
    press: (label: string) => act(async () => button(label)!.click()),
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("pins the Ferry tokens: 288 preferred, 240 min, 320 max, 8 anchor gap", () => {
  expect(FERRY_PICKER.preferred).toBe(288);
  expect(FERRY_PICKER.min).toBe(240);
  expect(FERRY_PICKER.max).toBe(320);
  expect(FERRY_PICKER.anchorGap).toBe(8);
  expect(FERRY_PICKER.marginAndroid).toBe(12);
  expect(FERRY_PICKER.marginIOS).toBe(16);
});

it("clamps the picker width to the pane between the safe margins", () => {
  // Wide iPhone pane: the preferred width, centred between 16 pt margins.
  expect(ferryPickerWidth(393, "ios")).toBe(288);
  expect(ferryPickerLeft(0, 393, 288, "ios")).toBeCloseTo(52.5);
  // Wide Galaxy pane: the same preferred width, 12 dp margins.
  expect(ferryPickerWidth(393, "android")).toBe(288);
  expect(ferryPickerLeft(0, 393, 288, "android")).toBeCloseTo(52.5);
  // Narrower pane: shrinks below the preferred width, never below the
  // minimum while the pane holds it.
  expect(ferryPickerWidth(300, "ios")).toBe(268);
  expect(ferryPickerWidth(272, "ios")).toBe(240);
  expect(ferryPickerWidth(272, "android")).toBe(248);
  // A pane narrower than the minimum constrains the card instead of
  // clipping it: the remainder, still inside the margins when possible.
  expect(ferryPickerWidth(200, "ios")).toBe(168);
  // The maximum caps growth on the widest panes.
  expect(ferryPickerWidth(2000, "ios")).toBeLessThanOrEqual(FERRY_PICKER.max);
  // Centring never crosses the safe margins.
  const left = ferryPickerLeft(100, 200, 168, "ios");
  expect(left).toBeGreaterThanOrEqual(100 + 16);
  expect(left + 168).toBeLessThanOrEqual(100 + 200 - 16);
});

it("lists screens only: no window rows, even with windows on offer", async () => {
  await using ui = await renderCard({ currentDisplayId: "a" });
  expect(ui.button("Studio, selected")).not.toBeNull();
  expect(ui.button("Desk")).not.toBeNull();
  // The Mac's window offer and siblings stay out of the Ferry menu.
  expect(ui.button("Share a window")).toBeNull();
  expect(ui.button("Choose a window")).toBeNull();
  expect(ui.button("Share Editor, Draft")).toBeNull();
  expect(ui.button("Share Editor, Stale entry")).toBeNull();
  expect(ui.container.textContent).not.toContain("Window");
  expect(ui.container.textContent).not.toContain("Draft");
  expect(ui.container.textContent).not.toContain("Stale entry");
});

it("marks the remembered row distinct without sharing on open", async () => {
  const onShareScreen = vi.fn();
  await using ui = await renderCard({ rememberedDisplayId: "b", onShareScreen });
  const remembered = ui.button("Desk, selected");
  expect(remembered).not.toBeNull();
  expect(remembered!.getAttribute("aria-selected")).toBe("true");
  expect(remembered!.textContent).toContain("Last used");
  expect(ui.button("Studio, selected")).toBeNull();
  // Preselection is paint only: opening the card shares nothing.
  expect(onShareScreen).not.toHaveBeenCalled();
  // A live share outranks the memory: native's display is the marked row.
  await using live = await renderCard({
    currentDisplayId: "a",
    rememberedDisplayId: "b",
    onShareScreen,
  });
  expect(live.button("Studio, selected")).not.toBeNull();
  expect(live.button("Desk, selected")).toBeNull();
  expect(onShareScreen).not.toHaveBeenCalled();
});

it("checks the active row and reserves the trailing slot on every row", async () => {
  await using ui = await renderCard({ currentDisplayId: "a", rememberedDisplayId: "b" });
  const active = ui.button("Studio, selected")!;
  const inactive = ui.button("Desk")!;
  const activeCheck = active.querySelector('[data-symbol="checkmark"]')!;
  expect(activeCheck).not.toBeNull();
  expect(activeCheck.getAttribute("data-size")).toBe("16");
  expect(activeCheck.getAttribute("data-tint")).toBe("accent-primary");
  expect(inactive.querySelector('[data-symbol="checkmark"]')).toBeNull();
  // The slot stays mounted when unchecked so the checkmark never shifts rows.
  for (const row of [active, inactive]) {
    const slot = row.querySelector('[data-class*="w-4"]');
    expect(slot).not.toBeNull();
  }
  // The row icon and type follow the tokens: 18 muted icon, 15 medium
  // foreground name, 12 muted detail.
  const icon = inactive.querySelector('[data-symbol="desktopcomputer"]')!;
  expect(icon.getAttribute("data-size")).toBe("18");
  expect(icon.getAttribute("data-tint")).toBe("accent-foreground-muted");
  const name = [...inactive.querySelectorAll("span")].find((node) => node.textContent === "Desk")!;
  expect(name.getAttribute("data-class")).toContain("text-[15px]");
  expect(name.getAttribute("data-class")).toContain("font-t3-medium");
  expect(name.getAttribute("data-class")).toContain("text-foreground");
  const detail = [...inactive.querySelectorAll("span")].find(
    (node) => node.textContent === "Last used",
  )!;
  expect(detail.getAttribute("data-class")).toContain("text-xs");
  expect(detail.getAttribute("data-class")).toContain("text-foreground-muted");
});

it("surfaces the Mirror menu surface: #1C1D20, 8% border, radius 20", async () => {
  await using ui = await renderCard({ currentDisplayId: "a" });
  const menu = ui.menu()!;
  expect(menu.getAttribute("data-class")).toContain("rounded-[20px]");
  expect(menu.getAttribute("data-class")).toContain("bg-[#1C1D20]");
  expect(menu.getAttribute("data-class")).toContain("border-white/[0.08]");
  // Rows carry the Ferry metrics: 44 pt / 48 dp min height, 12 pt gaps.
  const row = ui.button("Studio, selected")!;
  expect(row.getAttribute("data-class")).toContain("min-h-[44px]");
  expect(row.getAttribute("data-class")).toContain("android:min-h-[48px]");
  expect(row.getAttribute("data-class")).toContain("gap-3");
  expect(row.getAttribute("data-class")).toContain("px-3");
});

it("dismisses with the assistive escape gesture and owns no close row", async () => {
  const onClose = vi.fn();
  await using ui = await renderCard({ onClose });
  // No visible heading owns a close: the card answers Escape instead.
  expect(ui.button("Close display options")).toBeNull();
  await act(async () => {
    ui.menu()!.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
  });
  expect(onClose).toHaveBeenCalledOnce();
});

it("keeps no visible heading: screens list only", async () => {
  await using ui = await renderCard({ currentDisplayId: "a" });
  const card = ui.menu()!;
  expect(card.textContent).not.toContain("Display");
  expect(card.textContent).not.toContain("Screens");
  expect(ui.button("Close display options")).toBeNull();
  // The menu semantics stay for assistive tech: a labelled menu, not a modal.
  expect(card.getAttribute("role")).toBe("menu");
  expect(card.getAttribute("aria-label")).toBe("Display options");
});
