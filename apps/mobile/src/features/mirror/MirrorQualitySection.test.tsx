/**
 * The Quality section's UI: Auto plus only the supported presets, the Mac's
 * own selection, a pending change, and a refusal that keeps the previous
 * preset. Fold-width panes are the stage's job; nothing here truncates.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ActivityIndicator: ({ accessibilityLabel }: { accessibilityLabel?: string }) => (
    <div role="progressbar" aria-label={accessibilityLabel} />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    accessibilityLiveRegion,
    className,
  }: {
    children: ReactNode;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
    className?: string;
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion} data-class={className}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => <span data-check="" /> }));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    children,
    accessibilityLabel,
    accessibilityState,
    className,
    disabled,
    onPress,
  }: {
    children: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean };
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      data-class={className}
      disabled={disabled}
      onClick={onPress}
    >
      {children}
    </button>
  ),
}));

import { MirrorQualitySection } from "./MirrorQualitySection";

const settings: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [4_000_000, 15_000_000, 25_000_000],
};

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  return {
    container,
    async render(props: Partial<ComponentProps<typeof MirrorQualitySection>> = {}) {
      await act(async () =>
        root.render(
          <MirrorQualitySection
            settings={settings}
            busy={false}
            disabled={false}
            note={null}
            onChange={() => {}}
            {...props}
          />,
        ),
      );
    },
    buttons: () => [...container.querySelectorAll("button")],
    button: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("shows nothing until the Mac sends settings", async () => {
  const ui = setup();
  try {
    await ui.render({ settings: null });
    expect(ui.buttons()).toHaveLength(0);
    await ui.render({ settings: { supported: false } });
    expect(ui.buttons()).toHaveLength(0);
  } finally {
    await ui.dispose();
  }
});

it("offers Auto and the supported presets, never an unknown bitrate as a preset", async () => {
  const ui = setup();
  try {
    await ui.render({ settings: { ...settings, bitrate: 12_000_000 } });
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Auto. The Mac's quality now: 12 Mbps",
      "Low, 4 Mbps",
      "Balanced, 15 Mbps",
      "High, 25 Mbps",
    ]);
    expect(ui.button("Auto. The Mac's quality now: 12 Mbps")!.getAttribute("aria-selected")).toBe(
      "true",
    );
    expect(ui.button("Balanced, 15 Mbps")!.getAttribute("aria-selected")).toBe("false");
  } finally {
    await ui.dispose();
  }
});

it("sends one preset on a pick and keeps the previous one after a refusal", async () => {
  const ui = setup();
  const picks: Array<number | null> = [];
  try {
    await ui.render({ onChange: (bitrate) => picks.push(bitrate) });
    await act(async () => ui.button("High, 25 Mbps")!.click());
    expect(picks).toEqual([25_000_000]);

    // The Mac declined: its answer still runs Balanced and names it.
    await ui.render({
      settings: { ...settings, bitrate: 15_000_000 },
      note: "The Mac kept Balanced; Extreme is not supported.",
    });
    expect(ui.button("Balanced, 15 Mbps")!.getAttribute("aria-selected")).toBe("false");
    expect(
      ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps")!.getAttribute("aria-selected"),
    ).toBe("true");
    const note = [...ui.container.querySelectorAll("[aria-live='polite']")].map(
      (node) => node.textContent,
    );
    expect(note).toEqual(["The Mac kept Balanced; Extreme is not supported."]);
  } finally {
    await ui.dispose();
  }
});

it("disables every row while a change waits and marks the pending preset", async () => {
  const ui = setup();
  try {
    await ui.render({
      settings: { ...settings, pendingBitrate: 25_000_000 },
      busy: true,
    });
    expect(ui.buttons().every((button) => button.disabled)).toBe(true);
    expect(
      [...ui.container.querySelectorAll("[role='progressbar']")].map((node) =>
        node.getAttribute("aria-label"),
      ),
    ).toEqual(["Changing quality", "Waiting for the Mac"]);
  } finally {
    await ui.dispose();
  }
});

it("keeps the running stream and the away note as read-only lines", async () => {
  const ui = setup();
  try {
    await ui.render({
      settings: {
        ...settings,
        away: {
          homeBitrate: 15_000_000,
          awayBitrate: 4_000_000,
          thisConnectionAway: true,
          awayRunning: true,
        },
      },
    });
    const text = ui.container.textContent ?? "";
    expect(text).toContain("Away from home: this sets the away quality (Low · 4 Mbps).");
    expect(text).toContain("Running: 1512×982 at 60 fps · 15 Mbps");
    expect(text).toContain("Sets the quality on the Mac for every device.");
  } finally {
    await ui.dispose();
  }
});

it("pins the dark menu ink when the overflow menu hosts the section", async () => {
  const ui = setup();
  const cls = (element: Element | null) => element?.getAttribute("data-class") ?? "";
  try {
    await ui.render({ tone: "dark", note: "The Mac kept Balanced." });
    // Cards, title, muted lines and refusal all stay legible on the dark panel.
    for (const button of ui.buttons()) {
      expect(cls(button)).toContain("bg-[#26272B]");
      expect(cls(button)).not.toContain("bg-secondary");
    }
    expect(cls(ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps"))).toContain(
      "border-[#4B7CF3]",
    );
    expect(ui.container.textContent).toContain("The Mac kept Balanced.");
    const tints = [...ui.container.querySelectorAll("[data-class]")]
      .map((node) => node.getAttribute("data-class") ?? "")
      .join(" ");
    expect(tints).toContain("text-[#F5F5F5]");
    expect(tints).toContain("text-[#838383]");
    expect(tints).toContain("text-[#FF6467]");
    expect(tints).not.toContain("text-secondary-foreground");
    expect(tints).not.toContain("text-foreground-muted");
  } finally {
    await ui.dispose();
  }
});
