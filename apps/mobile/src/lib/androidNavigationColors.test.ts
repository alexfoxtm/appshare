import { describe, expect, it } from "vite-plus/test";

import { androidNavigationColors } from "./androidNavigationColors";
import {
  flattenThemeColor,
  themeColorContrastRatio,
  themeColorWithAlpha,
  type MobileThemeVariables,
} from "./mobileTheme";

const OPAQUE_HEX = /^#[0-9a-f]{6}$/;

// Only the roles androidNavigationColors reads, so the table stays about its ladder.
const light = {
  "--color-screen": "#f4f4f5",
  "--color-header": "#ffffff",
  "--color-header-foreground": "#18181b",
  "--color-secondary": "#e4e4e7",
  "--color-secondary-foreground": "#27272a",
  "--color-grouped-card": "#ffffff",
} as MobileThemeVariables;

const dark = {
  "--color-screen": "#101014",
  "--color-header": "#1c1c22",
  "--color-header-foreground": "#f4f4f5",
  "--color-secondary": "#17171c",
  "--color-secondary-foreground": "#fafafa",
  "--color-grouped-card": "#141419",
} as MobileThemeVariables;

// The secondary fill already clears 1.25:1 against both dark surfaces.
const clearedDark = { ...dark, "--color-secondary": "#3a3a44" } as MobileThemeVariables;

type Result = ReturnType<typeof androidNavigationColors>;
type Row = {
  readonly name: string;
  readonly colors: MobileThemeVariables;
  readonly check: (result: Result, colors: MobileThemeVariables) => void;
};

function expectOpaqueHex(result: Result) {
  for (const color of Object.values(result)) expect(color).toMatch(OPAQUE_HEX);
}

function expectContrast(first: string, second: string, minimum: number) {
  expect(themeColorContrastRatio(first, second)).toBeGreaterThanOrEqual(minimum);
}

const railRows: Row[] = [
  {
    name: "lays the container on the header flattened over the screen",
    colors: light,
    check: (result, colors) =>
      expect(result.containerColor).toBe(
        flattenThemeColor(colors["--color-header"], colors["--color-screen"]),
      ),
  },
  {
    name: "lifts the indicator to 1.5:1 on the container",
    colors: light,
    check: (result) => expectContrast(result.indicatorColor, result.containerColor, 1.5),
  },
  {
    name: "keeps the selected label at 4.5:1 on the indicator and the container",
    colors: light,
    check: (result) => {
      expectContrast(result.selectedColor, result.indicatorColor, 4.5);
      expectContrast(result.selectedColor, result.containerColor, 4.5);
    },
  },
  {
    name: "flattens the header foreground for the unselected label",
    colors: light,
    check: (result, colors) =>
      expect(result.unselectedColor).toBe(
        flattenThemeColor(colors["--color-header-foreground"], result.containerColor),
      ),
  },
];

const standardRows: Row[] = [
  {
    name: "washes the header foreground at 5% over the header",
    colors: light,
    check: (result, colors) =>
      expect(result.containerColor).toBe(
        flattenThemeColor(
          themeColorWithAlpha(colors["--color-header-foreground"], 0.05),
          flattenThemeColor(colors["--color-header"], colors["--color-screen"]),
        ),
      ),
  },
  {
    name: "flattens the header foreground for the unselected label",
    colors: light,
    check: (result, colors) =>
      expect(result.unselectedColor).toBe(
        flattenThemeColor(colors["--color-header-foreground"], result.containerColor),
      ),
  },
];

const floatingRows: Row[] = [
  {
    name: "light: flattens the secondary color on the screen for the container",
    colors: light,
    check: (result, colors) =>
      expect(result.containerColor).toBe(
        flattenThemeColor(colors["--color-secondary"], colors["--color-screen"]),
      ),
  },
  {
    name: "light: keeps the unselected label at 4.5:1 on the container",
    colors: light,
    check: (result) => expectContrast(result.unselectedColor, result.containerColor, 4.5),
  },
  {
    name: "dark: lifts a fill close to the screen off the screen and the grouped card",
    colors: dark,
    check: (result, colors) => {
      expect(result.containerColor).not.toBe(
        flattenThemeColor(colors["--color-secondary"], colors["--color-screen"]),
      );
      expectContrast(result.containerColor, colors["--color-screen"], 1.25);
      expectContrast(
        result.containerColor,
        flattenThemeColor(colors["--color-grouped-card"], colors["--color-screen"]),
        1.25,
      );
    },
  },
  {
    name: "dark: lifts the indicator to 1.5:1 on the container",
    colors: dark,
    check: (result) => expectContrast(result.indicatorColor, result.containerColor, 1.5),
  },
  {
    name: "dark: keeps the selected label at 4.5:1 on the indicator and the container",
    colors: dark,
    check: (result) => {
      expectContrast(result.selectedColor, result.indicatorColor, 4.5);
      expectContrast(result.selectedColor, result.containerColor, 4.5);
    },
  },
  {
    name: "dark: keeps the unselected label at 4.5:1 on the container",
    colors: dark,
    check: (result) => expectContrast(result.unselectedColor, result.containerColor, 4.5),
  },
  {
    name: "dark: returns a fill that already clears 1.25:1 unchanged",
    colors: clearedDark,
    check: (result, colors) =>
      expect(result.containerColor).toBe(
        flattenThemeColor(colors["--color-secondary"], colors["--color-screen"]),
      ),
  },
];

describe("rail", () => {
  it.each(railRows)("$name", ({ colors, check }) => {
    const result = androidNavigationColors(colors, true);
    expectOpaqueHex(result);
    check(result, colors);
  });
});

describe("standard", () => {
  it.each(standardRows)("$name", ({ colors, check }) => {
    const result = androidNavigationColors(colors, false);
    expectOpaqueHex(result);
    check(result, colors);
  });
});

describe("floating", () => {
  it.each(floatingRows)("$name", ({ colors, check }) => {
    const result = androidNavigationColors(colors, false, true);
    expectOpaqueHex(result);
    check(result, colors);
  });
});

it("gives the rail and the floating pill different containers for the same palette", () => {
  expect(androidNavigationColors(light, true).containerColor).not.toBe(
    androidNavigationColors(light, false, true).containerColor,
  );
});
