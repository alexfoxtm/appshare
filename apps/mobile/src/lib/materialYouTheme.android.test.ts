/**
 * Pins the Material You palette mapping: the alpha byte (including malformed
 * colors and the clamp), the HCT tone picks, the light/dark user bubble and the
 * appearance-only alphas, plus the fact that every mapped key overrides the
 * base variables while base-only keys survive.
 */

import { readFileSync } from "node:fs";

import { describe, expect, it } from "vite-plus/test";

import defaultThemeVariables from "../../generated-uniwind-default-theme-variables.json";
import { materialYouPaletteToMobileThemeVariables } from "./materialYouTheme.android";
import type { MaterialYouPalette } from "./materialYouPalette";
import type {
  MobileThemeAppearance,
  MobileThemeVariable,
  MobileThemeVariables,
} from "./mobileTheme";

const DEFAULTS = defaultThemeVariables as Readonly<
  Record<MobileThemeAppearance, MobileThemeVariables>
>;

/** The Material 3 baseline scheme: one complete, valid palette. */
const PALETTE: MaterialYouPalette = {
  primary: "#6750A4",
  onPrimary: "#FFFFFF",
  primaryContainer: "#EADDFF",
  onPrimaryContainer: "#21005D",
  inversePrimary: "#D0BCFF",
  secondaryContainer: "#E8DEF8",
  onSecondaryContainer: "#1D192B",
  tertiary: "#7D5260",
  tertiaryContainer: "#FFD8E4",
  onTertiaryContainer: "#31111D",
  surface: "#FEF7FF",
  onSurface: "#1D1B20",
  onSurfaceVariant: "#CAC4D0",
  surfaceContainer: "#F3EDF7",
  surfaceContainerHigh: "#ECE6F0",
  surfaceContainerHighest: "#E6E0E9",
  surfaceContainerLow: "#F7F2FA",
  surfaceContainerLowest: "#FFFFFF",
  errorContainer: "#F9DEDC",
  onErrorContainer: "#410E0B",
  outline: "#79747E",
  outlineVariant: "#CAC4D0",
  scrim: "#000000",
};

/** A base where every variable is distinguishable from anything the mapping sets. */
const SENTINEL_BASE = Object.fromEntries(
  Object.keys(DEFAULTS.light).map((key) => [key, `base:${key}`]),
) as MobileThemeVariables;

/** The five variables the mapping leaves to the base. */
const BASE_ONLY_KEYS: ReadonlySet<MobileThemeVariable> = new Set([
  "--color-prominent-action",
  "--color-prominent-action-foreground",
  "--color-warning",
  "--color-warning-border",
  "--color-warning-foreground",
]);

function map(
  palette: Partial<MaterialYouPalette> = {},
  appearance: MobileThemeAppearance = "light",
  base: MobileThemeVariables = DEFAULTS.light,
): MobileThemeVariables {
  return materialYouPaletteToMobileThemeVariables({ ...PALETTE, ...palette }, appearance, base);
}

/**
 * The mapping only passes fixed alphas inside [0, 1], so the clamp has no
 * observable mapping key. Run the real helper body from the source instead, so
 * dropping the clamp still fails this table.
 */
function withAlphaFromSource(): (color: string, alpha: number) => string {
  const source = readFileSync(new URL("./materialYouTheme.android.ts", import.meta.url), "utf8");
  const body = /function withAlpha\(color: string, alpha: number\): string \{([\s\S]*?)\n\}/u.exec(
    source,
  )?.[1];
  if (!body) throw new Error("withAlpha is no longer in materialYouTheme.android.ts");
  return new Function("color", "alpha", body) as (color: string, alpha: number) => string;
}

const withAlpha = withAlphaFromSource();

type MappingCase = {
  readonly name: string;
  readonly check: () => void;
};

