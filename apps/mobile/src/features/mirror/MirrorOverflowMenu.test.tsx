// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * The Mirror menu tree as native menu items: every root row with its current
 * state, nested Quality and Spaces pages, no row leading to an empty page, and
 * the Menu wrapper dispatching a nested press by its key.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { Platform } from "react-native";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";
import type { DuoRailMenuAction } from "../../components/ui/DuoRail";
import { FormattingLocaleContext } from "../../i18n/formattingLocale";

const menuCapture = vi.hoisted(() => ({
  props: null as null | {
    actions: { id?: string; title: string; subactions?: { id?: string; title: string }[] }[];
    onPressAction?: (event: { nativeEvent: { event: string } }) => void;
  },
}));

/** The platform a render reports; the parity case flips it between renders. */
const platform = vi.hoisted(() => ({ os: "ios" as "ios" | "android" }));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
}));

vi.mock("../../components/ui/Menu", () => ({
  Menu: (props: typeof menuCapture.props) => {
    menuCapture.props = props;
    return null;
  },
}));

import { MirrorMenu, useMirrorMenuActions, type MirrorMenuProps } from "./MirrorOverflowMenu";

/** The Mac's kind 16 settings as the Quality rows read them. */
const settings: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingBitrate: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  presets: [4_000_000, 15_000_000, 25_000_000],
  maxFPSChoices: [30, 60],
  captureScaleChoices: [1, 2],
};

const spaces = {
  revision: "a0b1c2d3-e4f5-4a6b-8c7d-9e0f1a2b3c4d",
  current: "2",
  ids: ["1", "2", "3"],
  consentSwitch: 1 as const,
};

/** Every prop the stage can pass, so each test drops or overrides one. */
function fullProps(overrides: Partial<MirrorMenuProps> = {}): MirrorMenuProps {
  return {
    input: { mode: "touchpad", enabled: true, onChange: vi.fn() },
    scaling: {
      mode: "fit",
      scale: 1,
      fitLabel: "Fit screen",
      fillDisabled: false,
      enabled: true,
      onSelect: vi.fn(),
      onReset: vi.fn(),
    },
    quality: { settings, busy: false, disabled: false, note: null, onChange: vi.fn() },
    frameRate: { value: 60, disabled: false, onChange: vi.fn() },
    keys: { open: false, available: true, onToggle: vi.fn() },
    selectText: { enabled: true, onSelect: vi.fn() },
    spaces: {
      spaces,
      canSelect: true,
      ownership: "owner-1",
      onSelect: vi.fn(),
      onStale: vi.fn(),
    },
    split: { value: true, onChange: vi.fn() },
    hideControls: { onPress: vi.fn() },
    help: vi.fn(),
    ...overrides,
  };
}

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const renderNode = async (node: ReactNode) => {
    await act(async () => root.render(node));
  };
  const render = async (props: MirrorMenuProps, locale?: string) => {
    let captured: DuoRailMenuAction[] = [];
    function Probe() {
      captured = useMirrorMenuActions(props);
      return null;
    }
    const probe = <Probe />;
    await renderNode(
      locale === undefined ? (
        probe
      ) : (
        <FormattingLocaleContext value={locale}>{probe}</FormattingLocaleContext>
      ),
    );
    return {
      actions: captured,
      find(key: string): DuoRailMenuAction | undefined {
        const walk = (rows: readonly DuoRailMenuAction[]): DuoRailMenuAction | undefined => {
          for (const row of rows) {
            if (row.key === key) return row;
            const nested = row.actions === undefined ? undefined : walk(row.actions);
            if (nested !== undefined) return nested;
          }
          return undefined;
        };
        return walk(captured);
      },
      keys(): string[] {
        return captured.map((row) => row.key);
      },
    };
  };
  return {
    container,
    render,
    renderNode,
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("lists every root row in one order, with its current state", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        gatherOnMatch: { value: false, onChange: vi.fn() },
        resolution: { value: 1920, onChange: vi.fn() },
        audio: {
          state: { revision: "audio-1", sound: "on", mic: "off" },
          onChange: vi.fn(),
        },
        sendFiles: { onPress: vi.fn() },
      }),
    );
    expect(menu.keys()).toEqual([
      "spaces",
      "keys",
      "select-text",
      "help",
      "input",
      "audio:sound",
      "audio:mic",
      "send-files",
      "gather",
      "scaling",
      "split",
      "quality",
      "hide-controls",
    ]);
    expect(menu.find("keys")?.checked).toBe(false);
    expect(menu.find("split")?.checked).toBe(true);
    expect(menu.find("gather")?.checked).toBe(false);
    expect(menu.find("audio:sound")?.checked).toBe(true);
    expect(menu.find("spaces")?.description).toBe("2 / 3");
    // A direct toggle acts without opening a submenu.
    expect(menu.find("split")?.actions).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

