import { act, type CSSProperties, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import type { MirrorRect } from "./mirrorLayout.ts";
import {
  MirrorCornerButtons,
  MirrorTopBar,
  type MirrorChromeActions,
  type MirrorKeyboardControl,
} from "./MirrorChromeSurface";

/**
 * The top bar and the corner buttons are the Galaxy/iPad grammar from the Neon
 * rail spec §4.1–4.2. These tests mount the real components against DOM
 * stand-ins and pin the contract the stage relies on: one-line order, exact
 * round targets and icons, disabled states, the capability gate on Clipboard,
 * and an anchored bar that never becomes a centered modal.
 */

const environment = vi.hoisted(() => ({
  /** The Android grammar is the lane's target; iOS is pinned for its sizes. */
  platform: "android" as "android" | "ios",
  /** Every SymbolView the chrome drew in the last render. */
  symbols: [] as Array<{ name: string; size: number; tint: string | undefined }>,
}));

/**
 * The source is compiled per platform (Expo inlines Platform.OS), so one run
 * follows the transform's platform. The suite runs the iOS table by default;
 * `T3_MOBILE_TEST_PLATFORM=android` runs the Android table.
 */
const testPlatform = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";
const specTarget = testPlatform === "android" ? { size: 48, icon: 22 } : { size: 44, icon: 18 };

/** RN style props as a DOM style object; only what the chrome actually draws. */
const domStyles = vi.hoisted(() => {
  const flatten = (style: unknown): Record<string, unknown> | undefined => {
    if (Array.isArray(style)) {
      return style.reduce<Record<string, unknown>>(
        (flat, entry) => Object.assign(flat, flatten(entry)),
        {},
      );
    }
    return style && typeof style === "object"
      ? { ...(style as Record<string, unknown>) }
      : undefined;
  };
  return {
    toDom(style: unknown): Record<string, unknown> | undefined {
      const flat = flatten(style);
      if (flat === undefined) return undefined;
      const { transform, ...rest } = flat;
      if (Array.isArray(transform)) {
        rest.transform = transform
          .flatMap((entry) =>
            Object.entries(entry as Record<string, number | string>).map(([key, value]) =>
              key.startsWith("translate") && typeof value === "number"
                ? `${key}(${value}px)`
                : `${key}(${String(value)})`,
            ),
          )
          .join(" ");
      }
      return rest;
    },
  };
});

vi.mock("react-native", () => {
  const View = ({
    children,
    style,
    testID,
  }: {
    children?: ReactNode;
    style?: unknown;
    testID?: string;
  }) => (
    <div data-testid={testID} style={domStyles.toDom(style) as CSSProperties | undefined}>
      {children}
    </div>
  );
  return {
    View,
    ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    Platform: {
      get OS() {
        return environment.platform;
      },
    },
    Pressable: ({
      accessibilityLabel,
      accessibilityRole,
      accessibilityState,
      children,
      disabled,
      onPress,
      style,
    }: {
      accessibilityLabel?: string;
      accessibilityRole?: string;
      accessibilityState?: { disabled?: boolean; selected?: boolean };
      children?: ReactNode | (() => ReactNode);
      disabled?: boolean;
      onPress?: () => void;
      style?: unknown;
    }) => (
      <button
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        aria-disabled={accessibilityState?.disabled}
        aria-selected={accessibilityState?.selected}
        disabled={disabled}
        onClick={onPress}
        style={domStyles.toDom(style) as CSSProperties | undefined}
      >
        {typeof children === "function" ? children() : children}
      </button>
    ),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    size,
    tintColorClassName,
  }: {
    name: string | { ios: string; android: string };
    size: number;
    tintColorClassName?: string;
  }) => {
    const resolved =
      typeof name === "string"
        ? name
        : environment.platform === "android"
          ? name.android
          : name.ios;
    environment.symbols.push({ name: resolved, size, tint: tintColorClassName });
    return <span data-symbol={resolved} data-size={size} />;
  },
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));

vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));

