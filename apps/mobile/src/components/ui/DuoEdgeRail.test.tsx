/**
 * The shared iPhone Duo edge rail: flush with the right edge, full height
 * even behind the IME, buttons under the status pill, Keyboard at the foot.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  platform: { OS: "ios", isPad: false } as { OS: string; isPad: boolean },
  metrics: { hasHinge: true } as { hasHinge: boolean } | null,
  insets: { top: 32, bottom: 20, left: 0, right: 0 },
}));

vi.mock("react-native", () => ({
  get Platform() {
    return env.platform;
  },
  View: ({
    children,
    testID,
    className,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    className?: string;
    style?: object;
  }) => (
    <div data-testid={testID} data-class={className} style={style}>
      {children}
    </div>
  ),
  ScrollView: ({
    children,
    contentContainerStyle,
  }: {
    children?: ReactNode;
    contentContainerStyle?: { alignItems?: string; gap?: number };
  }) => (
    <div
      data-scroll="true"
      data-align={contentContainerStyle?.alignItems}
      data-gap={contentContainerStyle?.gap}
    >
      {children}
    </div>
  ),
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    disabled,
    onPress,
    style,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
    style?: object | ((state: { pressed: boolean }) => object);
  }) => {
    const resolved = typeof style === "function" ? style({ pressed: false }) : style;
    return (
      <button
        aria-label={accessibilityLabel}
        role={accessibilityRole}
        aria-selected={accessibilityState?.selected}
        disabled={disabled}
        data-width={(resolved as { width?: number })?.width}
        data-height={(resolved as { height?: number })?.height}
        onClick={onPress}
      >
        {children}
      </button>
    );
  },
}));
vi.mock("./AppSymbol", () => ({
  SymbolView: ({ name, tintColorClassName }: { name: string; tintColorClassName?: string }) => (
    <i data-icon={name} data-tint={tintColorClassName} />
  ),
}));
vi.mock("react-native-safe-area-context", () => ({ useSafeAreaInsets: () => env.insets }));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => env.metrics,
}));
vi.mock("./GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    testID,
    className,
  }: {
    children?: ReactNode;
    style?: object;
    testID?: string;
    className?: string;
  }) => (
    <div data-testid={testID} data-class={className} style={style}>
      {children}
    </div>
  ),
}));

import {
  DuoEdgeRail,
  DuoEdgeRailButton,
  DuoEdgeRailDivider,
  useDuoEdgeRail,
  useDuoEdgeRailInset,
} from "./DuoEdgeRail";

afterEach(() => {
  env.platform = { OS: "ios", isPad: false };
  env.metrics = { hasHinge: true };
  env.insets = { top: 32, bottom: 20, left: 0, right: 0 };
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

function Probe() {
  const on = useDuoEdgeRail();
  const inset = useDuoEdgeRailInset();
  return <span data-on={String(on)} data-inset={inset} />;
}

// The react project compiles Platform.OS per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

test("only an iPhone with a hinge is a Duo", async () => {
  for (const [isPad, metrics, expected] of [
    [false, { hasHinge: true }, !isAndroid],
    [false, { hasHinge: false }, false],
    [false, null, false],
    [true, { hasHinge: true }, false],
  ] as const) {
    env.platform = { OS: isAndroid ? "android" : "ios", isPad };
    env.metrics = metrics === null ? null : { ...metrics };
    const view = await render(<Probe />);
    const probe = view.container.querySelector("span")!;
    expect(probe.getAttribute("data-on")).toBe(String(expected));
    expect(probe.getAttribute("data-inset")).toBe(expected ? "56" : "0");
    await view.dispose();
  }
});

test("draws a flush full-height panel with the buttons under the status pill", async () => {
  const view = await render(
    <DuoEdgeRail bottom={<button aria-label="Show keyboard" />}>
      <button aria-label="Back" />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    expect(rail.style.position).toBe("absolute");
    expect(rail.style.top).toBe("0px");
    expect(rail.style.right).toBe("0px");
    expect(rail.style.bottom).toBe("0px");
    expect(rail.style.width).toBe("56px");
    expect(rail.style.borderRadius).toBe("0px");
    // 32 pt status pill row + 8 pt clearance under the 32 pt safe top, less
    // the 1 pt border GlassSurface draws inside the panel. The real-surface
    // rects are pinned in DuoEdgeRail.rects.test.tsx.
    expect(rail.style.paddingTop).toBe("71px");
    expect(rail.style.paddingBottom).toBe("19px");
    expect(rail.style.paddingRight).toBe("0px");
    expect(rail.getAttribute("data-class")).toContain("border-l");
    // One column, 4 pt apart.
    const scroll = rail.querySelector<HTMLElement>('[data-scroll="true"]')!;
    expect(scroll.getAttribute("data-align")).toBe("center");
    expect(scroll.getAttribute("data-gap")).toBe("4");
    const bottom = rail.querySelector('[data-testid="duo-edge-rail-bottom"]')!;
    expect(bottom.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
    expect(rail.querySelector('[data-scroll="true"] [aria-label="Back"]')).not.toBeNull();
  } finally {
    await view.dispose();
  }
});

test("centers 44 pt buttons with 6 pt clearance beside a 24x1 group divider", async () => {
  const view = await render(
    <DuoEdgeRail>
      <DuoEdgeRailButton label="Search" icon="magnifyingglass" onPress={() => {}} />
      <DuoEdgeRailDivider />
      <DuoEdgeRailButton label="Add" icon="plus" onPress={() => {}} />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    const buttons = [...rail.querySelectorAll("button")];
    // Standard button 44x44 in the 56 pt column: 6 pt on each side.
    expect(buttons.map((button) => [button.dataset.width, button.dataset.height])).toEqual([
      ["44", "44"],
      ["44", "44"],
    ]);
    // The column centers the drawn buttons: (56 - 44) / 2 on each side.
    const columnWidth = Number.parseFloat(rail.style.width);
    expect(columnWidth).toBe(56);
    expect(
      rail.querySelector<HTMLElement>('[data-scroll="true"]')!.getAttribute("data-align"),
    ).toBe("center");
    for (const button of buttons) {
      expect((columnWidth - Number(button.dataset.width)) / 2).toBe(6);
    }
    const divider = [...rail.querySelectorAll<HTMLElement>("div")].find(
      (element) => element.style.height === "1px",
    )!;
    expect(divider.style.width).toBe("24px");
  } finally {
    await view.dispose();
  }
});

test("pins the bottom group below its own divider, 4 pt apart", async () => {
  const view = await render(
    <DuoEdgeRail bottom={<button aria-label="Keyboard" />}>
      <button aria-label="Back" />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    const bottom = rail.querySelector<HTMLElement>('[data-testid="duo-edge-rail-bottom"]')!;
    expect(bottom.style.gap).toBe("4px");
    expect(bottom.style.paddingTop).toBe("4px");
    const children = [...bottom.children] as HTMLElement[];
    expect(children[0]!.style.width).toBe("24px");
    expect(children[0]!.style.height).toBe("1px");
    expect(children[1]!.getAttribute("aria-label")).toBe("Keyboard");
    // The pinned group comes after the scrolling upper group.
    const toolbar = rail.firstElementChild!;
    expect([...toolbar.children].map((child) => child.getAttribute("data-testid"))).toEqual([
      null,
      "duo-edge-rail-bottom",
    ]);
  } finally {
    await view.dispose();
  }
});

test("the rail stays on the Duo in every posture, including the folded cover", async () => {
  if (isAndroid) return;
  for (const metrics of [
    { hasHinge: true, horizontalSizeClass: "compact" },
    { hasHinge: true, horizontalSizeClass: "regular" },
  ]) {
    env.metrics = metrics as { hasHinge: boolean };
    const view = await render(<Probe />);
    try {
      const probe = view.container.querySelector("span")!;
      expect(probe.getAttribute("data-on")).toBe("true");
    } finally {
      await view.dispose();
    }
  }
});

test("covers the right safe inset and keeps controls above the software keyboard", async () => {
  env.insets = { top: 32, bottom: 20, left: 44, right: 44 };
  const view = await render(
    <DuoEdgeRail keyboardHeight={300}>
      <button aria-label="Back" />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    expect(rail.style.bottom).toBe("0px");
    // 300 pt keyboard and 8 pt clearance, less the 1 pt border.
    expect(rail.style.paddingBottom).toBe("307px");
    expect(rail.style.width).toBe("100px");
    expect(rail.style.paddingRight).toBe("44px");
    // No bottom group without a pinned item.
    expect(rail.querySelector('[data-testid="duo-edge-rail-bottom"]')).toBeNull();
  } finally {
    await view.dispose();
  }
});

test("a sheet's rail starts its buttons at the padding it passes", async () => {
  const view = await render(
    <DuoEdgeRail topPadding={8}>
      <button aria-label="Close" />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    // The sheet's 8 pt clearance, less the 1 pt border.
    expect(rail.style.paddingTop).toBe("7px");
  } finally {
    await view.dispose();
  }
});

test("rail buttons are plain buttons, or tabs with a filled square when selected", async () => {
  const onPress = vi.fn();
  const view = await render(
    <>
      <DuoEdgeRailButton label="Search" icon="magnifyingglass" onPress={onPress} />
      <DuoEdgeRailButton label="Devices" icon="desktopcomputer" selected onPress={onPress} />
      <DuoEdgeRailButton label="Windows" icon="macwindow" selected={false} onPress={onPress} />
      <DuoEdgeRailButton label="Close" icon="xmark" disabled onPress={onPress} />
    </>,
  );
  try {
    const button = (label: string) =>
      view.container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`)!;
    expect(button("Search").getAttribute("role")).toBe("button");
    expect(button("Devices").getAttribute("role")).toBe("tab");
    expect(button("Devices").getAttribute("aria-selected")).toBe("true");
    expect(button("Devices").querySelector("[data-class]")!.getAttribute("data-class")).toContain(
      "bg-subtle-strong",
    );
    expect(button("Devices").querySelector("i")!.getAttribute("data-tint")).toBe(
      "accent-primary-text",
    );
    expect(button("Windows").getAttribute("aria-selected")).toBe("false");
    expect(button("Windows").querySelector("i")!.getAttribute("data-tint")).toBe(
      "accent-foreground",
    );
    expect(button("Close").disabled).toBe(true);
    act(() => button("Search").click());
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await view.dispose();
  }
});
