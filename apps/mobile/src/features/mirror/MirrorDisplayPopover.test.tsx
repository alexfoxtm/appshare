import { act, type ReactNode, type RefObject } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  RouteShareSelection,
  ShareState,
  Sources,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorStage } from "./MirrorStage";

const native = vi.hoisted(() => ({
  getConnectionState: vi.fn(),
  getSources: vi.fn<() => Promise<Sources>>(),
  shareRoute:
    vi.fn<(owner: string, focus: string, selection: RouteShareSelection) => Promise<void>>(),
  requestWindowChoices: vi.fn<(options?: { page?: number }) => Promise<WindowOffer>>(),
  addListener: vi.fn(),
}));

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
  dismiss: vi.fn<(onClose: () => void) => void>(),
  focus: vi.fn(),
  measure: vi.fn<(callback: (x: number, y: number, w: number, h: number) => void) => void>(),
}));

let live = false;
const connected = () => ({
  phase: "connected", macId: "fixture-mac", macName: "Studio", route: "network", owner: "fixture-owner",
});

vi.mock("expo", () => ({
  requireNativeView: () =>
    ({ accessibilityLabel }: { accessibilityLabel: string }) => (
      <div role="img" aria-label={accessibilityLabel} />
    ),
  requireOptionalNativeModule: () => ({
    ...native,
    prepareHomeRoute: async () => "fixture-owner",
    releaseRoute: async () => {},
    connectRoute: async () => {
      live = true;
      const emit = (event: string, value: unknown) => {
        for (const [name, listener] of native.addListener.mock.calls) {
          if (name === event) listener(value);
        }
      };
      emit("onConnectionStateChanged", await connected());
      emit("onSourcesChanged", await native.getSources());
    },
    getShareState: async () => ({ phase: "none" }),
    beginRouteFocus: () => "fixture-focus",
    endRouteFocus: () => {},
  }),
}));

vi.mock("react-native", () => {
  const Container = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  return {
    View: Container,
    ScrollView: ({ children, ref }: { children: ReactNode; ref?: RefObject<unknown> }) => (
      <div
        ref={(node) => {
          if (ref)
            ref.current = node && {
              getNativeScrollRef: () => ({ measureInWindow: captured.measure }),
            };
        }}
      >
        {children}
      </div>
    ),
    ActivityIndicator: () => null,
    Platform: { OS: "ios" },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => true,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: captured.focus,
      announceForAccessibility: vi.fn(),
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: { addEventListener: () => ({ remove() {} }) },
    useWindowDimensions: () => ({ width: 390, height: 844, fontScale: 1 }),
    Pressable: ({
      accessibilityLabel,
      accessibilityState,
      ref,
      children,
      disabled,
      onPress,
    }: {
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean };
      ref?: RefObject<unknown>;
      children?: ReactNode | (() => ReactNode);
      disabled?: boolean;
      onPress?: () => void;
    }) => (
      <button
        ref={(node) => {
          if (ref) ref.current = node && { measureInWindow: captured.measure };
          if (node && onPress) captured.presses.set(node, onPress);
        }}
        aria-label={accessibilityLabel}
        aria-selected={accessibilityState?.selected}
        disabled={disabled}
        onClick={onPress}
      >
        {typeof children === "function" ? children() : children}
      </button>
    ),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = { addListener: () => () => {} };
  return { useNavigation: () => navigation };
});
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));
vi.mock("react-native-keyboard-controller", () => ({ useKeyboardState: () => 0 }));
vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({ Button: () => null }));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children, onClose }: { children: ReactNode; onClose: () => void }) => {
    captured.dismiss(onClose);
    return <section role="dialog">{children}</section>;
  },
}));
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => null }));
vi.mock("./MirrorControlCapsule", () => ({
  MIRROR_CAPSULE_HEIGHT: 56,
  MIRROR_CAPSULE_IDLE_MS: 5_000,
  MIRROR_DOCKED_TOP_PAD: 12,
  MirrorControlCapsule: (props: { displayName: string; onOpenDisplay: () => void }) => (
    <button aria-label="Open display options" onClick={props.onOpenDisplay}>
      {props.displayName}
    </button>
  ),
  MirrorControlHandle: () => null,
}));

const available: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: true },
  siblings: [{ windowId: 12, app: "Editor", title: "Stale entry" }],
};
const offeredWindow: WindowOffer = {
  offerId: "fixture-offer",
  phase: "ready",
  catalog: "running",
  choices: [{ id: "fixture-choice", app: "Editor", title: "Draft", kind: "window" }],
  page: 0,
  pageCount: 2,
};