const rect = (x: number, y: number, width: number, height: number): MirrorRect => ({
  x,
  y,
  width,
  height,
});

function actions(overrides: Partial<MirrorChromeActions> = {}): MirrorChromeActions {
  return {
    displayName: "Studio Display",
    displayDisabled: false,
    onOpenDisplay: vi.fn(),
    onDisconnect: vi.fn(),
    onHelp: vi.fn(),
    onOverflow: vi.fn(),
    helpVisible: true,
    ...overrides,
  };
}

function keyboardControl(overrides: Partial<MirrorKeyboardControl> = {}): MirrorKeyboardControl {
  return { checked: false, disabled: false, onToggle: vi.fn(), ...overrides };
}

function render(element: ReactElement) {
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(element));
  return {
    container,
    unmount() {
      act(() => root.unmount());
    },
  };
}

function button(container: HTMLElement, label: string): HTMLButtonElement | null {
  return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
}

function labels(container: HTMLElement): Array<string | null> {
  return [...container.querySelectorAll("button")].map((entry) => entry.getAttribute("aria-label"));
}

beforeEach(() => {
  environment.platform = testPlatform;
  environment.symbols.length = 0;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
});

it("draws the bar left to right: X, Display title, ?, overflow (Keyboard folds before ?)", () => {
  const ui = render(
    <MirrorTopBar rect={rect(0, 0, 390, 56)} {...actions()} keyboard={keyboardControl()} />,
  );
  expect(labels(ui.container)).toEqual([
    "Disconnect",
    "Open display options",
    "Show keyboard",
    "Gestures and help",
    "More options",
  ]);
  // The title names the active screen inside the picker trigger.
  expect(ui.container.textContent).toContain("Studio Display");
  ui.unmount();

  const resting = render(
    <MirrorTopBar rect={rect(0, 0, 390, 56)} {...actions()} keyboard={null} />,
  );
  expect(labels(resting.container)).toEqual([
    "Disconnect",
    "Open display options",
    "Gestures and help",
    "More options",
  ]);
  resting.unmount();

  // Under 360 dp the stage folds help into overflow: the bar drops ?, not X or ⋯.
  const folded = render(
    <MirrorTopBar
      rect={rect(0, 0, 320, 56)}
      {...actions({ helpVisible: false })}
      keyboard={null}
    />,
  );
  expect(labels(folded.container)).toEqual(["Disconnect", "Open display options", "More options"]);
  folded.unmount();
});

it("keeps exact round targets and icons from the spec's platform table", () => {
  const ui = render(
    <MirrorTopBar
      rect={rect(12, 32, 366, testPlatform === "android" ? 56 : 52)}
      {...actions()}
      keyboard={null}
    />,
  );
  const bar = ui.container.querySelector<HTMLElement>('[data-testid="mirror-chrome"]')!;
  // The bar is exactly the reserved rect the chrome model hands it.
  expect({
    position: bar.style.position,
    left: bar.style.left,
    top: bar.style.top,
    width: bar.style.width,
    height: bar.style.height,
  }).toEqual({
    position: "absolute",
    left: "12px",
    top: "32px",
    width: "366px",
    height: testPlatform === "android" ? "56px" : "52px",
  });
  for (const label of ["Disconnect", "Gestures and help", "More options"]) {
    const control = button(ui.container, label)!;
    expect({ width: control.style.width, height: control.style.height }, label).toEqual({
      width: `${specTarget.size}px`,
      height: `${specTarget.size}px`,
    });
  }
  expect(
    environment.symbols.filter((entry) => entry.name === "close" || entry.name === "xmark"),
  ).toEqual([
    {
      name: testPlatform === "android" ? "close" : "xmark",
      size: specTarget.icon,
      tint: "accent-danger-foreground",
    },
  ]);
  expect(environment.symbols.find((entry) => entry.name === "ellipsis")?.size).toBe(
    specTarget.icon,
  );
  // The avatar stays 28 dp and the title 15 sp on both platforms.
  expect(environment.symbols.find((entry) => entry.name === "desktopcomputer")?.size).toBe(16);
  ui.unmount();
});