it("offers the automatic keyboard as a native menu switch, on by default", async () => {
  const ui = setup();
  const onKeyboard = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({ keyboardAutomatically: { value: true, onChange: onKeyboard } }),
    );
    const row = menu.find("keyboard-automatically")!;
    expect(row.label).toBe("Show keyboard automatically");
    expect(row.checked).toBe(true);
    act(() => row.onPress!());
    expect(onKeyboard).toHaveBeenCalledWith(false);
    // No row where the stage has no setting to offer.
    const off = await ui.render(fullProps({ keyboardAutomatically: null }));
    expect(off.find("keyboard-automatically")).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

it("draws one exact menu tree, so a platform-only row cannot slip in", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        quality: {
          settings,
          busy: false,
          disabled: false,
          note: null,
          onChange: vi.fn(),
          fields: true,
          changeField: vi.fn(),
          screenShare: true,
        },
        frameRate: { value: 60, disabled: false, onChange: vi.fn() },
        resolution: { value: 1920, onChange: vi.fn() },
        hideControls: { onPress: vi.fn() },
        windowShare: true,
        gatherOnMatch: { value: false, onChange: vi.fn() },
        audio: {
          state: { revision: "audio-1", sound: "on", mic: "off" },
          onChange: vi.fn(),
        },
        sendFiles: { onPress: vi.fn() },
      }),
    );
    const tree = (rows: readonly DuoRailMenuAction[]): [string, string][] =>
      rows.flatMap((row) =>
        row.actions === undefined
          ? [[row.key, row.label]]
          : [[row.key, row.label], ...tree(row.actions)],
      );
    expect(tree(menu.actions)).toEqual([
      ["window-note", "Direct Touch only"],
      ["spaces", "Spaces"],
      ["spaces:1", "Space 1"],
      ["spaces:2", "Space 2, current"],
      ["spaces:3", "Space 3"],
      ["keys", "Keys"],
      ["select-text", "Select text"],
      ["help", "Gestures & help"],
      ["input", "Input"],
      ["input:directTouch", "Direct Touch"],
      ["input:touchpad", "Trackpad"],
      ["audio:sound", "Mac audio"],
      ["audio:mic", "Use this device's mic on the Mac"],
      ["send-files", "Send File to Mac…"],
      ["gather", "Gather windows on Match"],
      ["scaling", "Scaling"],
      ["scaling:fit", "Fit screen"],
      ["scaling:fill", "Fill screen"],
      ["scaling:reset", "Reset zoom"],
      ["split", "Split at fold"],
      ["quality", "Quality"],
      ["quality:auto", "Auto"],
      ["quality:4000000", "Low, 4 Mbps"],
      ["quality:15000000", "Balanced, 15 Mbps"],
      ["quality:25000000", "High, 25 Mbps"],
      ["quality:maxFPS", "Mac frame rate"],
      ["quality:maxFPS:auto", "Auto"],
      ["quality:maxFPS:30", "30 fps"],
      ["quality:maxFPS:60", "60 fps"],
      ["quality:captureScale", "Mac resolution"],
      ["quality:captureScale:auto", "Auto"],
      ["quality:captureScale:1", "Standard"],
      ["quality:captureScale:2", "Retina"],
      ["quality:running", "Running: 1512×982 at 60 fps · 15 Mbps"],
      ["quality:deviceFPS", "Device frame rate"],
      ["quality:deviceFPS:auto", "Auto"],
      ["quality:deviceFPS:30", "30 fps"],
      ["quality:deviceFPS:60", "60 fps"],
      ["quality:deviceFPS:120", "120 fps"],
      ["quality:deviceResolution", "Device resolution"],
      ["quality:deviceResolution:0", "Auto"],
      ["quality:deviceResolution:1280", "720p"],
      ["quality:deviceResolution:1920", "1080p"],
      ["quality:deviceResolution:2560", "1440p"],
      ["quality:deviceResolution:3840", "4K"],
      ["quality:hint", "Mac-wide setting"],
      ["hide-controls", "Hide controls"],
    ]);
  } finally {
    await ui.dispose();
  }
});

