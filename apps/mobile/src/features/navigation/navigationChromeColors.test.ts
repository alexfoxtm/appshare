import { expect, it } from "vite-plus/test";

import defaultThemeVariables from "../../../generated-uniwind-default-theme-variables.json";
import { flattenThemeColor, type MobileThemeVariables } from "../../lib/mobileTheme";
import { navigationChromeColors } from "./navigationChromeColors";

const light = defaultThemeVariables.light as MobileThemeVariables;
const dark = defaultThemeVariables.dark as MobileThemeVariables;

it("uses the plain surface fill in light themes", () => {
  const floating = navigationChromeColors(light, "floating");
  expect(floating.containerColor).toBe(light["--color-secondary"]);
  expect(floating.indicatorColor).not.toBe(floating.containerColor);
  expect(floating.selectedColor).toMatch(/^(#|rgba?\()/);
  expect(floating.unselectedColor).toMatch(/^(#|rgba?\()/);
});

it("lifts the floating fill off a dark page instead of letting the shadow vanish", () => {
  const floating = navigationChromeColors(dark, "floating");
  expect(floating.containerColor).not.toBe(dark["--color-secondary"]);
  expect(floating.containerColor).not.toBe(dark["--color-screen"]);
  expect(floating.indicatorColor).not.toBe(floating.containerColor);
  expect(floating.unselectedColor).not.toBe(floating.containerColor);
});

it("rails read as the header surface while bars sit just above it", () => {
  const rail = navigationChromeColors(light, "rail");
  expect(rail.containerColor).toBe(
    flattenThemeColor(light["--color-header"], light["--color-screen"]),
  );
  const bar = navigationChromeColors(light, "bar");
  expect(bar.containerColor).not.toBe(rail.containerColor);
});
