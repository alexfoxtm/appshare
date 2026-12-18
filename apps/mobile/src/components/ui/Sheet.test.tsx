/**
 * A sheet keeps its title and its one Close in its own header on every device,
 * the iPhone Duo included: the system dismisses it, with no rail of its own.
 */

import { act, type ReactNode, useContext } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  detents: [] as readonly number[],
  header: null as null | { headerRightBarButtonItems?: ReadonlyArray<{ onPress: () => void }> },
  formSheet: null as null | {
    preventNativeDismiss?: boolean;
    onDismiss?: () => void;
    onNativeDismiss?: () => void;
  },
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
  }) => {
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
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: 0 }),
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
vi.mock("../../native/useSystemBars", () => ({ useSystemBars: () => false }));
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

afterEach(() => {
  env.detents = [];
  env.header = null;
  env.formSheet = null;
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

test("Close in the header is disabled while the sheet can't be dismissed", async () => {
  if (isAndroid) return;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}} dismissDisabled>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    const items = env.header!.headerRightBarButtonItems as ReadonlyArray<{ disabled?: boolean }>;
    expect(items).toHaveLength(1);
    expect(items[0]!.disabled).toBe(true);
    expect(env.formSheet!.preventNativeDismiss).toBe(true);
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
    expect(seen.at(-1)).toBe(true);
    await act(async () => env.header!.headerRightBarButtonItems![0]!.onPress());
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

test("the header keeps the one Close on every device, the Duo included", async () => {
  if (isAndroid) return;
  const ui = await render(
    <Sheet title="Add Mac" onClose={() => {}}>
      <p>Steps</p>
    </Sheet>,
  );
  try {
    expect(env.header!.headerRightBarButtonItems).toHaveLength(1);
    await act(async () => env.header!.headerRightBarButtonItems![0]!.onPress());
    expect(ui.container.querySelector('[data-sheet="open"]')).toBeNull();
  } finally {
    await ui.dispose();
  }
});