it("reads Keys On while the keyboard is up", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({ keys: { open: true, available: true, onToggle: vi.fn() } }),
    );
    // The IME's key strip and the menu row read the same accepted state.
    expect(menu.find("keys")?.checked).toBe(true);
  } finally {
    await ui.dispose();
  }
});

const keysStates: ReadonlyArray<{
  readonly name: string;
  readonly keys: Omit<NonNullable<MirrorMenuProps["keys"]>, "onToggle"> | null;
  readonly shown: boolean;
  readonly description?: "On" | "Off";
  readonly checked?: boolean;
}> = [
  { name: "no key control at all", keys: null, shown: false },
  { name: "an unavailable key control", keys: { open: false, available: false }, shown: false },
  {
    name: "an unavailable key control marked open",
    keys: { open: true, available: false },
    shown: false,
  },
  {
    name: "an available closed key control",
    keys: { open: false, available: true },
    shown: true,
    description: "Off",
    checked: false,
  },
  {
    name: "an available open key control",
    keys: { open: true, available: true },
    shown: true,
    description: "On",
    checked: true,
  },
];

it.each(keysStates)(
  "$name: the Keys row follows availability and toggles",
  async ({ keys, shown, description, checked }) => {
    const ui = setup();
    const onToggle = vi.fn();
    try {
      const menu = await ui.render(
        fullProps({ keys: keys === null ? null : { ...keys, onToggle } }),
      );
      const row = menu.find("keys");
      if (!shown) {
        // No key control: no row at all, never a disabled "Unavailable" row.
        expect(row).toBeUndefined();
        expect(menu.keys()).not.toContain("keys");
        return;
      }
      expect(row).toBeDefined();
      expect(row!.label).toBe("Keys");
      expect(row!.description).toBe(description);
      expect(row!.checked).toBe(checked);
      expect(row!.disabled).not.toBe(true);
      act(() => row!.onPress!());
      expect(onToggle).toHaveBeenCalledOnce();
    } finally {
      await ui.dispose();
    }
  },
);

it("keeps every stream setting on one Quality page, with no duplicate root rows", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        quality: {
          settings,
          busy: false,
          disabled: false,
          note: null,
          onChange: vi.fn(),
          fields: true,
          changeField: vi.fn(),
        },
        frameRate: { value: 30, disabled: false, onChange: vi.fn() },
        resolution: { value: 1920, onChange: vi.fn() },
      }),
    );
    expect(menu.keys()).not.toContain("frame-rate");
    expect(menu.keys()).not.toContain("resolution");
    const qualityKeys = menu.find("quality")!.actions!.map((row) => row.key);
    expect(qualityKeys).toEqual(
      expect.arrayContaining([
        "quality:auto",
        "quality:maxFPS",
        "quality:captureScale",
        "quality:deviceFPS",
        "quality:deviceResolution",
      ]),
    );
    expect(menu.find("quality:deviceFPS")?.description).toBe("30 fps");
    expect(menu.find("quality:deviceResolution")?.description).toBe("1080p");
  } finally {
    await ui.dispose();
  }
});