it("keeps the bar one line with no centered modal surface", () => {
  const bar = actions();
  const ui = render(<MirrorTopBar rect={rect(0, 0, 390, 56)} {...bar} keyboard={null} />);
  expect(ui.container.querySelector('[role="dialog"], [aria-modal="true"]')).toBeNull();
  button(ui.container, "Open display options")!.click();
  // The trigger reports the press; the anchored picker is the stage's, never a
  // centered card mounted by the bar itself.
  expect(bar.onOpenDisplay).toHaveBeenCalledTimes(1);
  expect(ui.container.querySelector('[role="dialog"], [aria-modal="true"]')).toBeNull();
  ui.unmount();
});

it("disables Display and Keyboard with the session and ignores their presses", () => {
  const bar = actions({ displayDisabled: true });
  const keyboard = keyboardControl({ disabled: true });
  const ui = render(<MirrorTopBar rect={rect(0, 0, 390, 56)} {...bar} keyboard={keyboard} />);
  const display = button(ui.container, "Open display options")!;
  expect(display.disabled).toBe(true);
  expect(display.getAttribute("aria-disabled")).toBe("true");
  display.click();
  expect(bar.onOpenDisplay).not.toHaveBeenCalled();

  const keys = button(ui.container, "Show keyboard")!;
  expect(keys.disabled).toBe(true);
  expect(keys.getAttribute("aria-disabled")).toBe("true");
  keys.click();
  expect(keyboard.onToggle).not.toHaveBeenCalled();

  // X stays live: a teardown must always be reachable.
  expect(button(ui.container, "Disconnect")!.disabled).toBe(false);
  ui.unmount();
});

it("draws Keyboard bottom-right and hides Clipboard until a native capability exists", () => {
  const keyboardRect = rect(330, 780, 48, 48);
  const clipboardRect = rect(12, 780, 48, 48);

  const empty = render(
    <MirrorCornerButtons keyboardRect={null} clipboardRect={null} keyboard={null} />,
  );
  expect(empty.container.querySelectorAll("button")).toHaveLength(0);
  empty.unmount();

  // A rect alone is not a capability: no fake or dead Clipboard button.
  const rectOnly = render(
    <MirrorCornerButtons keyboardRect={null} clipboardRect={clipboardRect} keyboard={null} />,
  );
  expect(rectOnly.container.querySelectorAll("button")).toHaveLength(0);
  rectOnly.unmount();

  const onClipboard = vi.fn();
  const keyboard = keyboardControl();
  const ui = render(
    <MirrorCornerButtons
      keyboardRect={keyboardRect}
      clipboardRect={clipboardRect}
      keyboard={keyboard}
      onClipboard={onClipboard}
    />,
  );
  const clipboard = button(ui.container, "Send clipboard")!;
  expect(clipboard.parentElement?.style.left).toBe("12px");
  expect(clipboard.parentElement?.style.top).toBe("780px");
  clipboard.click();
  expect(onClipboard).toHaveBeenCalledTimes(1);

  const keys = button(ui.container, "Show keyboard")!;
  expect(keys.parentElement?.style.left).toBe("330px");
  expect(keys.parentElement?.style.top).toBe("780px");
  keys.click();
  expect(keyboard.onToggle).toHaveBeenCalledTimes(1);
  ui.unmount();
});

it("marks an open or unavailable Keyboard and refuses its press when disabled", () => {
  const keyboard = keyboardControl({ checked: true, disabled: true });
  const ui = render(
    <MirrorCornerButtons
      keyboardRect={rect(330, 780, 48, 48)}
      clipboardRect={null}
      keyboard={keyboard}
    />,
  );
  const keys = button(ui.container, "Hide keyboard")!;
  expect(keys.disabled).toBe(true);
  expect(keys.getAttribute("aria-selected")).toBe("true");
  keys.click();
  expect(keyboard.onToggle).not.toHaveBeenCalled();
  ui.unmount();
});