async function openPopover() {
  vi.resetAllMocks();
  live = false;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  native.getConnectionState.mockImplementation(async () => live ? connected() : { phase: "idle" });
  let emit!: (sources: Sources) => void;
  let share!: (state: ShareState) => void;
  native.addListener.mockImplementation((event, listener) => {
    if (event === "onSourcesChanged") emit = listener;
    if (event === "onShareStateChanged") share = listener;
    return { remove() {} };
  });
  native.getSources.mockResolvedValue(available);
  native.shareRoute.mockResolvedValue(undefined);
  native.requestWindowChoices.mockResolvedValue(offeredWindow);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () =>
    root.render(
      <MirrorStage
        macId="fixture-mac"
        revision="fixture-revision"
        active
        isRouteActive={() => true}
        subscribeToRouteInactive={() => () => {}}
        onClose={() => {}}
      />,
    ),
  );
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const press = (label: string) => act(async () => button(label)!.click());
  await press("Open display options");
  return {
    button,
    press,
    emit,
    share,
    container,
    callback: (label: string) => captured.presses.get(button(label)!)!,
    sheet: () => container.querySelector('[role="dialog"]'),
    reoffer() {
      emit({ ...available, window: { offered: false } });
      emit(available);
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("retires an open chooser at delivery even when React batches the revoke and reoffer", async () => {
  await using ui = await openPopover();
  const launch = "Share a window";
  await ui.press(launch);
  const paginate = ui.callback("Load more windows");
  const pick = ui.callback("Share Editor, Draft");
  const dismiss = captured.dismiss.mock.lastCall![0];
  const late = Promise.withResolvers<WindowOffer>();
  native.requestWindowChoices.mockReturnValueOnce(late.promise);
  await act(async () => paginate());
  native.requestWindowChoices.mockResolvedValue({ ...offeredWindow, choices: [] });
  await act(async () => {
    ui.callback("Share Editor, Stale entry")();
    ui.reoffer();
    paginate();
  });
  expect(native.requestWindowChoices.mock.calls).toStrictEqual([[{ page: 0 }], [{ page: 1 }]]);
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  expect(ui.button(launch)).not.toBeNull();

  native.requestWindowChoices.mockResolvedValueOnce({
    ...offeredWindow,
    offerId: "fresh",
    choices: [{ ...offeredWindow.choices[0]!, id: "new", title: "New draft" }],
  });
  await ui.press(launch);
  await act(async () => {
    late.resolve({ ...offeredWindow, page: 1 });
    paginate();
    pick();
    dismiss();
  });
  expect(native.requestWindowChoices).toHaveBeenCalledTimes(3);
  expect(native.requestWindowChoices).toHaveBeenLastCalledWith({ page: 0 });
  expect(ui.button("Share Editor, Draft")).toBeNull();
  expect(native.shareRoute).not.toHaveBeenCalled();
  await ui.press("Share Editor, New draft");
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "windowChoice",
    offerId: "fresh",
    choiceId: "new",
  });
});

it("drops queued focus, stale presses and dismissals before the reoffer commits", async () => {
  await using ui = await openPopover();
  const launch = "Share a window";
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  vi.stubGlobal("requestAnimationFrame", frame);
  await ui.press(launch);
  await act(async () => captured.dismiss.mock.lastCall![0]());
  const restore = frame.mock.lastCall![0];
  const oldPress = ui.callback(launch);
  await act(async () => {
    ui.reoffer();
    restore(0);
    oldPress();
  });
  expect(captured.measure).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  await ui.press(launch);
  await act(async () => captured.dismiss.mock.lastCall![0]());
  frame.mock.lastCall![0](0);
  captured.measure.mock.lastCall![0](0, 0, 100, 50);
  const finish = captured.measure.mock.lastCall![0];
  await act(async () => {
    ui.reoffer();
    finish(0, 0, 100, 100);
  });
  expect(captured.focus).not.toHaveBeenCalled();
  await ui.press(launch);
  const pick = ui.callback("Share Editor, Draft");
  const close = captured.dismiss.mock.lastCall![0];
  frame.mockClear();
  await act(async () => {
    ui.reoffer();
    pick();
    close();
  });
  expect(frame).not.toHaveBeenCalled();
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  await act(async () => {
    ui.callback("Start screen mirror")();
    ui.reoffer();
  });
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    displayId: undefined,
  });
});

const screens = {
  ...available,
  screen: {
    ...available.screen,
    displays: [
      { id: "a", name: "Studio" },
      { id: "b", name: "Desk" },
      { id: "c", name: "Desk" },
    ],
  },
};
const sharing = {
  phase: "sharing",
  target: "screen",
  picture: { width: 900, height: 600 },
} as const;

it("keeps the accepted screen through overlapping taps and early catalog changes", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockClear().mockReturnValueOnce(frame.promise);
  native.getConnectionState.mockClear();
  const first = ui.callback("1. Desk");
  const second = ui.callback("2. Desk");
  await act(async () => {
    first();
    second();
  });
  expect(native.getConnectionState).toHaveBeenCalledTimes(1);
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    displayId: "b",
  });
  await act(async () => {
    ui.emit({
      ...screens,
      screen: {
        ...screens.screen,
        currentDisplayId: "b",
        displays: [screens.screen.displays[0]!, { id: "b", name: "Renamed" }],
      },
    });
  });
  const picture = () => ui.container.querySelector('[role="img"]')?.getAttribute("aria-label");
  expect(ui.button("Open display options")?.textContent).toBe("Studio");
  expect(picture()).toBe("Mac screen, Studio");
  expect(ui.button("Studio, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.container.textContent).toContain("Switching to 1. Desk…");
  expect(ui.button("Renamed")?.disabled).toBe(true);
  await act(async () => frame.resolve());
  expect(ui.button("Open display options")?.textContent).toBe("1. Desk");
  expect(picture()).toBe("Mac screen, 1. Desk");
  expect(ui.button("Renamed, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.container.textContent).not.toContain("Switching to");
});

it("keeps the prior picture on rejection and admits a fresh selection", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  native.shareRoute.mockRejectedValueOnce({ code: "notOffered", message: "raw" });
  await ui.press("2. Desk");
  expect(ui.container.textContent).toContain("The Mac is not offering a mirror right now.");
  expect(ui.container.textContent).not.toContain("raw");
  expect(ui.button("Studio, selected")?.disabled).toBe(false);
  await ui.press("1. Desk");
  expect(ui.button("1. Desk, selected")?.disabled).toBe(false);
});