const cases: ReadonlyArray<MappingCase> = [
  {
    name: "appends the 98% alpha byte to a six-digit hex",
    check: () => {
      expect(map({ surfaceContainerLow: "#123456" })["--color-sheet"]).toBe("#123456FA");
    },
  },
  {
    name: "drops an existing alpha byte and takes the new one",
    check: () => {
      expect(map({ surfaceContainerLow: "#12345680" })["--color-sheet"]).toBe("#123456FA");
    },
  },
  {
    name: "passes every malformed color through unchanged",
    check: () => {
      for (const color of ["#ABC", "red", "", "#12G456"]) {
        expect(map({ surfaceContainerLow: color })["--color-sheet"], color).toBe(color);
      }
    },
  },
  {
    name: "clamps the alpha byte at both ends",
    check: () => {
      const expected: ReadonlyArray<readonly [number, string]> = [
        [0, "00"],
        [1, "FF"],
        [1.4, "FF"],
        [-0.2, "00"],
      ];
      for (const [alpha, byte] of expected) {
        expect(withAlpha("#123456", alpha), String(alpha)).toBe(`#123456${byte}`);
      }
    },
  },
  {
    name: "light takes the user bubble from primary and onPrimary",
    check: () => {
      const variables = map({}, "light");
      expect(variables["--color-user-bubble"]).toBe(PALETTE.primary);
      expect(variables["--color-user-bubble-foreground"]).toBe(PALETTE.onPrimary);
    },
  },
  {
    name: "dark takes the user bubble from inversePrimary at tone 30 and 90",
    check: () => {
      const variables = map({}, "dark");
      expect(variables["--color-user-bubble"]).toBe("#4D3D76FF");
      expect(variables["--color-user-bubble-foreground"]).toBe("#E9DDFFFF");
    },
  },
  {
    name: "light takes markdown body and strong text from onSurfaceVariant at tone 10",
    check: () => {
      const variables = map({}, "light");
      expect(variables["--color-md-body"]).toBe("#1D1A23FF");
      expect(variables["--color-md-strong"]).toBe("#1D1A23FF");
    },
  },
  {
    name: "dark takes markdown body and strong text from onSurfaceVariant at tone 90",
    check: () => {
      const variables = map({}, "dark");
      expect(variables["--color-md-body"]).toBe("#E7E0ECFF");
      expect(variables["--color-md-strong"]).toBe("#E7E0ECFF");
    },
  },
  {
    name: "passes a malformed palette color through the tone pick",
    check: () => {
      const variables = map({ onSurfaceVariant: "not-a-color" }, "dark");
      expect(variables["--color-md-body"]).toBe("not-a-color");
      expect(variables["--color-md-strong"]).toBe("not-a-color");
    },
  },
  {
    name: "uses the appearance-only alphas for panel, border, backdrop and glass",
    check: () => {
      const light = map({}, "light");
      const dark = map({}, "dark");
      expect(light["--color-composer-panel"]).toBe("#F7F2FAE0");
      expect(dark["--color-composer-panel"]).toBe("#F7F2FAEB");
      expect(light["--color-border"]).toBe("#CAC4D0A6");
      expect(dark["--color-border"]).toBe("#CAC4D080");
      expect(light["--color-backdrop"]).toBe("#00000038");
      expect(dark["--color-backdrop"]).toBe("#0000007A");
      expect(light["--color-glass-surface"]).toBe("#ECE6F0B8");
      expect(dark["--color-glass-surface"]).toBe("#ECE6F0C7");
    },
  },
  {
    name: "overrides every mapped key and preserves the base-only keys",
    check: () => {
      const variables = map({}, "light", SENTINEL_BASE);
      for (const key of Object.keys(SENTINEL_BASE) as MobileThemeVariable[]) {
        if (BASE_ONLY_KEYS.has(key)) {
          expect(variables[key], key).toBe(SENTINEL_BASE[key]);
        } else {
          expect(variables[key], key).not.toBe(SENTINEL_BASE[key]);
        }
      }
    },
  },
];

describe("materialYouPaletteToMobileThemeVariables", () => {
  it.each<MappingCase>(cases)("$name", ({ check }) => check());
});
