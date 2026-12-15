// Baseline (red) regression harness for the Saved Mac quick-actions request:
// "Saved Macs and Favorites row inline Choose a window / Open Terminal next to
// star, no overflow when empty, 48dp Android and 44pt Apple".
//
// Mounts the real SavedMacMirrorSection from appshare-07-push@3f3d7cd6. The
// main test states the requested end state and is expected to fail before the
// production change; the guards below it already hold and must keep holding.
import * as React from "react";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { SavedMacMirrorSection } from "@mobile/features/connection/SavedMacMirrorSection";
import { deviceFavoriteKey } from "@mobile/features/connection/savedMacs";
import { home } from "@mobile/connection/homePairing";
import { confirm } from "@mobile/components/ui/Dialog";

type TestRow = {
  macId: string;
  name: string;
  source: "wifi" | "network" | "legacy";
  state: "saved" | "re-pair-required";
  revision: string;
};

const harness = vi.hoisted(() => ({
  rows: [] as TestRow[],
  snapshot: null as null | { status: "locked" | "unreadable" | "unavailable" },
  platform: "ios" as "ios" | "android",
  dimensions: { width: 375, height: 667, fontScale: 1, scale: 2 },
  navigation: { isFocused: () => true, addListener: () => () => {}, navigate: vi.fn() },
  launchTerminal: vi.fn(),
  savePreferences: vi.fn(),
  toggleFavorite: vi.fn(),
}));

vi.mock("@mobile/state/preferences", () => ({ saveMobilePreferences: {} }));

vi.mock("@mobile/state/use-atom-command", () => ({
  useAtomCommand: () => harness.savePreferences,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeView: () => null,
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => harness.navigation,
}));

vi.mock("react-native", async () => {
  const ReactModule = await import("react");
  class Value {
    setValue() {}
    stopAnimation() {}
  }
  const flatten = (style: unknown): Record<string, unknown> => {
    if (!style) return {};
    if (typeof style === "function") return flatten(style({ pressed: false }));
    if (Array.isArray(style)) {
      return style.reduce<Record<string, unknown>>(
        (merged, entry) => ({ ...merged, ...flatten(entry) }),
        {},
      );
    }
    return typeof style === "object" ? (style as Record<string, unknown>) : {};
  };
  const described = (props: {
    readonly style?: unknown;
    readonly className?: string;
  }): Record<string, string> => ({
    "data-style": JSON.stringify(flatten(props.style)),
    ...(props.className ? { "data-class": props.className } : {}),
  });
  return {
    AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
    AccessibilityInfo: {
      addEventListener: () => ({ remove: () => {} }),
      isReduceMotionEnabled: async () => false,
    },
    Animated: {
      Value,
      View: (props: { readonly children?: React.ReactNode; readonly style?: unknown }) =>
        ReactModule.createElement("div", described(props), props.children),
      spring: () => ({ start: () => {} }),
    },
    Pressable: (props: {
      readonly children?: React.ReactNode;
      readonly accessibilityLabel?: string;
      readonly accessibilityState?: { readonly selected?: boolean };
      readonly className?: string;
      readonly style?: unknown;
      readonly onPress?: () => void;
      readonly accessibilityActions?: ReadonlyArray<{ readonly name: string }>;
      readonly onAccessibilityAction?: (event: {
        readonly nativeEvent: { readonly actionName: string };
      }) => void;
    }) => {
      if (!props.accessibilityLabel) {
        return ReactModule.createElement("div", described(props), props.children);
      }
      const deleteAction = props.accessibilityActions?.some((action) => action.name === "delete")
        ? ReactModule.createElement("button", {
            "aria-label": props.accessibilityLabel + " delete",
            onClick: () => props.onAccessibilityAction?.({ nativeEvent: { actionName: "delete" } }),
          })
        : null;
      return ReactModule.createElement(
        ReactModule.Fragment,
        null,
        ReactModule.createElement(
          "button",
          {
            "aria-label": props.accessibilityLabel,
            "data-selected": String(Boolean(props.accessibilityState?.selected)),
            ...described(props),
            onClick: props.onPress,
          },
          props.children,
        ),
        deleteAction,
      );
    },
    Platform: {
      get OS() {
        return harness.platform;
      },
    },
    useWindowDimensions: () => harness.dimensions,
    View: (props: {
      readonly children?: React.ReactNode;
      readonly style?: unknown;
      readonly className?: string;
    }) => ReactModule.createElement("div", described(props), props.children),
  };
});

vi.mock("react-native-gesture-handler", () => {
  const pan: Record<string, () => unknown> = {};
  for (const method of [
    "enabled",
    "activeOffsetX",
    "failOffsetY",
    "runOnJS",
    "onBegin",
    "onStart",
    "onUpdate",
    "onFinalize",
  ]) {
    pan[method] = () => pan;
  }
  return {
    Gesture: { Pan: () => pan },
    GestureDetector: (props: { readonly children?: React.ReactNode }) => props.children,
  };
});