it("offers the device caps on Quality even when the Mac cannot set quality", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        quality: {
          settings: { supported: false },
          busy: false,
          disabled: false,
          note: null,
          onChange: vi.fn(),
        },
        resolution: { value: 0, onChange: vi.fn() },
      }),
    );
    expect(menu.find("quality")).toBeDefined();
    expect(menu.find("quality")!.actions!.map((row) => row.key)).toEqual([
      "quality:deviceFPS",
      "quality:deviceResolution",
      "quality:hint",
    ]);
  } finally {
    await ui.dispose();
  }
});

it("never repeats Match inside Scaling: Share Source owns it", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(fullProps());
    expect(menu.find("scaling:match")).toBeUndefined();
    expect(menu.find("scaling")!.actions!.map((row) => row.key)).not.toContain("scaling:match");
  } finally {
    await ui.dispose();
  }
});

it("keeps optional entry points away when their page would be empty", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        input: undefined,
        quality: null,
        frameRate: null,
        keys: null,
        selectText: null,
        spaces: null,
        split: null,
        hideControls: null,
        help: null,
        scaling: { ...fullProps().scaling, onReset: undefined },
      }),
    );
    expect(menu.keys()).toEqual(["scaling"]);
    // Scaling is always there, even with nothing but Fit and Fill.
    expect(menu.find("scaling")?.actions?.map((row) => row.key)).toEqual([
      "scaling:fit",
      "scaling:fill",
    ]);
  } finally {
    await ui.dispose();
  }
});

it("nests Quality: Auto, presets, Mac fields and their notes", async () => {
  const ui = setup();
  const onChange = vi.fn();
  const changeField = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({
        quality: {
          settings,
          busy: false,
          disabled: false,
          note: null,
          onChange,
          fields: true,
          changeField,
          remembered: { maxFPS: 30 },
          screenShare: true,
        },
      }),
    );
    const quality = menu.find("quality")!;
    const keys = quality.actions!.map((row) => row.key);
    expect(keys).toContain("quality:auto");
    expect(keys).toContain("quality:4000000");
    expect(keys).toContain("quality:maxFPS");
    expect(keys).toContain("quality:captureScale");
    // Nothing is pinned: Auto owns the check until the Mac reports a pin.
    expect(quality.actions!.find((row) => row.key === "quality:15000000")?.checked).toBe(false);
    expect(quality.actions!.find((row) => row.key === "quality:auto")?.checked).toBe(true);
    // The Mac's frame-rate page names its scope on a screen share in two words.
    expect(menu.find("quality:maxFPS")?.label).toBe("Mac frame rate");
    expect(menu.find("quality:maxFPS:30")?.checked).toBe(true);
    act(() => menu.find("quality:4000000")!.onPress!());
    act(() => menu.find("quality:maxFPS:60")!.onPress!());
    expect(onChange).toHaveBeenCalledExactlyOnceWith(4_000_000);
    expect(changeField).toHaveBeenCalledExactlyOnceWith("maxFPS", 60);
    // A pending readback locks the whole section.
    const locked = await ui.render(
      fullProps({
        quality: {
          settings: { ...settings, pendingBitrate: 15_000_000 },
          busy: false,
          disabled: false,
          note: null,
          onChange,
          fields: true,
          changeField,
        },
      }),
    );
    expect(locked.find("quality:4000000")?.disabled).toBe(true);
    expect(locked.find("quality:maxFPS:auto")?.disabled).toBe(true);
  } finally {
    await ui.dispose();
  }
});

