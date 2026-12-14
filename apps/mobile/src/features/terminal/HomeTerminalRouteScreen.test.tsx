import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { TerminalSelection } from "../connection/terminalSelection";
import type { HomeTerminalSnapshot } from "./homeTerminalRegistry";
import type { RootStackParamList } from "../../Stack";
import type { RouteProp } from "@react-navigation/native";

const harness = vi.hoisted(() => ({
  focused: true,
  focusListeners: new Set<() => void>(),
  appState: "active" as string,
  appListeners: [] as Array<(state: string) => void>,
  navigation: {
    canGoBack: vi.fn(() => true),
    goBack: vi.fn(),
    navigate: vi.fn(),
    addListener: vi.fn(() => () => {}),
  },
  registry: {
    open: vi.fn(),
    attach: vi.fn(),
    detach: vi.fn(),
    setRect: vi.fn(),
    end: vi.fn(),
    sendKey: vi.fn(async () => true),
  },
  snapshot: { session: null, ended: null } as HomeTerminalSnapshot,
  consume: true,
  measure: null as
    | null
    | ((callback: (x: number, y: number, width: number, height: number) => void) => void),
}));

vi.mock("@react-navigation/native", async () => {
  const React = await import("react");
  return {
    useNavigation: () => harness.navigation,
    // The real hook subscribes; a plain read would let React Compiler skip the
    // child element and never observe the change.
    useIsFocused: () =>
      React.useSyncExternalStore(
        (listener: () => void) => {
          harness.focusListeners.add(listener);
          return () => harness.focusListeners.delete(listener);
        },
        () => harness.focused,
      ),
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  const View = React.forwardRef(
    (props: { readonly children?: ReactNode }, ref: React.Ref<unknown>) => {
      React.useImperativeHandle(ref, () => ({
        measureInWindow: (
          callback: (x: number, y: number, width: number, height: number) => void,
        ) => {
          if (harness.measure) harness.measure(callback);
        },
      }));
      return React.createElement("div", null, props.children);
    },
  );
  return {
    Platform: { OS: "ios" },
    ActivityIndicator: () => null,
    AppState: {
      get currentState() {
        return harness.appState;
      },
      addEventListener: (_event: string, listener: (state: string) => void) => {
        harness.appListeners.push(listener);
        return {
          remove: () => {
            const index = harness.appListeners.indexOf(listener);
            if (index >= 0) harness.appListeners.splice(index, 1);
          },
        };
      },
    },
    Pressable: (props: {
      readonly accessibilityLabel?: string;
      readonly onPress?: () => void;
      readonly children?: ReactNode;
    }) =>
      React.createElement(
        "button",
        { "data-label": props.accessibilityLabel, onClick: props.onPress },
        props.children,
      ),
    StyleSheet: {
      absoluteFill: {},
      create: <T,>(styles: T) => styles,
    },
    View,
  };
});

vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (selector: (state: { isVisible: boolean; height: number }) => unknown) =>
    selector({ isVisible: false, height: 0 }),
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ left: 0, right: 0, top: 0, bottom: 0 }),
}));

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/useToolbarLayout", () => ({
  useToolbarLayout: () => ({ height: 44, paddingTop: 0, paddingBottom: 0 }),
}));
vi.mock("../../components/ui/Menu", async () => {
  const React = await import("react");
  return {
    Menu: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});
vi.mock("../../components/ui/menuActionItems", () => ({
  findAppBarMenuItem: () => null,
  menuActionsFromAppBarItems: () => [],
}));
vi.mock("../../components/ui/IconButton", () => ({ IconButton: () => null }));
vi.mock("../../lib/appearancePreferences", () => ({
  stepTerminalFontSize: (size: number, direction: number) => size + direction,
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    appearance: { terminalFontSize: 10.5 },
    themeAppearance: "dark",
    themeId: "default",
    setTerminalFontSize: vi.fn(),
  }),
}));

vi.mock("./TerminalAccessory", () => ({
  TerminalAccessory: () => null,
  TERMINAL_ACCESSORY_HEIGHT: 48,
  useTerminalFontMenu: () => ({ items: [] }),
}));

vi.mock("./terminalTheme", () => ({
  getMobileTerminalTheme: () => ({
    background: "#000000",
    foreground: "#ffffff",
    mutedForeground: "#888888",
  }),
}));

vi.mock("../connection/terminalSelection", () => ({
  consumeTerminal: () => harness.consume,
}));

