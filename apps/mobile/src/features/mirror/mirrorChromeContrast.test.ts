/**
 * WCAG contrast pins for the Neon rail chrome and its sheets, per platform.
 *
 * Every opaque chrome text/icon is measured against its actual surface in
 * BOTH themes, using the token values from the theme files
 * (`generated-uniwind-default-theme-variables.json`), never guesses. Text
 * (including the 13–15 px semibold chrome labels) must hold 4.5:1; icons
 * and large text must hold 3:1. Disabled controls are exempt from WCAG but
 * are pinned at 3:1 anyway since the wash already clears it.
 *
 * The chrome uses fixed dark surfaces (`#222326` round buttons, `#282A2E`
 * display avatar, `#1C1D20` menu/help panels, `#232B3D` selected rows), so
 * the foregrounds on them are likewise fixed literals — the theme's light
 * values (near-black) measured ~1.0–1.1:1 on those surfaces before this
 * pass. Class strings are pinned separately in
 * `MirrorChromeSurface.test.tsx`; this file pins the ratios, so editing a
 * token or a surface in either file fails loudly here.
 *
 * Excluded with reason: the top bar and Display chip are transparent over
 * live video (no stable surface to measure), press states (`active:*`) are
 * transient, dividers are decorative non-text, and the Display card /
 * chooser sheet sit on theme glass (`GlassSurface`, `bg-sheet`) whose
 * variables already adapt per appearance.
 */

import { describe, expect, it } from "vite-plus/test";

import defaultThemeVariables from "../../../generated-uniwind-default-theme-variables.json";

type Appearance = "light" | "dark";
type Platform = "ios" | "android";

const themes = defaultThemeVariables as Readonly<
  Record<Appearance, Readonly<Record<string, string>>>
>;