it("names each field's setting in its Auto row and leaves the quality Auto alone", async () => {
  const ui = setup();
  const quality = {
    settings,
    busy: false,
    disabled: false,
    note: null,
    onChange: vi.fn(),
    fields: true,
    changeField: vi.fn(),
  };
  try {
    const menu = await ui.render(fullProps({ quality }));
    expect(menu.find("quality:auto")?.label).toBe("Auto");
    expect(menu.find("quality:auto")?.description).toBe("Balanced · 15 Mbps");
    expect(menu.find("quality:maxFPS:auto")?.label).toBe("Auto");
    expect(menu.find("quality:maxFPS:auto")?.description).toBe("60 fps");
    expect(menu.find("quality:captureScale:auto")?.label).toBe("Auto");
    expect(menu.find("quality:captureScale:auto")?.description).toBe("Retina");

    // HostSettings always carries a value; this covers the defensive branch.
    const noValue = { ...settings, maxFPS: null, captureScale: null } as unknown as HostSettings;
    const bare = await ui.render(fullProps({ quality: { ...quality, settings: noValue } }));
    expect(bare.find("quality:maxFPS:auto")?.label).toBe("Auto");
    expect(bare.find("quality:maxFPS:auto")?.description).toBeUndefined();
    expect(bare.find("quality:captureScale:auto")?.label).toBe("Auto");
    expect(bare.find("quality:captureScale:auto")?.description).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

it("drops the Quality entry point when the Mac cannot set it", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        quality: {
          settings: { supported: false },
          busy: false,
          disabled: false,
          note: null,
          onChange: vi.fn(),
        },
        frameRate: null,
        resolution: undefined,
      }),
    );
    expect(menu.find("quality")).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

it("nests Spaces, marks the current desktop and reports a stale answer", async () => {
  const ui = setup();
  const onSelect = vi.fn((_request: { kind: string; space: string }) => ({
    outcome: "stale" as const,
  }));
  const onStale = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({ spaces: { spaces, canSelect: true, ownership: "owner-1", onSelect, onStale } }),
    );
    const row = menu.find("spaces")!;
    expect(row.actions!.map((space) => space.checked)).toEqual([false, true, false]);
    expect(row.actions![1]!.disabled).toBe(true);
    act(() => row.actions![0]!.onPress!());
    await act(async () => {});
    expect(onSelect).toHaveBeenCalledOnce();
    expect(onSelect.mock.calls[0]![0]).toMatchObject({ kind: "selectSpace", space: "1" });
    expect(onStale).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});

it("disables every desktop while a switch is running", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({
        spaces: {
          spaces,
          canSelect: false,
          ownership: "owner-1",
          onSelect: vi.fn(),
          switching: "3",
          onStale: vi.fn(),
        },
      }),
    );
    expect(menu.find("spaces")?.actions?.every((space) => space.disabled === true)).toBe(true);
  } finally {
    await ui.dispose();
  }
});

it("keeps Fit, Fill and Reset in Scaling, with the crop sentence", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  const onReset = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({
        scaling: {
          mode: "fill",
          scale: 1.25,
          fitLabel: "Fit screen",
          fillDisabled: false,
          enabled: true,
          onSelect,
          onReset,
          crop: { scale: 1.25, edges: ["left", "right"], dragPans: true },
        },
      }),
    );
    const scaling = menu.find("scaling")!;
    expect(scaling.actions!.find((row) => row.key === "scaling:fill")?.checked).toBe(true);
    expect(scaling.actions!.find((row) => row.key === "scaling:note")?.label).toContain(
      "Cropped 1.25× · left and right edges hidden. Drag to pan.",
    );
    act(() => scaling.actions!.find((row) => row.key === "scaling:fit")!.onPress!());
    act(() => scaling.actions!.find((row) => row.key === "scaling:reset")!.onPress!());
    expect(onSelect).toHaveBeenCalledExactlyOnceWith("fit");
    expect(onReset).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});