vi.mock("@mobile/components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("@mobile/components/ui/AppText", async () => {
  const ReactModule = await import("react");
  const flatten = (style: unknown): Record<string, unknown> => {
    if (!style) return {};
    if (typeof style === "function") return flatten(style({ pressed: false }));
    if (Array.isArray(style)) {
      return style.reduce<Record<string, unknown>>(
        (merged, entry) => ({ ...merged, ...flatten(entry) }),
        {},
      );
    }
    return typeof style === "object" ? (style as Record<string, unknown>) : {};
  };
  return {
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly style?: unknown;
      readonly className?: string;
    }) =>
      ReactModule.createElement(
        "span",
        {
          "data-style": JSON.stringify(flatten(props.style)),
          ...(props.className ? { "data-class": props.className } : {}),
        },
        props.children,
      ),
  };
});

vi.mock("@mobile/components/ui/Dialog", () => ({ confirm: vi.fn() }));

const menuHandlers = vi.hoisted(
  () => new Map<string, (event: { nativeEvent: { event: string } }) => void>(),
);
vi.mock("@mobile/components/ui/Menu", async () => {
  const ReactModule = await import("react");
  // The native menu, drawn as its trigger plus one button per item.
  return {
    Menu: (props: {
      readonly accessibilityLabel?: string;
      readonly actions: ReadonlyArray<{ readonly id: string; readonly title: string }>;
      readonly onPressAction: (event: { nativeEvent: { event: string } }) => void;
    }) => {
      menuHandlers.set(props.accessibilityLabel ?? "", props.onPressAction);
      return ReactModule.createElement(
        "div",
        { role: "menu", "aria-label": props.accessibilityLabel },
        props.actions.map((action) =>
          ReactModule.createElement(
            "button",
            {
              key: action.id,
              "aria-label": "menu: " + action.title,
              onClick: () => props.onPressAction({ nativeEvent: { event: action.id } }),
            },
            action.title,
          ),
        ),
      );
    },
  };
});

vi.mock("@mobile/components/ui/Button", async () => {
  const ReactModule = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      ReactModule.createElement("button", { onClick: props.onPress }, props.label),
  };
});

vi.mock("@mobile/connection/homePairing", () => ({
  home: { forgetHomeMac: vi.fn(), isHomePairingAvailable: () => true },
  PairingAnchor: null,
  readLocalNetworkAccess: () => "granted",
}));

vi.mock("@mobile/connection/pairing-command", () => ({
  isAppSharePairingAvailable: () => false,
}));

vi.mock("@mirror", () => ({
  isHomeMirrorAvailable: async () => true,
}));

vi.mock("@mobile/features/connection/savedMacsNative", () => ({
  readSavedMacs: async () => {
    if (harness.snapshot) return harness.snapshot;
    return { status: "ready", rows: harness.rows };
  },
}));

vi.mock("@mobile/features/connection/terminalSelection", () => ({
  launchTerminal: harness.launchTerminal,
}));

vi.mock("@mobile/features/connection/DeviceArtwork", async () => {
  const ReactModule = await import("react");
  return { DeviceArtwork: () => ReactModule.createElement("div", { "data-artwork": "true" }) };
});

vi.mock("@mobile/features/connection/SetupChecklistSection", async () => {
  const ReactModule = await import("react");
  return {
    SetupChecklistSection: () => ReactModule.createElement("div", null, "Setup checklist"),
  };
});

vi.mock("@mobile/features/settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark" }),
}));

const studio: TestRow = {
  macId: "0123456789ABCDEF",
  name: "Mac Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
};
const mini: TestRow = {
  macId: "ABCDEFGHJKMNPQRS",
  name: "Mac mini",
  source: "wifi",
  state: "saved",
  revision: "r2",
};

const mounted: Array<() => Promise<void>> = [];

async function setup(
  props: {
    readonly layout?: "grid" | "list";
    readonly query?: string;
    readonly tab?: "favorites" | "devices" | "windows";
    readonly favorites?: ReadonlySet<string>;
  } = {},
) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  await act(async () => {
    root.render(
      <SavedMacMirrorSection onToggleFavorite={harness.toggleFavorite} {...props} />,
    );
  });
  mounted.push(async () => {
    await act(async () => root.unmount());
    container.remove();
  });
  return {
    container,
    text: () => container.textContent ?? "",
  };
}

