/**
 * A sheet on the iPhone Duo keeps its title on top and moves Close onto its
 * own right-edge rail; elsewhere Close stays in the header.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  hinge: true,
  right: 0,
  detents: [] as readonly number[],
  header: null as null | { headerRightBarButtonItems?: ReadonlyArray<{ onPress: () => void }> },
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios", isPad: false, Version: "27.1" },
  useWindowDimensions: () => ({ width: 900, height: 1350, fontScale: 1 }),
  View: ({
    children,
    testID,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
  }) => (
    <div data-testid={testID} style={style}>
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll="true">{children}</div>,
  Pressable: ({
    children,
    accessibilityLabel,
    disabled,
    onPress,
    style,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    disabled?: boolean;
    onPress?: () => void;
    style?: object | ((state: { pressed: boolean }) => object);
  }) => {
    const resolved = typeof style === "function" ? style({ pressed: false }) : style;
    return (
      <button
        aria-label={accessibilityLabel}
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
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: env.right }),
  SafeAreaProvider: ({ children }: { children?: ReactNode }) => <>{children}</>,
  SafeAreaView: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));
vi.mock("react-native-screens", () => ({
  FormSheet: (props: { children?: ReactNode; isOpen: boolean; detents: readonly number[] }) => {
    env.detents = props.detents;
    return props.isOpen ? <section data-sheet="open">{props.children}</section> : null;
  },
  ScreenStack: ({ children }: { children?: ReactNode }) => (
    <div data-testid="screen-stack">{children}</div>
  ),
}));
vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
vi.mock("../../native/ThemedScreenStack", () => ({
  NativeScreen: ({ children }: { children?: ReactNode }) => (
    <div data-testid="native-screen">{children}</div>
  ),
  NativeHeader: (props: { headerRightBarButtonItems?: ReadonlyArray<{ onPress: () => void }> }) => {
    env.header = props;
    return <div data-testid="native-header" />;
  },
}));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({ hasHinge: env.hinge }),
}));
vi.mock("./AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <h2>{children}</h2>,
}));
vi.mock("./Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button aria-label={label} onClick={onPress} />
  ),
}));
vi.mock("./AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("./GlassSurface", () => ({
  GlassSurface: ({
    children,
    testID,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
  }) => (
    <div data-testid={testID} style={style}>
      {children}
    </div>
  ),
}));

import { Sheet } from "./Sheet";

// The react project compiles Platform.OS per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

afterEach(() => {
  env.hinge = true;
  env.right = 0;
  env.detents = [];
  env.header = null;
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

test("on the Duo, Close sits on the sheet's own edge rail, not in the header", async () => {
  if (isAndroid) return;
  const onClose = vi.fn();
  const ui = await render(
    <Sheet title="Add Mac" onClose={onClose}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    expect(env.header!.headerRightBarButtonItems).toEqual([]);
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
    // Beside the screen stack, which holds screens only, and flush to the sheet's top.
    expect(rail.closest('[data-testid="screen-stack"]')).toBeNull();
    // 8 pt sheet clearance, less GlassSurface's 1 pt border.
    expect(rail.style.paddingTop).toBe("7px");
    const close = rail.querySelector<HTMLButtonElement>('button[aria-label="Close Add Mac"]')!;
    // The content stops short of the rail.
    const body = ui.container.querySelector("p")!.parentElement!;
    expect(body.style.marginRight).toBe("56px");
    await act(async () => close.click());
    // Close closes the sheet; the presenter hears about it on dismiss.
    expect(ui.container.querySelector('[data-sheet="open"]')).toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("sheet content clears the rail plus the right safe-area inset", async () => {
  if (isAndroid) return;
  env.right = 47;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
    const body = ui.container.querySelector("p")!.parentElement!;
    expect(rail.style.width).toBe("103px");
    expect(body.style.marginRight).toBe("103px");
  } finally {
    await ui.dispose();
  }
});

test("the sheet rail is a flush square column: 8 pt from the sheet top, 44 pt Close", async () => {
  if (isAndroid) return;
  env.right = 47;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
    expect(rail.style.position).toBe("absolute");
    expect(rail.style.top).toBe("0px");
    expect(rail.style.right).toBe("0px");
    expect(rail.style.bottom).toBe("0px");
    // One 56 pt column beside the right safe inset, no outer margin.
    expect(rail.style.width).toBe("103px");
    expect(rail.style.paddingRight).toBe("47px");
    expect(rail.style.borderRadius).toBe("0px");
    // A sheet has no status pill: only the spec's 8 pt sheet top clearance and
    // the 20 pt safe floor, less GlassSurface's 1 pt border.
    expect(rail.style.paddingTop).toBe("7px");
    expect(rail.style.paddingBottom).toBe("19px");
    const buttons = [...rail.querySelectorAll("button")];
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual(["Close Add Mac"]);
    expect([buttons[0]!.dataset.width, buttons[0]!.dataset.height]).toEqual(["44", "44"]);

    // Add Mac has no text field. Model a keyboard left up by the presenting screen.
    const closeBottom =
      1 + Number.parseFloat(rail.style.paddingTop) + Number(buttons[0]!.dataset.height);
    const safeFloor = 1 + Number.parseFloat(rail.style.paddingBottom);
    expect(env.detents).toHaveLength(2);
    for (const detent of env.detents) {
      const sheetHeight = 756 * detent;
      const keyboardOverlap = 318;
      expect(closeBottom + 8).toBeLessThanOrEqual(sheetHeight - keyboardOverlap);
      expect(closeBottom).toBeLessThanOrEqual(sheetHeight - safeFloor);
    }
  } finally {
    await ui.dispose();
  }
});

test("Close on the rail is disabled while the sheet can't be dismissed", async () => {
  if (isAndroid) return;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}} dismissDisabled>
      <p>Scanning</p>
    </Sheet>,
  );
  try {
    const close = ui.container.querySelector<HTMLButtonElement>(
      '[data-testid="sheet-duo-rail"] button[aria-label="Close Add Mac"]',
    )!;
    expect(close.disabled).toBe(true);
  } finally {
    await ui.dispose();
  }
});

test("off the Duo the header keeps Close and there is no rail", async () => {
  if (isAndroid) return;
  env.hinge = false;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    expect(env.header!.headerRightBarButtonItems).toHaveLength(1);
    expect(ui.container.querySelector('[data-testid="sheet-duo-rail"]')).toBeNull();
  } finally {
    await ui.dispose();
  }
});
