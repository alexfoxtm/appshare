/** Settings pages a Settings row opens. */
export const SETTINGS_PAGE_TARGETS = [
  "SettingsAppearance",
  "SettingsLanguage",
  "SettingsAppShareNetwork",
  "SettingsOpenSourceLicenses",
] as const;

export type SettingsPageTarget = (typeof SETTINGS_PAGE_TARGETS)[number];