afterEach(async () => {
  for (const dispose of mounted.splice(0)) await dispose();
  harness.rows = [];
  harness.snapshot = null;
  harness.platform = "ios";
  harness.dimensions.width = 375;
  harness.dimensions.height = 667;
  harness.dimensions.fontScale = 1;
  harness.navigation.navigate.mockClear();
  harness.launchTerminal.mockClear();
  harness.savePreferences.mockReset();
  harness.toggleFavorite.mockReset();
  menuHandlers.clear();
  vi.mocked(home.forgetHomeMac).mockReset();
  vi.mocked(confirm).mockReset();
});

const QUICK = /^(Choose a window|Open Terminal|Mirror whole screen) · /;
const STAR = /^(Add to Favorites|Remove from Favorites) · /;

function buttons(container: HTMLElement): HTMLButtonElement[] {
  return [...container.querySelectorAll("button")];
}

function quickButtons(container: HTMLElement): HTMLButtonElement[] {
  return buttons(container).filter((button) => QUICK.test(button.getAttribute("aria-label") ?? ""));
}

function starButton(container: HTMLElement): HTMLButtonElement | undefined {
  return buttons(container).find((button) => STAR.test(button.getAttribute("aria-label") ?? ""));
}

function labelled(container: HTMLElement, label: string): HTMLButtonElement | undefined {
  return buttons(container).find((button) => button.getAttribute("aria-label") === label);
}

function menuTriggers(container: HTMLElement): string[] {
  return [...container.querySelectorAll('[role="menu"]')]
    .map((menu) => menu.getAttribute("aria-label"))
    .filter((label): label is string => Boolean(label));
}

function menuItems(container: HTMLElement): string[] {
  return [...container.querySelectorAll('[role="menu"] button')].map(
    (item) => item.textContent ?? "",
  );
}

function dataStyle(element: Element): Record<string, unknown> {
  try {
    return JSON.parse(element.getAttribute("data-style") ?? "{}") as Record<string, unknown>;
  } catch {
    return {};
  }
}

function dataClass(element: Element): string {
  return element.getAttribute("data-class") ?? "";
}

const SPACING = (step: number) => step * 4;

/** Minimum target box from inline style and common Tailwind/uniwind size classes. */
function targetBox(element: Element): { width: number; height: number } {
  const style = dataStyle(element);
  const widths: number[] = [];
  const heights: number[] = [];
  const push = (axis: "width" | "height", value: unknown) => {
    if (typeof value === "number") (axis === "width" ? widths : heights).push(value);
  };
  push("width", style.width);
  push("width", style.minWidth);
  push("height", style.height);
  push("height", style.minHeight);
  for (const token of dataClass(element).split(/\s+/)) {
    const sized = /^(min-)?([wh])-(.+)$/.exec(token);
    const square = /^size-(.+)$/.exec(token);
    const value = (raw: string) => {
      const arbitrary = /^\[(\d+(?:\.\d+)?)(?:px|dp|pt)?\]$/.exec(raw);
      if (arbitrary) return Number(arbitrary[1]);
      return /^\d+$/.test(raw) ? SPACING(Number(raw)) : undefined;
    };
    if (sized) {
      const size = value(sized[3]!);
      if (size !== undefined) (sized[2] === "w" ? widths : heights).push(size);
    }
    if (square) {
      const size = value(square[1]!);
      if (size !== undefined) {
        widths.push(size);
        heights.push(size);
      }
    }
  }
  return {
    width: widths.length > 0 ? Math.max(...widths) : 0,
    height: heights.length > 0 ? Math.max(...heights) : 0,
  };
}

function meetsTarget(element: Element, minimum: number): boolean {
  const box = targetBox(element);
  return box.width >= minimum && box.height >= minimum;
}

type RowFacts = {
  readonly trailing: Array<string | null>;
  readonly menus: number;
  readonly targets: boolean;
  readonly starSelected: boolean | null;
};

function rowFacts(container: HTMLElement, platform = harness.platform): RowFacts {
  const quick = quickButtons(container);
  const star = starButton(container);
  const minimum = platform === "android" ? 48 : 44;
  return {
    trailing: [...quick, ...(star ? [star] : [])].map((button) =>
      button.getAttribute("aria-label"),
    ),
    menus: container.querySelectorAll('[role="menu"]').length,
    targets:
      quick.every((button) => meetsTarget(button, minimum)) &&
      (star === undefined || meetsTarget(star, 48)),
    starSelected: star ? star.getAttribute("data-selected") === "true" : null,
  };
}

