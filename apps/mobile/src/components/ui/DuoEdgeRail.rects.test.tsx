/**
 * The REAL GlassSurface inside the Duo rail. Its edge treatment reserves a 1 pt
 * border on every side inside the panel's box (React Native lays out
 * border-box), so the rail's padding has to give that border back for the
 * spec's item rects to land where they say.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  insets: { top: 32, bottom: 20, left: 0, right: 0 },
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
      contentContainerStyle?: { alignItems?: string; gap?: number };
    }) => (
      <div
        data-scroll="true"
        data-align={props.contentContainerStyle?.alignItems}
        data-gap={props.contentContainerStyle?.gap}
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
  useNativeLayoutMetrics: () => ({ hasHinge: true, width: 1024, height: 768 }),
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
