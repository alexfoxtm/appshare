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
    disabled,
    onPress,
  }: {
    children: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean; busy?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      aria-busy={accessibilityState?.busy}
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
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  maxFPSChoices: [60, 120],
  captureScaleChoices: [2, 1],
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
    text: (copy: string) =>
      [...container.querySelectorAll("span")].find(
        (span) => span.textContent === copy && span.getAttribute("data-class") !== null,
      ),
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
    // A refusal on the fixed dark menu keeps a readable rose: the light
    // theme's red only reaches 2.65:1 there.
    expect(
      ui.text("The Mac kept Balanced; Extreme is not supported.")?.getAttribute("data-class"),
    ).toContain("text-[#FF8A8D]");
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
    // The bare captions and read-only lines sit on the fixed dark menu, so
    // they use the fixed body pair; the preset cards keep their themed pair.
    for (const line of [
      "Quality",
      "Away from home: this sets the away quality (Low · 4 Mbps).",
      "Running: 1512×982 at 60 fps · 15 Mbps",
      "Sets the quality on the Mac for every device. The stream restarts for a moment.",
    ]) {
      expect(ui.text(line)?.getAttribute("data-class"), line).toContain("text-[#BFC1C7]");
    }
    expect(ui.text("Balanced, 15 Mbps")?.getAttribute("data-class")).toContain(
      "text-secondary-foreground",
    );
  } finally {
    await ui.dispose();
  }
});

it("offers frame rate and resolution as separate rows, each Auto by default", async () => {
  const ui = setup();
  try {
    await ui.render({ fields: true, onChangeField: () => {} });
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Auto. The Mac's quality now: Balanced · 15 Mbps",
      "Low, 4 Mbps",
      "Balanced, 15 Mbps",
      "High, 25 Mbps",
      "Auto. Frame rate on the Mac: 60 fps",
      "60 fps",
      "120 fps",
      "Auto. Resolution on the Mac: Retina",
      "Retina",
      "Standard",
    ]);
    expect(ui.button("Auto. Frame rate on the Mac: 60 fps")!.getAttribute("aria-selected")).toBe(
      "true",
    );
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("false");
    expect(ui.button("Auto. Resolution on the Mac: Retina")!.getAttribute("aria-selected")).toBe(
      "true",
    );
  } finally {
    await ui.dispose();
  }
});

it("keeps the bare Auto when the Mac reports no current value", async () => {
  const ui = setup();
  try {
    // HostSettings always carries a value; this covers the defensive branch.
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: null, captureScale: null } as unknown as HostSettings,
    });
    expect(
      ui.buttons().filter((button) => button.getAttribute("aria-label") === "Auto"),
    ).toHaveLength(2);
  } finally {
    await ui.dispose();
  }
});

it("sends one field per pick and shows the Mac's answer", async () => {
  const ui = setup();
  const picks: Array<[string, number | null]> = [];
  try {
    await ui.render({
      fields: true,
      onChangeField: (field, value) => picks.push([field, value]),
    });
    await act(async () => ui.button("120 fps")!.click());
    await act(async () => ui.button("Standard")!.click());
    await act(async () => ui.button("Auto. Frame rate on the Mac: 60 fps")!.click());
    expect(picks).toEqual([
      ["maxFPS", 120],
      ["captureScale", 1],
      ["maxFPS", null],
    ]);

    // The Mac's answer: 120 fps kept, capture scale refused at Retina.
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: 120, pinnedMaxFPS: 120, captureScale: 2 },
      note: "The Mac kept Retina; Standard is not supported.",
    });
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("Auto. Frame rate on the Mac: 120 fps")!.getAttribute("aria-selected")).toBe(
      "false",
    );
    expect(ui.button("Standard")!.getAttribute("aria-selected")).toBe("false");
    expect(ui.button("Auto. Resolution on the Mac: Retina")!.getAttribute("aria-selected")).toBe(
      "true",
    );
  } finally {
    await ui.dispose();
  }
});

it("shows a running value the Mac does not offer as a disabled row with the reason", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: 90, maxFPSChoices: [60, 120] },
    });
    const row = ui.button("90 fps, not offered");
    expect(row).not.toBeNull();
    expect(row!.disabled).toBe(true);
    expect(ui.container.textContent).toContain(
      "The Mac runs 90 fps, which is not one of its choices.",
    );
    // 30 is not advertised: it has no row at all.
    expect(ui.button("30 fps")).toBeNull();

    // A Mac that advertises it gets the row.
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPSChoices: [30, 60, 120] },
    });
    expect(ui.button("30 fps")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("marks this device's remembered pick until the Mac pins one", async () => {
  const ui = setup();
  try {
    await ui.render({ fields: true, onChangeField: () => {}, remembered: { maxFPS: 120 } });
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("true");
    await ui.render({
      fields: true,
      onChangeField: () => {},
      remembered: { maxFPS: 120 },
      settings: { ...settings, maxFPS: 60, pinnedMaxFPS: 60 },
    });
    expect(ui.button("60 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("false");
  } finally {
    await ui.dispose();
  }
});

it("marks a pending frame rate, disables every row and settles on the answer", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, pendingMaxFPS: 120 },
      busy: true,
    });
    expect(ui.buttons().every((button) => button.disabled)).toBe(true);
    expect(
      [...ui.container.querySelectorAll("[role='progressbar']")].map((node) =>
        node.getAttribute("aria-label"),
      ),
    ).toEqual(["Changing quality", "Waiting for the Mac"]);
    expect(ui.button("120 fps")!.querySelector("[role='progressbar']")).not.toBeNull();
    expect(ui.button("60 fps")!.querySelector("[role='progressbar']")).toBeNull();
    expect(ui.button("120 fps")!.getAttribute("aria-busy")).toBe("true");

    // The Mac's answer pins 120: the wait clears and the row is selected.
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: 120, pinnedMaxFPS: 120 },
    });
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.container.querySelectorAll("[role='progressbar']")).toHaveLength(0);
  } finally {
    await ui.dispose();
  }
});

it("locks the rows on a pending readback even before busy arrives", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, pendingCaptureScale: 1 },
      busy: false,
    });
    expect(ui.buttons().every((button) => button.disabled)).toBe(true);
    expect(
      [...ui.container.querySelectorAll("[role='progressbar']")].map((node) =>
        node.getAttribute("aria-label"),
      ),
    ).toEqual(["Waiting for the Mac"]);
    expect(ui.button("Standard")!.querySelector("[role='progressbar']")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("never marks a row the Mac stopped offering as selected", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: {
        ...settings,
        maxFPS: 90,
        pinnedMaxFPS: 90,
        maxFPSChoices: [60, 120],
      },
    });
    expect(ui.button("Auto. Frame rate on the Mac: 90 fps")!.getAttribute("aria-selected")).toBe(
      "true",
    );
    expect(ui.button("90 fps, not offered")!.getAttribute("aria-selected")).toBe("false");
  } finally {
    await ui.dispose();
  }
});