it("puts Choose a window and Open Terminal inline next to the star on Saved Macs and Favorites rows", async () => {
  harness.rows = [studio];
  harness.platform = "ios";
  const appleDevicesList = await setup({ layout: "list" });
  const appleDevicesGrid = await setup({ layout: "grid" });
  const appleFavoritesList = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  const appleFavoritesGrid = await setup({
    layout: "grid",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });

  harness.platform = "android";
  const androidDevicesList = await setup({ layout: "list" });
  const androidDevicesGrid = await setup({ layout: "grid" });
  const androidFavoritesList = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });

  // Empty Favorites and a row with no launch: nothing is drawn that could
  // overflow the row or the empty state.
  const emptyFavorites = await setup({ tab: "favorites" });
  harness.rows = [{ ...studio, source: "network", state: "re-pair-required" }];
  const noActions = await setup({ layout: "list" });

  const narrowRow = labelled(appleDevicesList.container, "Start screen mirror · Mac Studio");

  expect({
    apple: {
      devicesList: rowFacts(appleDevicesList.container, "ios"),
      devicesGrid: rowFacts(appleDevicesGrid.container, "ios"),
      favoritesList: rowFacts(appleFavoritesList.container, "ios"),
      favoritesGrid: rowFacts(appleFavoritesGrid.container, "ios"),
    },
    android: {
      devicesList: rowFacts(androidDevicesList.container),
      devicesGrid: rowFacts(androidDevicesGrid.container),
      favoritesList: rowFacts(androidFavoritesList.container),
    },
    empty: {
      favorites: rowFacts(emptyFavorites.container),
      favoritesExplained: emptyFavorites.text().includes("No favorite Macs yet."),
      noActions: rowFacts(noActions.container),
    },
    narrowRowKeepsTextShrinkable:
      narrowRow !== undefined &&
      dataClass(narrowRow).includes("min-w-0") &&
      dataClass(narrowRow).includes("flex-1"),
  }).toEqual({
    apple: {
      devicesList: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Add to Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: false,
      },
      devicesGrid: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Add to Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: false,
      },
      favoritesList: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Remove from Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: true,
      },
      favoritesGrid: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Remove from Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: true,
      },
    },
    android: {
      devicesList: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Add to Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: false,
      },
      devicesGrid: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Add to Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: false,
      },
      favoritesList: {
        trailing: [
          "Choose a window · Mac Studio",
          "Open Terminal · Mac Studio",
          "Remove from Favorites · Mac Studio",
        ],
        menus: 0,
        targets: true,
        starSelected: true,
      },
    },
    empty: {
      favorites: { trailing: [], menus: 0, targets: true, starSelected: null },
      favoritesExplained: true,
      noActions: { trailing: [], menus: 0, targets: true, starSelected: null },
    },
    narrowRowKeepsTextShrinkable: true,
  });
});

const longName = "Studio editing workstation";
const duplicateA: TestRow = {
  macId: "0123456789ABCDEF",
  name: longName,
  source: "wifi",
  state: "saved",
  revision: "r1",
};
const duplicateB: TestRow = {
  macId: "ABCDEFGHJKMNPQRS",
  name: longName,
  source: "wifi",
  state: "saved",
  revision: "r2",
};

it("keeps duplicate names apart and excludes Terminal for legacy rows", async () => {
  harness.rows = [duplicateA, duplicateB];
  const section = await setup({ layout: "list" });

  const ordinals = [...section.container.querySelectorAll("span")].map((span) => span.textContent);
  expect(ordinals).toContain("· 1");
  expect(ordinals).toContain("· 2");

  // Today the menu trigger carries the ordinal; after the change the inline
  // buttons do. Either surface must keep the two rows distinct.
  const inline = quickButtons(section.container).map((button) => button.getAttribute("aria-label")!);
  const triggers = menuTriggers(section.container);
  const labels = inline.length > 0 ? inline : triggers;
  expect(labels.length).toBeGreaterThanOrEqual(2);
  expect(new Set(labels).size).toBe(labels.length);
  expect(labels.every((label) => label.includes("· 1") || label.includes("· 2"))).toBe(true);

  // The second row's window action reaches the second Mac, whichever surface
  // carries it.
  const second = labels.find((label) => label.endsWith("· 2"))!;
  if (inline.length > 0) {
    await act(async () => labelled(section.container, second)?.click());
  } else {
    const deliver = menuHandlers.get(second)!;
    await act(async () => deliver({ nativeEvent: { event: "window" } }));
  }
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: duplicateB.macId, intent: "window" }),
  });

  // A legacy pairing keeps window selection but never Terminal.
  harness.rows = [{ ...mini, source: "legacy" }];
  const legacy = await setup({ layout: "list" });
  const legacyInline = quickButtons(legacy.container).map(
    (button) => button.getAttribute("aria-label")!,
  );
  const legacyMenuItems = menuItems(legacy.container);
  expect(
    [...legacyInline, ...legacyMenuItems].some(
      (label) => label.startsWith("Open Terminal") || label === "Open Terminal",
    ),
  ).toBe(false);
  expect(
    legacyInline.some((label) => label.startsWith("Choose a window")) ||
      legacyMenuItems.includes("Choose a window"),
  ).toBe(true);
});
