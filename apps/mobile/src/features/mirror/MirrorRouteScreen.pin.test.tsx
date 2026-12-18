/**
 * Screen-level regression pin for the Mirror route's stable frame, independent of the mirror
 * session: title and primary rows of the checking and unavailable states, one primary action
 * (Back) per state, Back disabled but never removed while the capability read pends, the a11y
 * roles of status/reason/action, and no centered-modal trap. Details are in the test names.
 */

import { act, createElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const state = vi.hoisted(() => ({
  mirrorAvailable: null as Promise<boolean> | null,
  resolveMirror: null as ((available: boolean) => void) | null,
  consumed: true,
  stageMounts: 0,
  canGoBack: true,
  goBack: vi.fn(),
  navigate: vi.fn(),
}));

vi.mock("./MirrorOverflowSurface", async () => {
  const { MirrorDismissLayer } = await import("./MirrorChromeSurface");
  return {
    MirrorOverflowSurface: (props: {
      readonly sheet: boolean;
      readonly onDismiss: () => void;
      readonly children?: import("react").ReactNode;
    }) =>
      props.sheet ? (
        <div data-testid="mirror-more-sheet">{props.children}</div>
      ) : (
        <>
          <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={props.onDismiss} />
          {props.children}
        </>
      ),
  };
});
vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => true,
  useNavigation: () => ({
    isFocused: () => true,
    canGoBack: () => state.canGoBack,
    goBack: state.goBack,
    navigate: state.navigate,
    addListener: () => () => {},
  }),
}));

vi.mock("react-native", () => ({
  View: ({
    children,
    className,
    accessibilityViewIsModal,
  }: {
    children?: ReactNode;
    className?: string;
    accessibilityViewIsModal?: boolean;
  }) => (
    <div data-class={className} data-view-is-modal={accessibilityViewIsModal ? "true" : undefined}>
      {children}
    </div>
  ),
  ActivityIndicator: () => <i data-indicator />,
  Platform: { OS: "ios" },
  AppState: {
    get currentState() {
      return "active";
    },
    addEventListener: () => ({ remove: () => {} }),
  },
}));

vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  getAppShareMirror: () => ({ addListener: () => ({ remove: () => {} }) }),
  isHomeMirrorAvailable: () => state.mirrorAvailable,
}));
vi.mock("../connection/savedMacs", () => ({ consumeView: () => state.consumed }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    accessibilityLiveRegion,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "polite" | "assertive";
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    onPress,
    disabled,
    loading,
  }: {
    label: string;
    onPress: () => void;
    disabled?: boolean;
    loading?: boolean;
  }) => (
    <button
      aria-label={label}
      aria-busy={loading || undefined}
      disabled={disabled || loading}
      onClick={disabled || loading ? undefined : onPress}
    >
      {label}
    </button>
  ),
}));
vi.mock("./MirrorStage", () => ({
  MirrorStage: () => {
    state.stageMounts += 1;
    return <div data-stage />;
  },
}));

function reset() {
  state.mirrorAvailable = null;
  state.resolveMirror = null;
  state.consumed = true;
  state.stageMounts = 0;
  state.canGoBack = true;
  state.goBack.mockReset();
  state.navigate.mockReset();
}

const selection = { macId: "mac-1", revision: "r1" };

async function mount() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
  await act(async () => {
    root.render(
      createElement(MirrorRouteScreen, {
        route: { name: "Mirror", key: "mirror-pin", params: { selection } },
      } as never),
    );
  });
  return {
    container,
    buttons: () => [...container.querySelectorAll("button")],
    button: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    text: () => container.textContent ?? "",
    dispose: () => act(async () => root.unmount()),
  };
}

it("states the pending read as a polite status with one enabled exit and no trap", async () => {
  reset();
  state.mirrorAvailable = new Promise((resolve) => {
    state.resolveMirror = resolve;
  });
  const ui = await mount();
  try {
    // Title/rows: the pending state names itself and nothing else claims to be ready.
    expect(ui.text()).toContain("Checking Mirror availability");
    expect(ui.container.querySelector('[aria-live="polite"]')!.textContent).toBe(
      "Checking Mirror availability",
    );
    // One action per state, and it is the exit: enabled while loading.
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual(["Back"]);
    const back = ui.button("Back")!;
    expect(back.disabled).toBe(false);
    expect(back.getAttribute("aria-busy")).toBeNull();
    // No centered-modal trap: no dialog surface, no modal view, and the stage
    // is not up yet.
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
    expect(ui.container.querySelector('[aria-modal="true"]')).toBeNull();
    expect(ui.container.querySelector('[data-view-is-modal="true"]')).toBeNull();
    expect(state.stageMounts).toBe(0);

    // The read settles unavailable: a header reason, the same single exit.
    await act(async () => state.resolveMirror!(false));
    expect(ui.text()).toContain("Mirror isn’t available");
    expect(ui.text()).toContain("Open a saved Mac to start mirroring.");
    expect(ui.container.querySelector('[role="header"]')!.textContent).toBe(
      "Mirror isn’t available",
    );
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual(["Back"]);
    expect(ui.button("Back")!.disabled).toBe(false);
    expect(state.stageMounts).toBe(0);
  } finally {
    await ui.dispose();
  }
});

it("opens Connections when Back has no history to pop", async () => {
  reset();
  // No selection can be admitted: the fallback is up synchronously.
  state.consumed = false;
  state.canGoBack = false;
  const ui = await mount();
  try {
    act(() => ui.button("Back")!.click());
    expect(state.navigate).toHaveBeenCalledExactlyOnceWith("Connections");
    expect(state.goBack).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});
