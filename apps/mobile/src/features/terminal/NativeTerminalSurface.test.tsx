import {
  applyTerminalAttachStreamEvent,
  EMPTY_TERMINAL_BUFFER_STATE,
  terminalOutputReplay,
} from "@t3tools/client-runtime/state/terminal";
import { act, useImperativeHandle, useLayoutEffect, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import type { NativeSyntheticEvent } from "react-native";
import { expect, it, vi } from "vite-plus/test";

import type { HomeTerminalViewProps } from "./homeTerminalView";
import type { NativeTerminalSurfaceProps } from "./nativeTerminalModule";

// react-dom is the renderer in these tests; its act() gate must be on.
(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const mocks = vi.hoisted(() => ({
  revision: null as number | null,
  initialBuffers: [] as string[],
  mounts: vi.fn(),
  unmounts: vi.fn(),
  write: vi.fn(async (_data: string, _reset: boolean) => {}),
  paste: (_text: string) => {},
}));

function RawView({
  ref: nativeRef,
  initialBuffer,
  onResize,
  onModes,
  onPaste,
}: NativeTerminalSurfaceProps) {
  useLayoutEffect(() => {
    mocks.paste = (text) =>
      onPaste?.({ nativeEvent: { text } } as NativeSyntheticEvent<{ text: string }>);
    return () => {
      mocks.paste = () => {};
    };
  }, [onPaste]);
  useImperativeHandle(nativeRef, () => ({ writeOutput: mocks.write }));
  useLayoutEffect(() => {
    mocks.mounts();
    return () => {
      mocks.unmounts();
    };
  }, []);
  useLayoutEffect(() => {
    mocks.initialBuffers.push(initialBuffer);
  }, [initialBuffer]);
  useLayoutEffect(() => {
    onResize?.({ nativeEvent: { cols: 80, rows: 24 } } as NativeSyntheticEvent<{
      cols: number;
      rows: number;
    }>);
  }, [onResize]);
  useLayoutEffect(() => {
    onModes?.({ nativeEvent: { cursorKeys: "application" } } as NativeSyntheticEvent<{
      cursorKeys: "normal" | "application";
    }>);
  }, [onModes]);
  return null;
}

vi.mock("expo", () => ({
  requireNativeView: () => RawView,
  requireOptionalNativeModule: () =>
    mocks.revision === null ? {} : { outputRevision: mocks.revision },
}));
// The fallback renders through react-dom, so each React Native primitive produces a DOM node.
// Pressable keeps its accessibility props on the button, the way the native host reads them off
// the view.
vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  TextInput: (props: { accessibilityLabel?: string; placeholder?: string }) => (
    <input aria-label={props.accessibilityLabel} placeholder={props.placeholder} />
  ),
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      type="button"
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-disabled={(accessibilityState?.disabled ?? disabled) ? "true" : "false"}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../lib/typography", () => ({ MOBILE_TYPOGRAPHY: { label: { fontSize: 10 } } }));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark", themeId: "default" }),
}));
vi.mock("./terminalTheme", () => ({
  buildGhosttyThemeConfig: () => "theme",
  getMobileTerminalTheme: () => ({}),
}));

import { TerminalSurface } from "./NativeTerminalSurface";

