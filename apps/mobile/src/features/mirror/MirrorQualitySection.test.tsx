/**
 * The Quality section's UI: Auto plus only the advertised presets, frame
 * rates and resolutions, the Mac's own selection, a pending change that locks
 * the rows, and a refusal that keeps the previous value. Fold-width panes are
 * the stage's job; nothing here truncates.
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
  }: {
    children: ReactNode;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion}>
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

it("offers frame rate and resolution as separate rows, each Auto by default", async () => {
  const ui = setup();
  try {
    await ui.render({ fields: true, onChangeField: () => {} });
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Auto. The Mac's quality now: Balanced · 15 Mbps",
      "Low, 4 Mbps",
      "Balanced, 15 Mbps",
      "High, 25 Mbps",
      "Auto. The Mac's now: 60 fps",
      "60 fps",
      "120 fps",
      "Auto. The Mac's now: Retina",
      "Retina",
      "Standard",
    ]);
    expect(ui.button("Auto. The Mac's now: 60 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("false");
    expect(ui.button("Auto. The Mac's now: Retina")!.getAttribute("aria-selected")).toBe("true");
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
    await act(async () => ui.button("Auto. The Mac's now: 60 fps")!.click());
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
    expect(ui.button("Auto. The Mac's now: 120 fps")!.getAttribute("aria-selected")).toBe("false");
    expect(ui.button("Standard")!.getAttribute("aria-selected")).toBe("false");
    expect(ui.button("Auto. The Mac's now: Retina")!.getAttribute("aria-selected")).toBe("true");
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

it("offers only the frame rates and resolutions the Mac advertises", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPSChoices: [60], captureScaleChoices: [1] },
    });
    expect(ui.button("60 fps")).not.toBeNull();
    expect(ui.button("120 fps")).toBeNull();
    expect(ui.button("Standard")).not.toBeNull();
    expect(ui.button("Retina")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("shows the Mac's current frame rate and resolution on Auto and on their rows", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: 120, captureScale: 1 },
    });
    expect(ui.button("Auto. The Mac's now: 120 fps")).not.toBeNull();
    expect(ui.button("120 fps")!.textContent).toContain("The Mac's now");
    expect(ui.button("60 fps")!.textContent).not.toContain("The Mac's now");
    expect(ui.button("Auto. The Mac's now: Standard")).not.toBeNull();
    expect(ui.button("Standard")!.textContent).toContain("The Mac's now");
    expect(ui.button("Retina")!.textContent).not.toContain("The Mac's now");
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

it("keeps a refused frame rate unselected and names the value the Mac kept", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, maxFPS: 60 },
      note: "The Mac kept 60 fps; 120 fps is not supported.",
    });
    expect(ui.button("Auto. The Mac's now: 60 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("false");
    expect(
      [...ui.container.querySelectorAll("[aria-live='polite']")].map((node) => node.textContent),
    ).toEqual(["The Mac kept 60 fps; 120 fps is not supported."]);
  } finally {
    await ui.dispose();
  }
});

it("shows a running resolution the Mac does not offer as a disabled row with the reason", async () => {
  const ui = setup();
  try {
    await ui.render({
      fields: true,
      onChangeField: () => {},
      settings: { ...settings, captureScale: 1.5, captureScaleChoices: [2, 1] },
    });
    const row = ui.button("150%, not offered");
    expect(row).not.toBeNull();
    expect(row!.disabled).toBe(true);
    expect(ui.container.textContent).toContain(
      "The Mac runs 150%, which is not one of its choices.",
    );
    expect(ui.button("150%")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("returns each field row to Auto with null", async () => {
  const ui = setup();
  const picks: Array<[string, number | null]> = [];
  try {
    await ui.render({ fields: true, onChangeField: (field, value) => picks.push([field, value]) });
    await act(async () => ui.button("Auto. The Mac's now: 60 fps")!.click());
    await act(async () => ui.button("Auto. The Mac's now: Retina")!.click());
    expect(picks).toEqual([
      ["maxFPS", null],
      ["captureScale", null],
    ]);
  } finally {
    await ui.dispose();
  }
});

it("keeps the bitrate rows alone until this build can change one field", async () => {
  const ui = setup();
  try {
    await ui.render({ fields: true });
    expect(ui.button("60 fps")).toBeNull();
    await ui.render({ onChangeField: () => {} });
    expect(ui.button("60 fps")).toBeNull();
    expect(ui.button("Balanced, 15 Mbps")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("preselects a remembered resolution until the Mac pins one", async () => {
  const ui = setup();
  try {
    await ui.render({ fields: true, onChangeField: () => {}, remembered: { captureScale: 1 } });
    expect(ui.button("Standard")!.getAttribute("aria-selected")).toBe("true");
    await ui.render({
      fields: true,
      onChangeField: () => {},
      remembered: { captureScale: 1 },
      settings: { ...settings, captureScale: 2, pinnedCaptureScale: 2 },
    });
    expect(ui.button("Retina")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("Standard")!.getAttribute("aria-selected")).toBe("false");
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
    expect(ui.button("Auto. The Mac's now: 90 fps")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("90 fps, not offered")!.getAttribute("aria-selected")).toBe("false");
  } finally {
    await ui.dispose();
  }
});
