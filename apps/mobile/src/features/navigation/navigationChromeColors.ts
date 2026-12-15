import {
  flattenThemeColor,
  isDarkThemeColor,
  themeColorWithAlpha,
  themeColorWithContrast,
  type MobileThemeVariables,
} from "../../lib/mobileTheme";

export type NavigationChromeVariant = "floating" | "bar" | "rail";

export interface NavigationChromeColors {
  readonly containerColor: string;
  readonly indicatorColor: string;
  readonly selectedColor: string;
  readonly unselectedColor: string;
}

// A dark page swallows the native shadow, so the fill alone has to lift the
// pill off the page and off the cards it floats over. This follows T3's
// Android workspace navigation colors.
function floatingContainerColor(colors: MobileThemeVariables): string {
  const screen = colors["--color-screen"];
  const fill = flattenThemeColor(colors["--color-secondary"], screen);
  if (!isDarkThemeColor(screen)) return fill;
  return themeColorWithContrast(
    fill,
    [screen, flattenThemeColor(colors["--color-grouped-card"], screen)],
    1.25,
  );
}

export function navigationChromeColors(
  colors: MobileThemeVariables,
  variant: NavigationChromeVariant,
): NavigationChromeColors {
  const screen = colors["--color-screen"];
  const header = flattenThemeColor(colors["--color-header"], screen);
  const floating = variant === "floating";
  const containerColor =
    variant === "rail"
      ? header
      : floating
        ? floatingContainerColor(colors)
        : flattenThemeColor(themeColorWithAlpha(colors["--color-header-foreground"], 0.05), header);
  // The lifted dark pill already took the secondary fill's place, so its indicator lifts further.
  const indicatorColor = themeColorWithContrast(
    floating && isDarkThemeColor(screen)
      ? containerColor
      : flattenThemeColor(colors["--color-secondary"], containerColor),
    containerColor,
    1.5,
  );
  return {
    containerColor,
    indicatorColor,
    selectedColor: themeColorWithContrast(
      flattenThemeColor(colors["--color-secondary-foreground"], indicatorColor),
      [indicatorColor, containerColor],
    ),
    unselectedColor: floating
      ? themeColorWithContrast(
          flattenThemeColor(colors["--color-secondary-foreground"], containerColor),
          containerColor,
        )
      : flattenThemeColor(colors["--color-header-foreground"], containerColor),
  };
}
