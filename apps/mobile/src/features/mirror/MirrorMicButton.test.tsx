// @vitest-environment jsdom

/**
 * The session microphone button: one icon, no text, a label that follows the
 * Mac-confirmed state, and exactly one command per tap. The same button draws
 * at a narrow and a wide phone width.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  OS: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as "ios" | "android",
  isPad: false,
}));

vi.mock("react-native", () => ({
  Platform: native,
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    className,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { disabled?: boolean; selected?: boolean };
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected ?? false}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      data-target={className}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("gt-react-native", () => ({
  useGT: () => (strings: TemplateStringsArray) => strings.join(""),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    size,
    tintColorClassName,
  }: {
    name: string | { ios: string; android: string };
    size?: number;
    tintColorClassName?: string;
  }) => (
    <span
      data-symbol={typeof name === "string" ? name : name.ios}
      data-size={size}
      data-tint={tintColorClassName}
    />
  ),
}));

import { MirrorMicButton } from "./MirrorMicButton";
import {
  MICROPHONE_ARM,
  MICROPHONE_DISARM,
  MICROPHONE_IDLE,
  microphoneAnswered,
  microphoneCommand,
  microphoneOn,
  microphoneSent,
  microphoneSession,
  type MicrophoneState,
} from "./MicrophoneControl";

const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";
const iconSize = isAndroid ? 22 : 18;
const activeFill = isAndroid ? "bg-primary" : "bg-[#0A84FF]";
const restFill = isAndroid ? "bg-card" : "bg-[#222326]";
const restTint = isAndroid ? "accent-foreground" : "accent-[#F5F5F5]";
const disabledTint = isAndroid ? "accent-foreground-muted" : "accent-[#F5F5F5]";
const disabledWash = isAndroid ? "" : "opacity-[0.38]";

function assertDisabled(ui: ReturnType<typeof setup>) {
  const button = ui.button();
  expect(button.disabled).toBe(true);
  expect(button.getAttribute("aria-disabled")).toBe("true");
  // The disabled wash is iOS-only; Android disables by the muted glyph alone.
  if (disabledWash === "")
    expect(ui.button().getAttribute("data-target")).not.toContain("opacity-[0.38]");
  else expect(ui.button().getAttribute("data-target")).toContain(disabledWash);
  expect(ui.button().getAttribute("data-target")).not.toContain("active:");
  expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(disabledTint);
}

function setup(width: number) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  container.style.width = `${width}px`;
  document.body.append(container);
  const root = createRoot(container);
  return {
    container,
    button: () => container.querySelector("button") as HTMLButtonElement,
    async render(state: MicrophoneState, onPress: () => void = () => {}) {
      await act(async () => root.render(<MirrorMicButton state={state} onPress={onPress} />));
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("arms and disarms through the Mac's answer, never from the tap alone", async () => {
  const ui = setup(390);
  try {
    let state = microphoneSession(MICROPHONE_IDLE, true);
    await ui.render(state);

    // Off: the plain label, the tonal rest circle and a live button.
    expect(ui.button().getAttribute("aria-label")).toBe("Microphone");
    expect(ui.button().getAttribute("aria-selected")).toBe("false");
    expect(ui.button().disabled).toBe(false);
    expect(ui.button().getAttribute("data-target")).toContain(restFill);
    expect(ui.button().getAttribute("data-target")).not.toContain(activeFill);
    expect(ui.button().getAttribute("data-target")).toContain("active:opacity-70");
    // One icon and no text label.
    expect(ui.container.querySelectorAll("[data-symbol]").length).toBe(1);
    expect(ui.button().textContent).toBe("");
    expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-symbol")).toBe("mic");
    expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-size")).toBe(
      String(iconSize),
    );
    expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(restTint);

    // The tap sends arm, and the icon stays off (busy) until the Mac answers.
    expect(microphoneCommand(state)).toBe(MICROPHONE_ARM);
    state = microphoneSent(state, MICROPHONE_ARM);
    await ui.render(state);
    expect(ui.button().getAttribute("aria-label")).toBe("Microphone");
    expect(ui.button().getAttribute("data-target")).toContain(restFill);
    assertDisabled(ui);

    // The Mac confirms: the active chrome fill and on glyph tint.
    state = microphoneAnswered(state, "microphone.armed");
    expect(microphoneOn(state)).toBe(true);
    await ui.render(state);
    expect(ui.button().getAttribute("aria-label")).toBe("Microphone on");
    expect(ui.button().getAttribute("aria-selected")).toBe("true");
    expect(ui.button().getAttribute("data-target")).toContain(activeFill);
    expect(ui.button().getAttribute("data-target")).not.toContain(restFill);
    expect(ui.button().getAttribute("data-target")).toContain("active:opacity-70");
    expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
      "accent-primary-foreground",
    );

    // The next tap sends disarm; while in flight it is a disabled rest circle,
    // then a stop answer returns the plain enabled icon.
    expect(microphoneCommand(state)).toBe(MICROPHONE_DISARM);
    state = microphoneSent(state, MICROPHONE_DISARM);
    await ui.render(state);
    expect(ui.button().getAttribute("aria-selected")).toBe("false");
    expect(ui.button().getAttribute("data-target")).toContain(restFill);
    assertDisabled(ui);
    state = microphoneAnswered(state, "microphone.stopped");
    await ui.render(state);
    expect(ui.button().getAttribute("aria-label")).toBe("Microphone");
    expect(ui.button().getAttribute("aria-selected")).toBe("false");
    expect(ui.button().disabled).toBe(false);
    expect(ui.button().getAttribute("data-target")).toContain(restFill);
    expect(ui.button().querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(restTint);

    // A second phone taking the input is a notice, not a silent off.
    state = microphoneSent(state, MICROPHONE_ARM);
    state = microphoneAnswered(state, "microphone.armed");
    state = microphoneAnswered(state, "microphone.replaced");
    expect(state).toMatchObject({ phase: "off", notice: "replaced" });

    // Leaving the session drops the button's state with it.
    state = microphoneSession(state, false);
    expect(state).toEqual(MICROPHONE_IDLE);
  } finally {
    await ui.dispose();
  }
});

it("draws the same one icon at a narrow and a wide phone width", async () => {
  const state = microphoneAnswered(
    microphoneSent(microphoneSession(MICROPHONE_IDLE, true), MICROPHONE_ARM),
    "microphone.armed",
  );
  const narrow = setup(320);
  const wide = setup(1024);
  try {
    await narrow.render(state);
    await wide.render(state);
    expect(narrow.button().outerHTML).toBe(wide.button().outerHTML);
    expect(narrow.button().getAttribute("aria-label")).toBe("Microphone on");
  } finally {
    await narrow.dispose();
    await wide.dispose();
  }
});