function channels(color: string): readonly [number, number, number] {
  const hex = /^#([\da-f]{2})([\da-f]{2})([\da-f]{2})$/i.exec(color.trim());
  if (hex) return [hex[1], hex[2], hex[3]].map((part) => Number.parseInt(part!, 16)) as [number, number, number];
  const rgb = /^rgba?\(\s*(\d+)[,\s]+(\d+)[,\s]+(\d+)/i.exec(color.trim());
  if (rgb) return [Number(rgb[1]), Number(rgb[2]), Number(rgb[3])];
  throw new Error(`Cannot parse color ${color}`);
}

function luminance(color: string): number {
  const linear = channels(color).map((channel) => {
    const value = channel / 255;
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * linear[0]! + 0.7152 * linear[1]! + 0.0722 * linear[2]!;
}

function contrastRatio(first: string, second: string): number {
  const firstLuminance = luminance(first);
  const secondLuminance = luminance(second);
  return (
    (Math.max(firstLuminance, secondLuminance) + 0.05) /
    (Math.min(firstLuminance, secondLuminance) + 0.05)
  );
}

/** Translucent white layered over an opaque surface, as uniwind renders it. */
function flattenOver(rgbaWhite: string, surface: string): string {
  const match = /^rgba?\(\s*(\d+)[,\s]+(\d+)[,\s]+(\d+)[,\s/]+([\d.]+)\s*\)$/i.exec(rgbaWhite);
  if (!match) throw new Error(`Cannot parse translucent color ${rgbaWhite}`);
  const alpha = Number(match[4]);
  const behind = channels(surface);
  const blended = [match[1], match[2], match[3]].map((part, index) =>
    Math.round(Number(part) * alpha + behind[index]! * (1 - alpha)),
  );
  return `#${blended.map((part) => part.toString(16).padStart(2, "0")).join("")}`;
}

// Fixed dark chrome surfaces, from MirrorChromeSurface.
const BUTTON = "#222326";
const AVATAR = "#282A2E";
const DESTRUCTIVE_BUTTON = "#2B1517";
const PANEL = "#1C1D20";
const SELECTED_ROW = "#232B3D";
// The choice pill is white at 6% over the panel; measure its blend.
const CHOICE_PILL = flattenOver("rgba(255, 255, 255, 0.06)", PANEL);

// Fixed chrome foregrounds, from MirrorChromeSurface.
const FG = "#F5F5F5";
const FG_MUTED = "#9BA0A6";
const CHECK = "#4B7CF3";
const ROSE = "#FF8A8D";
// iOS keeps its own blue, deepened so white selected text holds 4.5:1.
const IOS_FILL = "#0066FF";
const DESTRUCTIVE: Record<Platform, string> = { ios: "#FF6961", android: "#FF8A8D" };
const DISABLED_ICON: Record<Platform, string> = { ios: "#8E8E93", android: "#818181" };

type ChromePair = {
  readonly name: string;
  readonly surface: string;
  readonly foreground: (appearance: Appearance) => string;
  readonly kind: "text" | "icon";
  readonly platforms?: ReadonlyArray<Platform>;
};

const PAIRS: ReadonlyArray<ChromePair> = [
  // Rail round buttons and the display avatar (fixed dark circles).
  { name: "rail icon on tonal button", surface: BUTTON, foreground: () => FG, kind: "icon" },
  { name: "display avatar icon", surface: AVATAR, foreground: () => FG, kind: "icon" },
  {
    name: "destructive X icon",
    surface: DESTRUCTIVE_BUTTON,
    foreground: () => DESTRUCTIVE.ios,
    kind: "icon",
    platforms: ["ios"],
  },
  {
    name: "destructive X icon",
    surface: DESTRUCTIVE_BUTTON,
    foreground: () => DESTRUCTIVE.android,
    kind: "icon",
    platforms: ["android"],
  },
  {
    name: "disabled icon wash",
    surface: BUTTON,
    foreground: () => DISABLED_ICON.ios,
    kind: "icon",
    platforms: ["ios"],
  },
  {
    name: "disabled icon wash",
    surface: BUTTON,
    foreground: () => DISABLED_ICON.android,
    kind: "icon",
    platforms: ["android"],
  },
  // Active toggle: white icon on the fill (3:1) and white 13 px semibold
  // segment text on the fill (4.5:1).
  { name: "active icon on iOS fill", surface: IOS_FILL, foreground: () => "#ffffff", kind: "icon", platforms: ["ios"] },
  { name: "selected segment text on iOS fill", surface: IOS_FILL, foreground: () => "#ffffff", kind: "text", platforms: ["ios"] },
  {
    name: "active icon on Android fill",
    surface: "#000000", // replaced per appearance below
    foreground: () => "#ffffff",
    kind: "icon",
    platforms: ["android"],
  },
  // Anchored menu panel and help sheet (fixed dark platter).
  { name: "panel title", surface: PANEL, foreground: () => FG, kind: "text" },
  { name: "panel back chevron", surface: PANEL, foreground: () => FG, kind: "icon" },
  { name: "menu row title", surface: PANEL, foreground: () => FG, kind: "text" },
  { name: "menu row title on selected row", surface: SELECTED_ROW, foreground: () => FG, kind: "text" },
  { name: "menu row icon", surface: PANEL, foreground: () => FG_MUTED, kind: "icon" },
  { name: "menu row icon on selected row", surface: SELECTED_ROW, foreground: () => FG_MUTED, kind: "icon" },
  { name: "menu row value", surface: PANEL, foreground: () => FG_MUTED, kind: "text" },
  { name: "menu row value on selected row", surface: SELECTED_ROW, foreground: () => FG_MUTED, kind: "text" },
  { name: "menu checkmark", surface: PANEL, foreground: () => CHECK, kind: "icon" },
  { name: "menu checkmark on selected row", surface: SELECTED_ROW, foreground: () => CHECK, kind: "icon" },
  {
    name: "destructive menu row icon",
    surface: PANEL,
    foreground: () => DESTRUCTIVE.ios,
    kind: "icon",
    platforms: ["ios"],
  },
  {
    name: "destructive menu row icon",
    surface: PANEL,
    foreground: () => DESTRUCTIVE.android,
    kind: "icon",
    platforms: ["android"],
  },
  { name: "choice title", surface: PANEL, foreground: () => FG, kind: "text" },
  { name: "choice leading icon", surface: PANEL, foreground: () => FG_MUTED, kind: "icon" },
  { name: "choice unselected text on pill", surface: CHOICE_PILL, foreground: () => FG, kind: "text" },
  { name: "choice note", surface: PANEL, foreground: () => FG_MUTED, kind: "text" },
  { name: "help title", surface: PANEL, foreground: () => FG, kind: "text" },
  { name: "help gesture rows", surface: PANEL, foreground: () => FG_MUTED, kind: "text" },
  { name: "quality error note", surface: PANEL, foreground: () => ROSE, kind: "text" },
  // Key strip: theme pills on the fixed dark strip row.
  {
    name: "key glyph on theme pill",
    surface: "#000000", // replaced per appearance below
    foreground: (appearance) => themes[appearance]!["--color-secondary-foreground"]!,
    kind: "text",
  },
  {
    name: "latched key glyph on theme fill",
    surface: "#000000", // replaced per appearance below
    foreground: (appearance) => themes[appearance]!["--color-primary-foreground"]!,
    kind: "text",
  },
  // Quality rows: theme cards drawn inside the panel; the card fill comes
  // from the theme, so these pairs must hold in both appearances too.
  {
    name: "quality row label on theme card",
    surface: "#000000", // replaced per appearance below
    foreground: (appearance) => themes[appearance]!["--color-secondary-foreground"]!,
    kind: "text",
  },
  {
    name: "quality row subtitle on theme card",
    surface: "#000000", // replaced per appearance below
    foreground: (appearance) => themes[appearance]!["--color-foreground-muted"]!,
    kind: "text",
  },
  {
    name: "quality row check on theme card",
    surface: "#000000", // replaced per appearance below
    foreground: (appearance) => themes[appearance]!["--color-primary"]!,
    kind: "icon",
  },
];

function surfaceFor(pair: ChromePair, appearance: Appearance): string {
  switch (pair.name) {
    case "active icon on Android fill":
      return themes[appearance]!["--color-primary"]!;
    case "key glyph on theme pill":
    case "quality row label on theme card":
    case "quality row subtitle on theme card":
    case "quality row check on theme card":
      return themes[appearance]!["--color-secondary"]!;
    case "latched key glyph on theme fill":
      return themes[appearance]!["--color-primary"]!;
    default:
      return pair.surface;
  }
}

const APPEARANCES: ReadonlyArray<Appearance> = ["light", "dark"];
const PLATFORMS: ReadonlyArray<Platform> = ["ios", "android"];

describe("Neon chrome contrast holds in both themes on both platforms", () => {
  for (const pair of PAIRS) {
    for (const platform of pair.platforms ?? PLATFORMS) {
      for (const appearance of APPEARANCES) {
        const minimum = pair.kind === "text" ? 4.5 : 3;
        it(`${pair.name} (${platform}, ${appearance}) holds ${minimum}:1`, () => {
          const surface = surfaceFor(pair, appearance);
          const ratio = contrastRatio(pair.foreground(appearance), surface);
          expect(
            ratio,
            `${pair.name} on ${surface} (${platform} ${appearance}): ${ratio.toFixed(2)}:1, need ${minimum}:1`,
          ).toBeGreaterThanOrEqual(minimum);
        });
      }
    }
  }
});
