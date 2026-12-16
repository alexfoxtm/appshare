/**
 * A sheet on the iPhone Duo keeps its title on top and moves Close onto its
 * own right-edge rail; elsewhere Close stays in the header.
 */

import { act, type ReactNode, useContext } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  hinge: true,
  right: 0,
  barRight: undefined as number | undefined,
  detents: [] as readonly number[],
  header: null as null | { headerRightBarButtonItems?: ReadonlyArray<{ onPress: () => void }> },
  formSheet: null as null | {
    preventNativeDismiss?: boolean;
    onDismiss?: () => void;
    onNativeDismiss?: () => void;
  },
  layout: null as
    | null
    | ((event: { nativeEvent: { layout: { width: number; height: number } } }) => void),
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios", isPad: false, Version: "27.1" },
  useWindowDimensions: () => ({ width: 900, height: 1350, fontScale: 1 }),
  View: ({
    children,
    testID,
    style,
    onLayout,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
    onLayout?: (event: { nativeEvent: { layout: { width: number; height: number } } }) => void;
  }) => {
    if (onLayout) env.layout = onLayout;
    return (
      <div data-testid={testID} style={style}>
        {children}
      </div>
    );
  },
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
  FormSheet: (props: {
    children?: ReactNode;
    isOpen: boolean;
    detents: readonly number[];
    preventNativeDismiss?: boolean;
    onDismiss?: () => void;
    onNativeDismiss?: () => void;
  }) => {
    env.detents = props.detents;
    env.formSheet = props;
    // The native presentation keeps its content mounted through the dismiss
    // animation; only the open flag changes.
    return <section data-sheet={props.isOpen ? "open" : undefined}>{props.children}</section>;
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
  useNativeLayoutMetrics: () => ({
    hasHinge: env.hinge,
    ...(env.barRight === undefined
      ? {}
      : { rightBarInsets: { top: 0, right: env.barRight, bottom: 0, left: 0 } }),
  }),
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
import { SheetOpenContext, SheetRetiredContext } from "./SheetOpenContext";

// The react project compiles Platform.OS per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

// The window behind the sheet. The sheet itself is presented smaller, so a
// rail resolved from the window instead of the presentation would show here.
const SHEET = { width: 900, height: 378 };

afterEach(() => {
  env.hinge = true;
  env.right = 0;
  env.barRight = undefined;
  env.detents = [];
  env.header = null;
  env.formSheet = null;
  env.layout = null;
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

/** The FormSheet's absolute-fill host reports the presented bounds at each detent. */
async function layOut(size: { width: number; height: number }) {
  await act(async () => env.layout?.({ nativeEvent: { layout: size } }));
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
    await layOut(SHEET);
    expect(env.header!.headerRightBarButtonItems).toEqual([]);
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
    // Beside the screen stack, which holds screens only, and flush to the sheet's top.
    expect(rail.closest('[data-testid="screen-stack"]')).toBeNull();
    // The sheet's own safe top, less GlassSurface's 1 pt border: no fixed
    // sheet clearance and no status-pill row.
    expect(rail.style.paddingTop).toBe("31px");
    const close = rail.querySelector<HTMLButtonElement>('button[aria-label="Close Add Mac"]')!;
    // The content stops short of the rail.
    const body = ui.container.querySelector("p")!.parentElement!;
    expect(body.style.marginRight).toBe("56px");
    await act(async () => close.click());
    // Close closes the sheet; the presenter hears about it on dismiss.
    expect(ui.container.querySelector('[data-sheet="open"]')).toBeNull();
    expect(onClose).not.toHaveBeenCalled();
    await act(async () => env.formSheet!.onDismiss!());
    expect(onClose).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

test("sheet content clears one rail band, never the rail plus the right inset", async () => {
  if (isAndroid) return;
  // [right safe inset, native right-bar inset, rail width, reserved band]. The
  // rail is always one flush right band: its width is max(56, right) and the
  // content reserves exactly that band once, never the rail plus the inset.
  for (const [right, barRight, railWidth, reserved] of [
    [0, undefined, 56, 56],
    [47, undefined, 56, 56],
    [84, undefined, 84, 84],
    [84, 0, 84, 84],
  ] as const) {
    env.right = right;
    env.barRight = barRight;
    const ui = await render(
      <Sheet title="Add Mac" onClose={() => {}}>
        <p>Steps</p>
      </Sheet>,
    );
    try {
      await layOut(SHEET);
      const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
      const body = ui.container.querySelector("p")!.parentElement!;
      expect(rail.style.width).toBe(`${railWidth}px`);
      expect(body.style.marginRight).toBe(`${reserved}px`);
      // One surface flush to the presented edge: the panel never sits beside
      // the system band it is part of.
      expect(Number.parseFloat(rail.style.left) + Number.parseFloat(rail.style.width)).toBe(
        SHEET.width,
      );
    } finally {
      await ui.dispose();
    }
  }
});

test("the sheet rail is one square column on the sheet's own bounds at every detent", async () => {
  if (isAndroid) return;
  env.right = 47;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    await layOut(SHEET);
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]')!;
    expect(rail.style.position).toBe("absolute");
    expect(rail.style.top).toBe("0px");
    // One design column flush to the presented edge: 900 - 56.
    expect(rail.style.left).toBe("844px");
    expect(rail.style.width).toBe("56px");
    // The presented sheet, not the 1350 pt window behind it.
    expect(rail.style.height).toBe("378px");
    expect(rail.style.borderRadius).toBe("0px");
    expect(rail.style.paddingRight).toBe("0px");
    expect(rail.style.paddingTop).toBe("31px");
    expect(rail.style.paddingBottom).toBe("19px");
    const buttons = [...rail.querySelectorAll("button")];
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual(["Close Add Mac"]);
    expect([buttons[0]!.dataset.width, buttons[0]!.dataset.height]).toEqual(["44", "44"]);

    // A sheet has no text field, so the IME cannot raise over it. What must hold
    // at each detent is that the panel follows the presented height and the
    // Close hit frame stays above the sheet's safe floor.
    expect(env.detents).toEqual([0.5, 1]);
    for (const detent of env.detents) {
      const sheetHeight = 756 * detent;
      await layOut({ width: SHEET.width, height: sheetHeight });
      expect(rail.style.height).toBe(`${sheetHeight}px`);
      const closeBottom =
        1 + Number.parseFloat(rail.style.paddingTop) + Number(buttons[0]!.dataset.height);
      expect(closeBottom).toBeLessThanOrEqual(sheetHeight - (20 - 1));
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
    // The swipe is held by the same guard, not only the button.
    expect(env.formSheet!.preventNativeDismiss).toBe(true);
  } finally {
    await ui.dispose();
  }
});

test("a caller that keeps Close in the header gets one action and no rail", async () => {
  if (isAndroid) return;
  const onClose = vi.fn();
  const onDuoHeaderCloseRequest = vi.fn();
  const ui = await render(
    <Sheet title="Add Mac" onClose={onClose} onDuoHeaderCloseRequest={onDuoHeaderCloseRequest}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    await layOut(SHEET);
    // Add Mac keeps one native header Close and no second full-height column.
    expect(env.header!.headerRightBarButtonItems).toHaveLength(1);
    expect(ui.container.querySelector('[data-testid="sheet-duo-rail"]')).toBeNull();
    // No rail, no reservation: the body keeps the sheet's full width.
    const body = ui.container.querySelector("p")!.parentElement!;
    expect(body.style.marginRight).toBe("");
    await act(async () => env.header!.headerRightBarButtonItems![0]!.onPress());
    // The caller's request owns the dismissal, not the parent close.
    expect(onDuoHeaderCloseRequest).toHaveBeenCalledTimes(1);
    expect(onClose).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});

test("content is delivered the sheet's open state and stays mounted while closing", async () => {
  if (isAndroid) return;
  const seen: boolean[] = [];
  function Deliver() {
    seen.push(useContext(SheetOpenContext));
    return <p>Steps</p>;
  }
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <Deliver />
    </Sheet>,
  );
  try {
    await layOut(SHEET);
    expect(seen.at(-1)).toBe(true);
    const close = ui.container.querySelector<HTMLButtonElement>(
      '[data-testid="sheet-duo-rail"] button[aria-label="Close Add Mac"]',
    )!;
    await act(async () => close.click());
    // Closing flips the delivered state before the native dismissal completes,
    // so content can stop work while it stays mounted for the animation.
    expect(seen.at(-1)).toBe(false);
    expect(ui.container.querySelector("p")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("a temporary cover suspends the sheet content without retiring it", async () => {
  const seen: Array<{ open: boolean; retired: boolean }> = [];
  function Probe() {
    seen.push({ open: useContext(SheetOpenContext), retired: useContext(SheetRetiredContext) });
    return null;
  }
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <Probe />
    </Sheet>,
  );
  const sheet = env.formSheet as NonNullable<typeof env.formSheet> & {
    onWillDisappear?: () => void;
    onDidAppear?: () => void;
    onDidDisappear?: () => void;
  };
  try {
    expect(seen.at(-1)).toEqual({ open: true, retired: false });
    await act(async () => sheet.onWillDisappear?.());
    expect(seen.at(-1)).toEqual({ open: false, retired: false });
    await act(async () => sheet.onDidAppear?.());
    expect(seen.at(-1)).toEqual({ open: true, retired: false });
    // A covering modal produces did-disappear too: suspended, not retired.
    await act(async () => sheet.onDidDisappear?.());
    expect(seen.at(-1)).toEqual({ open: false, retired: false });
    await act(async () => sheet.onDismiss?.());
    expect(seen.at(-1)).toEqual({ open: false, retired: true });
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
    await layOut(SHEET);
    expect(env.header!.headerRightBarButtonItems).toHaveLength(1);
    expect(ui.container.querySelector('[data-testid="sheet-duo-rail"]')).toBeNull();
    await act(async () => env.header!.headerRightBarButtonItems![0]!.onPress());
    expect(ui.container.querySelector('[data-sheet="open"]')).toBeNull();
  } finally {
    await ui.dispose();
  }
});
