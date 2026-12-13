import {
  DEFAULT_MOBILE_THEME_ID,
  type MobileThemeIds,
} from "@t3tools/shared/mobileTheme";

// The theme derivation is shared with apps/mobile-nitro.
export * from "@t3tools/shared/mobileTheme";

// Mobile ships one AppShare palette. Ids stored by older builds stay in
// preferences but no longer tint the interface.
export function resolveMobileThemeIds(_preferences?: {
  readonly themeId?: unknown;
  readonly lightThemeId?: unknown;
  readonly darkThemeId?: unknown;
}): MobileThemeIds {
  return { light: DEFAULT_MOBILE_THEME_ID, dark: DEFAULT_MOBILE_THEME_ID };
}
