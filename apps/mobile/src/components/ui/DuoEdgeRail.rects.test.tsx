/**
 * The REAL GlassSurface inside the Duo rail. Its edge treatment reserves a 1 pt
 * border on every side inside the panel's box (React Native lays out
 * border-box), so the rail's padding has to give that border back for the
 * spec's item rects to land where they say.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  insets: { top: 32, bottom: 20, left: 0, right: 0 } as {
    top: number;
    bottom: number;
    left: number;
    right: number;
  },
  metrics: { hasHinge: true, width: 1024, height: 768 } as {
    hasHinge: boolean;
    width: number;
    height: number;
    rightBarInsets?: { top: number; right: number; bottom: number; left: number };
    reservedRegions?: {
      kind: "division" | "occlusion";
      x: number;
      y: number;
      width: number;
      height: number;
    }[];
  },
}));

vi.mock("react-native", () => {
  const css = (style: unknown): object =>
    Array.isArray(style)
      ? Object.assign(
          {},
          ...style.flat(Infinity).filter((part) => part && typeof part === "object"),
        )
      : ((style ?? {}) as object);
  return {
    Platform: { OS: "ios", isPad: false },
    View: (props: {
      children?: ReactNode;
      style?: unknown;
      testID?: string;
      className?: string;
    }) => (
      <div
        data-testid={props.testID}
        data-class={props.className}
        style={css(props.style) as never}
      >
        {props.children}
      </div>
    ),
    ScrollView: (props: {
      children?: ReactNode;
      style?: unknown;
      contentContainerStyle?: {
        alignItems?: string;
        gap?: number;
        paddingLeft?: number;
        paddingRight?: number;
      };
    }) => (
      <div
        data-scroll="true"
        data-align={props.contentContainerStyle?.alignItems}
        data-gap={props.contentContainerStyle?.gap}
        data-pad-left={props.contentContainerStyle?.paddingLeft}
        data-pad-right={props.contentContainerStyle?.paddingRight}
        style={css(props.style) as never}
      >
        {props.children}
      </div>
    ),
    Pressable: (props: {
      children?: ReactNode;
      accessibilityLabel?: string;
      onPress?: () => void;
      style?: object | ((state: { pressed: boolean }) => object);
    }) => {
      const resolved =
        typeof props.style === "function" ? props.style({ pressed: false }) : props.style;
      return (
        <button
          aria-label={props.accessibilityLabel}
          data-width={(resolved as { width?: number })?.width}
          data-height={(resolved as { height?: number })?.height}
          onClick={props.onPress}
        >
          {props.children}
        </button>
      );
    },
  };
});
vi.mock("react-native-safe-area-context", () => ({ useSafeAreaInsets: () => env.insets }));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => env.metrics,
}));
// The iOS glass branch of GlassSurface, where the chrome border is applied.
vi.mock("expo-glass-effect", async () => {
  const { createElement } = await import("react");
  const flatten = (style: unknown): object | undefined =>
    Array.isArray(style)
      ? Object.assign(
          {},
          ...style.flat(Infinity).filter((part) => part && typeof part === "object"),
        )
      : (style as object | undefined);
  return {
    isGlassEffectAPIAvailable: () => true,
    GlassView: (props: {
      children?: unknown;
      style?: unknown;
      className?: string;
      testID?: string;
    }) =>
      createElement(
        "div",
        {
          "data-testid": props.testID,
          "data-class": props.className,
          style: flatten(props.style),
        },
        props.children as never,
      ),
  };
});
vi.mock("uniwind", () => ({ withUniwind: (component: unknown) => component }));
vi.mock("expo-blur", () => ({ BlurView: () => null }));
vi.mock("../../features/settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark", themeVariables: {} }),
}));
vi.mock("./AppSymbol", () => ({ SymbolView: () => null }));

import { DuoEdgeRail, DuoEdgeRailButton } from "./DuoEdgeRail";

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

afterEach(() => {
  env.insets = { top: 32, bottom: 20, left: 0, right: 0 };
  env.metrics = { hasHinge: true, width: 1024, height: 768 };
  vi.unstubAllGlobals();
});

test("the real GlassSurface's border leaves the rail's items on the exact spec rects", async () => {
  const view = await render(
    <DuoEdgeRail bottom={<DuoEdgeRailButton label="Keyboard" onPress={() => {}} />}>
      <DuoEdgeRailButton label="Back" onPress={() => {}} />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    const classes = rail.getAttribute("data-class") ?? "";
    // Reserve the 1 pt border but only draw the content-side edge.
    expect(classes).toMatch(/(^| )border( |$)/);
    expect(classes).toContain("border-transparent");
    expect(classes).toContain("border-l-border");

    const SCREEN = { width: 1024, height: 768 };
    // Tailwind `border`: 1 pt on every side.
    const BORDER = 1;
    const style = rail.style;
    expect(style.position).toBe("absolute");
    expect(style.left).toBe("968px");
    expect(style.height).toBe("768px");
    expect(style.width).toBe("56px");

    const panel = { x: SCREEN.width - 56, y: 0, width: 56, height: SCREEN.height };
    const inner = {
      x: panel.x + BORDER,
      y: panel.y + BORDER,
      width: panel.width - BORDER * 2,
      height: panel.height - BORDER * 2,
    };
    const items = {
      x: inner.x,
      y: inner.y + Number.parseFloat(style.paddingTop),
      width: inner.width,
      height:
        inner.height - Number.parseFloat(style.paddingTop) - Number.parseFloat(style.paddingBottom),
    };
    // The confirmed column: the 32 pt safe top to the 20 pt safe floor.
    expect(items).toEqual({ x: 969, y: 32, width: 54, height: 716 });

    const back = view.container.querySelector<HTMLButtonElement>('button[aria-label="Back"]')!;
    const button = {
      x: items.x + (items.width - Number(back.dataset.width)) / 2,
      // The scroll content reserves the hit slop above the first target.
      y: items.y + 2,
      width: Number(back.dataset.width),
      height: Number(back.dataset.height),
    };
    expect(button).toEqual({ x: 974, y: 34, width: 44, height: 44 });
    // 6 pt from the panel's outside edge, 5 pt inside the hairline.
    expect(button.x - panel.x).toBe(6);
    expect(button.x - inner.x).toBe(5);

    const bottom = rail.querySelector<HTMLElement>('[data-testid="duo-edge-rail-bottom"]')!;
    expect([bottom.style.paddingBottom, bottom.style.gap]).toEqual(["2px", "4px"]);
    expect(bottom.querySelector<HTMLElement>('button[aria-label="Keyboard"]')!.dataset.height).toBe(
      "44",
    );
  } finally {
    await view.dispose();
  }
});

test("a 59 pt right inset keeps the panel on the hardware edge in both orientations", async () => {
  for (const { name, size } of [
    { name: "landscape", size: { width: 951, height: 669 } },
    { name: "portrait", size: { width: 669, height: 951 } },
  ] as const) {
    env.insets = { top: 0, bottom: 34, left: 0, right: 59 };
    env.metrics = {
      hasHinge: true,
      ...size,
      rightBarInsets: { top: 0, right: 59, bottom: 0, left: 0 },
    };
    const view = await render(
      <DuoEdgeRail>
        <DuoEdgeRailButton label="Back" onPress={() => {}} />
      </DuoEdgeRail>,
    );
    try {
      const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
      const left = Number.parseFloat(rail.style.left);
      const width = Number.parseFloat(rail.style.width);
      // The panel covers the safe-area inset and the 56 pt column, and its
      // right edge is the hardware edge - no bare strip between them.
      expect(width, name).toBe(56 + 59);
      expect(left + width, name).toBe(size.width);
      const scroll = rail.querySelector<HTMLElement>('[data-scroll="true"]')!;
      // The column is padded off the window side by the whole inset.
      expect(scroll.dataset.padLeft, name).toBe("0");
      expect(scroll.dataset.padRight, name).toBe("59");
      const back = rail.querySelector<HTMLButtonElement>('button[aria-label="Back"]')!;
      const inner = width - 2;
      const padLeft = Number(scroll.dataset.padLeft);
      const padRight = Number(scroll.dataset.padRight);
      const buttonX =
        left + 1 + padLeft + (inner - padLeft - padRight - Number(back.dataset.width)) / 2;
      // 56 pt column centered on W - 59 - 28; the 44 pt target inside it.
      expect(buttonX, name).toBe(size.width - 59 - 28 - 22);
    } finally {
      await view.dispose();
    }
  }
});

test("a clamped target renders on its clamped axis, not on the band's", async () => {
  // 951 wide, 84 pt system band, native bar's right edge at 951 - 36 = 915.
  env.insets = { top: 60, bottom: 34, left: 0, right: 84 };
  env.metrics = {
    hasHinge: true,
    width: 951,
    height: 669,
    rightBarInsets: { top: 60, right: 36, bottom: 0, left: 0 },
  };
  const view = await render(
    <DuoEdgeRail bottom={<DuoEdgeRailButton label="Keyboard" onPress={() => {}} />}>
      <DuoEdgeRailButton label="Back" onPress={() => {}} />
    </DuoEdgeRail>,
  );
  try {
    const rail = view.container.querySelector<HTMLElement>('[data-testid="duo-edge-rail"]')!;
    // The band is kept; only the column moves inside it.
    expect(rail.style.left).toBe("867px");
    expect(rail.style.width).toBe("84px");

    const BORDER = 1;
    const innerX = 867 + BORDER; // 868
    const innerWidth = 84 - BORDER * 2; // 82

    const scroll = rail.querySelector<HTMLElement>('[data-scroll="true"]')!;
    const padLeft = Number(scroll.dataset.padLeft);
    const padRight = Number(scroll.dataset.padRight);
    // The content area centers on the clamped 891, i.e. 23 pt into the inner box.
    expect(padLeft).toBe(0);
    expect(padRight).toBe(innerWidth - 23 * 2); // 36

    const back = rail.querySelector<HTMLButtonElement>('button[aria-label="Back"]')!;
    const contentWidth = innerWidth - padLeft - padRight; // 46
    const buttonX = innerX + (contentWidth - Number(back.dataset.width)) / 2;
    expect(buttonX).toBe(869);
    // The 2 pt hit slop ends exactly on the bar's right limit.
    expect(buttonX + Number(back.dataset.width) + 2).toBe(915);
    // Centering on the band's 909 axis would end the hit frame 18 pt over.
    const centered = innerX + (innerWidth - Number(back.dataset.width)) / 2;
    expect(centered).toBe(887);
    expect(centered + 44 + 2).toBe(933);
    expect(933 - 915).toBe(18);

    const bottom = rail.querySelector<HTMLElement>('[data-testid="duo-edge-rail-bottom"]')!;
    expect([bottom.style.paddingLeft, bottom.style.paddingRight]).toEqual(["0px", "36px"]);
    const keyboard = bottom.querySelector<HTMLButtonElement>('button[aria-label="Keyboard"]')!;
    // The pinned foot shares the same lane as the scrolling targets.
    expect(innerX + (contentWidth - Number(keyboard.dataset.width)) / 2).toBe(869);
  } finally {
    await view.dispose();
  }
});

test("a rail with no confirmed interval mounts no interactive controls", async () => {
  env.insets = { top: 32, bottom: 20, left: 0, right: 0 };
  env.metrics = {
    hasHinge: true,
    width: 1024,
    height: 768,
    reservedRegions: [{ kind: "occlusion", x: 0, y: 0, width: 1024, height: 768 }],
  };
  const view = await render(
    <DuoEdgeRail bottom={<DuoEdgeRailButton label="Keyboard" onPress={() => {}} />}>
      <DuoEdgeRailButton label="Back" onPress={() => {}} />
    </DuoEdgeRail>,
  );
  try {
    expect(view.container.querySelector("button")).toBeNull();
    expect(view.container.querySelector('[data-testid="duo-edge-rail-bottom"]')).toBeNull();
    expect(view.container.querySelector('[data-testid="duo-edge-rail-bottom-inline"]')).toBeNull();
  } finally {
    await view.dispose();
  }
});