const zoomNotes: ReadonlyArray<{
  readonly name: string;
  readonly scaling: Partial<MirrorMenuProps["scaling"]>;
  readonly description: string | undefined;
  readonly note?: string;
}> = [
  {
    name: "a settled zoom above fit",
    scaling: { mode: "fit", scale: 1.5, enabled: true },
    description: "1.5×",
    note: "1.5×",
  },
  {
    name: "the 1.05 threshold is included",
    scaling: { mode: "fit", scale: 1.05, enabled: true },
    description: "1.05×",
    note: "1.05×",
  },
  {
    name: "a zoom below 1.05 reads as fit",
    scaling: { mode: "fit", scale: 1.04, enabled: true },
    description: undefined,
  },
  {
    name: "fit at 1 reads no level",
    scaling: { mode: "fit", scale: 1, enabled: true },
    description: undefined,
  },
  {
    name: "fill without a crop shows the level",
    scaling: { mode: "fill", scale: 1.25, enabled: true },
    description: "1.25×",
    note: "1.25×",
  },
  {
    name: "a disabled zoom reads unavailable, even over a crop sentence",
    scaling: {
      mode: "fill",
      scale: 1.5,
      enabled: false,
      crop: { scale: 1.5, edges: ["left"], dragPans: false },
    },
    description: "Unavailable",
    note: "Unavailable",
  },
];

it.each(zoomNotes)(
  "$name: the Scaling row and its note read the zoom level",
  async ({ scaling, description, note }) => {
    const ui = setup();
    try {
      const menu = await ui.render(fullProps({ scaling: { ...fullProps().scaling, ...scaling } }));
      const row = menu.find("scaling")!;
      expect(row.description).toBe(description);
      const noteRow = row.actions!.find((item) => item.key === "scaling:note");
      if (note === undefined) {
        expect(noteRow).toBeUndefined();
      } else {
        expect(noteRow?.label).toBe(note);
        expect(noteRow?.disabled).toBe(true);
      }
    } finally {
      await ui.dispose();
    }
  },
);

it("formats the zoom note in the formatting locale", async () => {
  const ui = setup();
  try {
    const menu = await ui.render(
      fullProps({ scaling: { ...fullProps().scaling, scale: 1.5 } }),
      "de-DE",
    );
    expect(menu.find("scaling")?.description).toBe("1,5×");
    expect(menu.find("scaling:note")?.label).toBe("1,5×");
  } finally {
    await ui.dispose();
  }
});

it("marks one choice in each inline choice submenu", async () => {
  const ui = setup();
  const onInput = vi.fn();
  const onRate = vi.fn();
  const onResolution = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({
        input: { mode: "touchpad", enabled: true, onChange: onInput },
        frameRate: { value: 60, disabled: false, onChange: onRate },
        resolution: { value: 0, onChange: onResolution },
      }),
    );
    const checked = (key: string) =>
      menu
        .find(key)!
        .actions!.filter((row) => row.checked)
        .map((row) => row.key);
    expect(checked("input")).toEqual(["input:touchpad"]);
    expect(checked("quality:deviceFPS")).toEqual(["quality:deviceFPS:60"]);
    expect(checked("quality:deviceResolution")).toEqual(["quality:deviceResolution:0"]);
    expect(menu.find("quality:deviceResolution")!.actions!.map((row) => row.label)).toEqual([
      "Auto",
      "720p",
      "1080p",
      "1440p",
      "4K",
    ]);
    act(() => menu.find("input:directTouch")!.onPress!());
    act(() => menu.find("quality:deviceFPS:120")!.onPress!());
    act(() => menu.find("quality:deviceResolution:1280")!.onPress!());
    expect(onInput).toHaveBeenCalledExactlyOnceWith("directTouch");
    expect(onRate).toHaveBeenCalledExactlyOnceWith(120);
    expect(onResolution).toHaveBeenCalledExactlyOnceWith(1280);
  } finally {
    await ui.dispose();
  }
});

