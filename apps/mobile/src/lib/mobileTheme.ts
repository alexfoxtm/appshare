import {
  DEFAULT_MOBILE_THEME_ID,
  resolveMobileThemeIds as resolveStoredMobileThemeIds,
  type MobileThemeId,
  type MobileThemeIds,
} from "@t3tools/shared/mobileTheme";

import { isSystemColorsAvailable } from "./materialYouPalette";

// The theme derivation is shared with apps/mobile-nitro.
export * from "@t3tools/shared/mobileTheme";

// Mobile ships the AppShare palette, plus Material You where Android offers
// wallpaper colors. Other ids stored by older builds no longer tint the app.
export function resolveMobileThemeIds(
  preferences?: {
    readonly themeId?: unknown;
    readonly lightThemeId?: unknown;
    readonly darkThemeId?: unknown;
  },
  systemColors: boolean = isSystemColorsAvailable,
): MobileThemeIds {
  const stored = resolveStoredMobileThemeIds(preferences ?? {});
  const keep = (id: MobileThemeId): MobileThemeId =>
    id === "material-you" && systemColors ? id : DEFAULT_MOBILE_THEME_ID;
  return { light: keep(stored.light), dark: keep(stored.dark) };
}
