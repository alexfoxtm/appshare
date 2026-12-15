/**
 * The accessory's punctuation keys show only a glyph, so each must carry a
 * spoken name of its own instead of leaning on the screen reader's punctuation
 * preference; a route-supplied name still wins.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  Platform: { OS: "ios", select: (options: Record<string, unknown>) => options.ios },
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll="true">{children}</div>,
  Pressable: ({
    children,
    accessibilityLabel,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button aria-label={accessibilityLabel} disabled={disabled} onClick={onPress}>
      {children}
    </button>
  ),
}));
vi.mock("react-native-keyboard-controller", () => ({
  KeyboardStickyView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("react-native-reanimated", () => ({
  Animated: { View: ({ children }: { children?: ReactNode }) => <div>{children}</div> },
  FadeIn: { duration: () => ({}) },
  useReducedMotion: () => false,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ scale: 1, smallIconSize: 16 }),
}));

import { TerminalAccessory } from "./TerminalAccessory";
import type { TerminalTheme } from "./terminalTheme";

const paletteColor = "#ffffff";
const theme: TerminalTheme = {
  background: "#000000",
  foreground: "#ffffff",
  mutedForeground: "#888888",
  border: "#333333",
  cursorForeground: "#000000",
  cursorBackground: "#ffffff",
  palette: [
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
  ],
};

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(props?: Partial<ComponentProps<typeof TerminalAccessory>>) {
      await act(async () =>
        root.render(
          <TerminalAccessory
            hostPlatform="mac"
            terminalTheme={theme}
            pendingModifier={null}
            onPress={() => {}}
            {...props}
          />,
        ),
      );
    },
    button(label: string) {
      const found = [...container.querySelectorAll("button")].find(
        (entry) => entry.getAttribute("aria-label") === label,
      );
      if (!found) throw new Error(`no button labelled ${label}`);
      return found;
    },
    hasButton(label: string) {
      return [...container.querySelectorAll("button")].some(
        (entry) => entry.getAttribute("aria-label") === label,
      );
    },
    async dispose() {
      await act(async () => root.unmount());
    },
  };
}

it("names the punctuation keys while keeping their compact glyphs", async () => {
  const screen = setup();
  try {
    await screen.mount();
    for (const [label, glyph] of [
      ["Tilde key", "~"],
      ["Pipe key", "|"],
      ["Slash key", "/"],
      ["Dash key", "-"],
    ] as const) {
      expect(screen.button(label).textContent, label).toBe(glyph);
    }
  } finally {
    await screen.dispose();
  }
});

it("keeps a route-supplied key name ahead of the built-in one", async () => {
  const screen = setup();
  try {
    await screen.mount({
      keyLabel: (key) =>
        key === "esc" ? "Escape key" : key === "tilde" ? "Custom tilde" : undefined,
    });
    expect(screen.button("Escape key").textContent).toBe("esc");
    expect(screen.button("Custom tilde").textContent).toBe("~");
    // Unnamed keys still fall back to the accessory's own names.
    expect(screen.hasButton("Pipe key")).toBe(true);
  } finally {
    await screen.dispose();
  }
});