it("hides a dead audio row, notes a window share, and toggles keys and gather", async () => {
  const ui = setup();
  const onAudio = vi.fn();
  const onKeys = vi.fn();
  const onGather = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({
        audio: {
          state: { revision: "audio-1", sound: "on", mic: "unavailable" },
          onChange: onAudio,
        },
        windowShare: true,
        keys: { open: false, available: true, onToggle: onKeys },
        gatherOnMatch: { value: false, onChange: onGather },
      }),
    );
    expect(menu.find("audio:mic")).toBeUndefined();
    expect(menu.find("window-note")?.disabled).toBe(true);
    act(() => menu.find("audio:sound")!.onPress!());
    act(() => menu.find("keys")!.onPress!());
    act(() => menu.find("gather")!.onPress!());
    expect(onAudio).toHaveBeenCalledExactlyOnceWith("sound", false);
    expect(onKeys).toHaveBeenCalledOnce();
    expect(onGather).toHaveBeenCalledExactlyOnceWith(true);
  } finally {
    await ui.dispose();
  }
});

it("keeps a disabled Select text row and drops the Frame rate a window share cannot use", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  try {
    const menu = await ui.render(
      fullProps({
        selectText: { enabled: false, onSelect: onSelect },
        frameRate: { value: 30, disabled: true, onChange: vi.fn() },
      }),
    );
    expect(menu.find("select-text")?.disabled).toBe(true);
    expect(menu.find("frame-rate")).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

it("offers Hide controls last and runs its own action", async () => {
  const ui = setup();
  const onHide = vi.fn();
  try {
    const menu = await ui.render(fullProps({ hideControls: { onPress: onHide } }));
    expect(menu.keys().at(-1)).toBe("hide-controls");
    expect(menu.find("hide-controls")?.label).toBe("Hide controls");
    act(() => menu.find("hide-controls")!.onPress!());
    expect(onHide).toHaveBeenCalledOnce();
    // No row where there is no mounted picture to reveal again.
    const off = await ui.render(fullProps({ hideControls: null }));
    expect(off.find("hide-controls")).toBeUndefined();
  } finally {
    await ui.dispose();
  }
});

/** One line per row, nested, with everything a native menu draws. */
function rowLines(rows: readonly DuoRailMenuAction[], depth = 0): string[] {
  return rows.flatMap((row) => [
    `${"  ".repeat(depth)}${row.key} | ${row.label} | ${row.description ?? ""} | ${String(row.checked ?? "")} | ${String(row.disabled ?? "")}`,
    ...(row.actions === undefined ? [] : rowLines(row.actions, depth + 1)),
  ]);
}

it("gives iOS and Android the same rows, labels and order", async () => {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  let captured: DuoRailMenuAction[] = [];
  const props = fullProps({
    gatherOnMatch: { value: false, onChange: vi.fn() },
    resolution: { value: 1920, onChange: vi.fn() },
    audio: {
      state: { revision: "audio-1", sound: "on", mic: "off" },
      onChange: vi.fn(),
    },
    sendFiles: { onPress: vi.fn() },
  });
  function Probe() {
    captured = useMirrorMenuActions(props);
    return <span>{Platform.OS}</span>;
  }
  const renderFor = async (os: "ios" | "android") => {
    platform.os = os;
    await act(async () => root.render(<Probe />));
    // The render really reports the platform it was asked for.
    expect(container.textContent).toBe(os);
    return rowLines(captured);
  };
  try {
    const ios = await renderFor("ios");
    const android = await renderFor("android");
    expect(android).toEqual(ios);
  } finally {
    await act(async () => root.unmount());
    platform.os = "ios";
    vi.unstubAllGlobals();
  }
});

it("wraps the trigger in T3's Menu and dispatches a nested press by its key", async () => {
  const ui = setup();
  const onPress = vi.fn();
  try {
    await ui.renderNode(
      <MirrorMenu
        actions={[
          { key: "root", label: "Root", onPress: vi.fn() },
          {
            key: "nested",
            label: "Nested",
            actions: [{ key: "nested:row", label: "Row", onPress }],
          },
        ]}
      >
        <span>trigger</span>
      </MirrorMenu>,
    );
    const captured = menuCapture.props!;
    expect(captured.actions[0]!.title).toBe("Root");
    expect(captured.actions[1]!.subactions![0]!.title).toBe("Row");
    act(() => captured.onPressAction!({ nativeEvent: { event: "nested:row" } }));
    expect(onPress).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});