function setup(revision: number | null, options: { readonly nativeView?: boolean } = {}) {
  mocks.revision = revision;
  mocks.initialBuffers = [];
  mocks.write.mockReset();
  mocks.write.mockResolvedValue(undefined);
  mocks.mounts.mockClear();
  mocks.unmounts.mockClear();
  mocks.paste = () => {};
  const container = document.createElement("div");
  document.body.append(container);
  vi.stubGlobal("expo", {
    getViewConfig: () => (options.nativeView === false ? undefined : {}),
  });
  const root = createRoot(container);
  return {
    container,
    async render(
      state: typeof EMPTY_TERMINAL_BUFFER_STATE,
      terminalKey = "environment:thread:term-1",
      input: {
        isRunning?: boolean;
        readOnly?: boolean;
        onInput?: (data: string) => void;
        onPaste?: (text: string) => void;
        onResize?: (size: { cols: number; rows: number }) => void;
        onModes?: (mode: "normal" | "application") => void;
      } = {},
      surface: typeof TerminalSurface = TerminalSurface,
    ) {
      const Surface = surface;
      await act(async () => {
        root.render(
          <Surface
            terminalKey={terminalKey}
            output={state.version === 0 ? null : state.output}
            buffer={
              state.version === 0
                ? null
                : (revision ?? 0) >= 1
                  ? ""
                  : terminalOutputReplay(state.output)
            }
            isRunning
            onInput={() => {}}
            onResize={() => {}}
            {...input}
          />,
        );
      });
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it.each([1])(
  "preserves the native view across rollover and uses legacy history on older binaries (revision %s)",
  async (revision) => {
    await using harness = setup(revision);
    let state = applyTerminalAttachStreamEvent(
      EMPTY_TERMINAL_BUFFER_STATE,
      {
        type: "output",
        threadId: "thread",
        terminalId: "term-1",
        data: "retained",
      },
      8,
    );
    await harness.render(state);
    state = applyTerminalAttachStreamEvent(
      state,
      {
        type: "output",
        threadId: "thread",
        terminalId: "term-1",
        data: "-new",
      },
      8,
    );
    await harness.render(state);
    await harness.render(EMPTY_TERMINAL_BUFFER_STATE);
    expect(mocks.mounts).toHaveBeenCalledTimes(1);
    expect(mocks.unmounts).not.toHaveBeenCalled();
    if (revision === 1) {
      expect(mocks.initialBuffers).toEqual([""]);
      expect(mocks.write.mock.calls).toEqual([
        ["retained", true],
        ["-new", false],
      ]);
      await harness.render(state, "another-environment:thread:term-1");
      expect(mocks.write).toHaveBeenLastCalledWith("ined-new", true);
    } else {
      expect(mocks.write).not.toHaveBeenCalled();
      expect(mocks.initialBuffers).toEqual(["retained", "ined-new"]);
      // An older binary recreates its emulator unless the next buffer extends the last one.
      // The buffer is full here, so the erase must not push the earlier output out.
      let cleared = applyTerminalAttachStreamEvent(
        state,
        { type: "output", threadId: "thread", terminalId: "term-1", data: "\u001b[?1049h" },
        16,
      );
      await harness.render(cleared);
      cleared = applyTerminalAttachStreamEvent(
        cleared,
        { type: "cleared", threadId: "thread", terminalId: "term-1" },
        16,
      );
      await harness.render(cleared);
      expect(mocks.initialBuffers.slice(2)).toEqual([
        "ined-new\u001b[?1049h",
        "ined-new\u001b[?1049h\u001b[H\u001b[2J\u001b[3J",
      ]);
    }
  },
);

it("forwards the native grid and cursor keys mode to its owner", async () => {
  await using harness = setup(1);
  const resizes: Array<{ cols: number; rows: number }> = [];
  const modes: Array<"normal" | "application"> = [];
  await harness.render(EMPTY_TERMINAL_BUFFER_STATE, "environment:thread:term-1", {
    onResize: (size) => resizes.push(size),
    onModes: (mode) => modes.push(mode),
  });
  // A keyboard open or close is a new grid; the PTY resize rides on this event.
  expect(resizes.at(-1)).toEqual({ cols: 80, rows: 24 });
  expect(modes.at(-1)).toBe("application");
});

it("names the fallback's Ctrl-C control as a button and dims it when it cannot send input", async () => {
  // The native view resolution is cached module-wide; a fresh graph starts without it.
  vi.resetModules();
  const { TerminalSurface: FallbackTerminalSurface } = await import("./NativeTerminalSurface");
  await using harness = setup(null, { nativeView: false });
  const input: string[] = [];
  const renderWith = (
    state: typeof EMPTY_TERMINAL_BUFFER_STATE,
    inputOptions: { readOnly?: boolean; isRunning?: boolean } = {},
  ) =>
    harness.render(
      state,
      "environment:thread:term-1",
      { onInput: (data) => input.push(data), ...inputOptions },
      FallbackTerminalSurface,
    );

  await renderWith(EMPTY_TERMINAL_BUFFER_STATE);
  const interrupt = harness.container.querySelector('[role="button"][aria-label="Interrupt"]');
  expect(interrupt).not.toBeNull();
  expect(interrupt?.tagName).toBe("BUTTON");
  expect(interrupt?.getAttribute("aria-disabled")).toBe("false");
  expect(interrupt?.textContent).toBe("Ctrl-C");
  (interrupt as HTMLButtonElement).click();
  expect(input).toEqual(["\u0003"]);

  await renderWith(EMPTY_TERMINAL_BUFFER_STATE, { readOnly: true });
  const readOnlyInterrupt = harness.container.querySelector(
    '[role="button"][aria-label="Interrupt"]',
  );
  expect(readOnlyInterrupt?.getAttribute("aria-disabled")).toBe("true");

  await renderWith(EMPTY_TERMINAL_BUFFER_STATE, { isRunning: false });
  const stoppedInterrupt = harness.container.querySelector(
    '[role="button"][aria-label="Interrupt"]',
  );
  expect(stoppedInterrupt?.getAttribute("aria-disabled")).toBe("true");
});

it("names the fallback terminal input and keeps its placeholder", async () => {
  vi.resetModules();
  const { TerminalSurface: FallbackTerminalSurface } = await import("./NativeTerminalSurface");
  await using harness = setup(null, { nativeView: false });
  await harness.render(
    EMPTY_TERMINAL_BUFFER_STATE,
    "environment:thread:term-1",
    {},
    FallbackTerminalSurface,
  );
  const field = harness.container.querySelector('input[aria-label="Terminal input"]');
  expect(field?.getAttribute("placeholder")).toBe("type and press return");
});

it("forwards the readable text inset to the paired native Terminal", async () => {
  const captured: HomeTerminalViewProps[] = [];
  function PairedView(props: HomeTerminalViewProps) {
    captured.push(props);
    return null;
  }
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  const palette = [
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
    "#000000",
  ] as const;
  try {
    await act(async () => {
      root.render(
        <TerminalSurface
          pairedView={PairedView}
          selection={{ macId: "mac", revision: "rev", owner: "owner" }}
          viewerActive
          theme={{
            background: "#000000",
            foreground: "#ffffff",
            mutedForeground: "#888888",
            border: "#333333",
            cursorForeground: "#ffffff",
            cursorBackground: "#000000",
            palette,
          }}
          fontSize={10.5}
          contentInsetLeft={10}
          onStatus={() => {}}
        />,
      );
    });
    expect(captured.at(-1)?.contentInsetLeft).toBe(10);
  } finally {
    await act(async () => root.unmount());
    container.remove();
  }
});
