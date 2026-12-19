/**
 * Pins the runtime theme variable ladder: the default palette's iOS frame, Android's
 * screen drawer and card text contrast, a named theme's drawer frame, the web platform's
 * untouched palette, true-black dark surfaces after the platform step, and the selected
 * row's contrast over the drawer in every case.
 */

import { describe, expect, it } from "vite-plus/test";

import defaultThemeVariables from "../../generated-uniwind-default-theme-variables.json";
import {
  DEFAULT_MOBILE_THEME_ID,
  flattenThemeColor,
  getMobileThemeVariables,
  themeColorContrastRatio,
  themeColorWithAlpha,
  themeColorWithContrast,
  type MobileThemeAppearance,
  type MobileThemeId,
  type MobileThemeVariable,
  type MobileThemeVariables,
} from "./mobileTheme";
import { getMobileThemeRuntimeVariables } from "./mobileThemeVariables";

const defaults = defaultThemeVariables as Readonly<
  Record<MobileThemeAppearance, MobileThemeVariables>
>;

const CARD_TEXT_ROLES = [
  "--color-foreground-secondary",
  "--color-foreground-muted",
  "--color-placeholder",
  "--color-primary-text",
] as const;

const SELECTED_ROLES: ReadonlyArray<MobileThemeVariable> = [
  "--color-thread-selected",
  "--color-thread-selected-foreground",
  "--color-thread-selected-foreground-muted",
];

const TRUE_BLACK_ROLES = [
  "--color-screen",
  "--color-thread-canvas",
  "--color-status-bar",
  "--color-sheet",
  "--color-sheet-solid",
  "--color-header",
] as const;

/**
 * A selected row in a sidebar sits on the drawer, so its color is contrast-raised there
 * and its two labels are derived from that adjusted color. The drawer is opaque, so the
 * screen under it only matters for the flattening's own contract.
 */
function expectVisibleSelection(variables: MobileThemeVariables, base: MobileThemeVariables): void {
  const drawer = variables["--color-drawer"];
  const selected = themeColorWithContrast(
    flattenThemeColor(base["--color-thread-selected"], drawer),
    flattenThemeColor(drawer, variables["--color-screen"]),
    1.2,
  );
  expect(variables["--color-thread-selected"]).toBe(selected);
  expect(
    themeColorContrastRatio(selected, flattenThemeColor(drawer, variables["--color-screen"])),
    "the selected row keeps contrast over the drawer",
  ).toBeGreaterThanOrEqual(1.2);
  expect(variables["--color-thread-selected-foreground"]).toBe(
    themeColorWithContrast(base["--color-thread-selected-foreground"], selected),
  );
  expect(variables["--color-thread-selected-foreground-muted"]).toBe(
    themeColorWithContrast(base["--color-thread-selected-foreground-muted"], selected),
  );
}

type RuntimeCase = {
  readonly name: string;
  readonly themeId: MobileThemeId;
  readonly appearance: MobileThemeAppearance;
  readonly platform: string;
  /** The palette the ladder starts from, before the platform step. */
  readonly base: MobileThemeVariables;
  readonly check: (variables: MobileThemeVariables, base: MobileThemeVariables) => void;
};

const cases: ReadonlyArray<RuntimeCase> = [
  {
    name: "default theme, light, iOS: header and drawer are the row-hover frame with drawer labels",
    themeId: DEFAULT_MOBILE_THEME_ID,
    appearance: "light",
    platform: "ios",
    base: defaults.light,
    check: (variables, base) => {
      const frame = themeColorWithAlpha(base["--color-row-hover"], 1);
      expect(variables["--color-header"]).toBe(frame);
      expect(variables["--color-drawer"]).toBe(frame);
      expect(variables["--color-header-foreground"]).toBe(base["--color-drawer-foreground"]);
      expect(variables["--color-drawer-foreground-muted"]).toBe(base["--color-foreground-muted"]);
    },
  },
  {
    name: "default theme, light, Android: drawer is the screen, header the frame, card text adjusted",
    themeId: DEFAULT_MOBILE_THEME_ID,
    appearance: "light",
    platform: "android",
    base: defaults.light,
    check: (variables, base) => {
      expect(variables["--color-drawer"]).toBe(base["--color-screen"]);
      expect(variables["--color-header"]).toBe(themeColorWithAlpha(base["--color-row-hover"], 1));
      for (const role of CARD_TEXT_ROLES) {
        expect(variables[role], role).toBe(
          themeColorWithContrast(base[role], variables["--color-grouped-card"]),
        );
      }
    },
  },
  {
    name: "named theme, light, Android: the frame is the drawer, never the row hover",
    themeId: "t3-chat",
    appearance: "light",
    platform: "android",
    base: getMobileThemeVariables("t3-chat", "light"),
    check: (variables, base) => {
      expect(base["--color-drawer"]).not.toBe(base["--color-row-hover"]);
      expect(variables["--color-header"]).toBe(themeColorWithAlpha(base["--color-drawer"], 1));
      expect(variables["--color-header"]).not.toBe(
        themeColorWithAlpha(base["--color-row-hover"], 1),
      );
      expect(variables["--color-drawer"]).toBe(base["--color-screen"]);
    },
  },
  {
    name: '"material-you" uses the default palette',
    themeId: "material-you",
    appearance: "light",
    platform: "ios",
    base: defaults.light,
    check: (variables) => {
      expect(variables).toEqual(
        getMobileThemeRuntimeVariables(DEFAULT_MOBILE_THEME_ID, "light", "ios"),
      );
    },
  },
  {
    name: 'platform "web" gets neither the iOS nor the Android overrides',
    themeId: DEFAULT_MOBILE_THEME_ID,
    appearance: "light",
    platform: "web",
    base: defaults.light,
    check: (variables, base) => {
      for (const role of Object.keys(base) as MobileThemeVariable[]) {
        if (SELECTED_ROLES.includes(role)) continue;
        expect(variables[role], role).toBe(base[role]);
      }
    },
  },
  {
    name: "dark, iOS: true-black surfaces after the platform step",
    themeId: DEFAULT_MOBILE_THEME_ID,
    appearance: "dark",
    platform: "ios",
    base: defaults.dark,
    check: (variables) => {
      for (const role of TRUE_BLACK_ROLES) expect(variables[role], role).toBe("#000000");
    },
  },
  {
    name: "dark, Android: true-black surfaces replace the frame after the platform step",
    themeId: DEFAULT_MOBILE_THEME_ID,
    appearance: "dark",
    platform: "android",
    base: defaults.dark,
    check: (variables, base) => {
      for (const role of TRUE_BLACK_ROLES) expect(variables[role], role).toBe("#000000");
      expect(themeColorWithAlpha(base["--color-row-hover"], 1)).not.toBe("#000000");
    },
  },
];

describe("getMobileThemeRuntimeVariables", () => {
  it.each<RuntimeCase>(cases)("$name", ({ themeId, appearance, platform, base, check }) => {
    const variables = getMobileThemeRuntimeVariables(themeId, appearance, platform);
    check(variables, base);
    expectVisibleSelection(variables, base);
  });
});