vi.mock("./HomeTerminalProvider", () => ({
  useHomeTerminalRegistry: () => harness.registry,
  useHomeTerminalSnapshot: () => harness.snapshot,
}));

import { HomeTerminalRouteScreen } from "./HomeTerminalRouteScreen";

const selection: TerminalSelection = {
  macId: "MACMACMACMACMAC1",
  revision: "rev-1",
  owner: "owner-a",
};

function route(): RouteProp<RootStackParamList, "HomeTerminal"> {
  return { key: "route-1", name: "HomeTerminal", params: { selection } };
}

async function setup(
  options: {
    readonly open?: unknown;
    readonly snapshot?: HomeTerminalSnapshot;
    readonly consume?: boolean;
  } = {},
) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  harness.focused = true;
  harness.focusListeners.clear();
  harness.appState = "active";
  harness.appListeners.length = 0;
  harness.consume = options.consume ?? true;
  harness.measure = (callback) => callback(6, 100, 320, 480);
  harness.registry.open.mockReturnValue(
    options.open ?? { kind: "opened", owner: "owner-a", resumed: false },
  );
  harness.registry.attach.mockClear();
  harness.registry.detach.mockClear();
  harness.registry.setRect.mockClear();
  harness.registry.end.mockClear();
  harness.registry.sendKey.mockClear();
  harness.navigation.canGoBack.mockReturnValue(true);
  harness.navigation.goBack.mockClear();
  harness.navigation.navigate.mockClear();
  harness.snapshot = options.snapshot ?? { session: null, ended: null };
  const container = document.createElement("div");
  const root = createRoot(container);
  const render = () =>
    act(async () => {
      root.render(<HomeTerminalRouteScreen route={route()} />);
    });
  await render();
  return {
    container,
    render,
    text: () => container.textContent ?? "",
    async setFocused(focused: boolean) {
      harness.focused = focused;
      await act(async () => {
        harness.focusListeners.forEach((listener) => listener());
      });
    },
    press(label: string) {
      const button = container.querySelector(`button[data-label="${label}"]`);
      if (!button) throw new Error(`No button ${label}`);
      act(() => (button as HTMLButtonElement).click());
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
    },
  };
}

function readySession() {
  return {
    key: `${selection.macId}:${selection.revision}`,
    macId: selection.macId,
    revision: selection.revision,
    owner: selection.owner,
    phase: "ready" as const,
    viewerActive: true,
    rect: { x: 6, y: 100, width: 320, height: 480 },
    reserved: true,
  };
}

it("publishes the measured content rect to the hoisted host", async () => {
  await using _screen = await setup();
  expect(harness.registry.setRect).toHaveBeenCalledWith("owner-a", {
    x: 6,
    y: 100,
    width: 320,
    height: 480,
  });
});

it("keeps the owner when the route blurs and does not end it", async () => {
  await using screen = await setup();
  expect(harness.registry.attach).toHaveBeenCalledWith("owner-a");

  await screen.setFocused(false);
  expect(harness.registry.detach).toHaveBeenCalledWith("owner-a");
  expect(harness.registry.end).not.toHaveBeenCalled();
});

it("keeps the owner when the route unmounts from Back", async () => {
  const screen = await setup();
  screen.press("Back");
  expect(harness.navigation.goBack).toHaveBeenCalledTimes(1);
  expect(harness.registry.end).not.toHaveBeenCalled();
  await screen[Symbol.asyncDispose]();
  expect(harness.registry.detach).toHaveBeenCalledWith("owner-a");
  expect(harness.registry.end).not.toHaveBeenCalled();
});

it("ends the terminal from the trash and leaves", async () => {
  await using screen = await setup({ snapshot: { session: readySession(), ended: null } });
  screen.press("End terminal");
  expect(harness.registry.end).toHaveBeenCalledExactlyOnceWith("owner-a");
  expect(harness.navigation.goBack).toHaveBeenCalledTimes(1);
});

it("shows the different-Mac refusal instead of opening", async () => {
  await using screen = await setup({ open: { kind: "refused", reason: "another-terminal" } });
  expect(screen.text()).toContain("Another Terminal is still running.");
  expect(screen.text()).toContain("Open it and end it before starting a new one.");
});

it("shows the unavailable copy without a native bridge", async () => {
  await using screen = await setup({ open: { kind: "unavailable" } });
  expect(screen.text()).toContain("Terminal isn’t available on this version.");
});

it("shows the rejected copy when the press handoff is gone", async () => {
  await using screen = await setup({ consume: false });
  expect(screen.text()).toContain("This Terminal session is no longer available.");
});
