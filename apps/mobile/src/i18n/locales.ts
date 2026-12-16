import { SYSTEM_LANGUAGE } from "@t3tools/client-runtime/locales";

import gtConfig from "../../gt.config.json";

export const DEFAULT_LOCALE = gtConfig.defaultLocale;
export const SUPPORTED_LOCALES: ReadonlyArray<string> = [DEFAULT_LOCALE, ...gtConfig.locales];

/**
 * The saved `language` preference as the app uses it: "system" follows the
 * device, a supported locale applies, and anything unset or unknown stays
 * English. Following the system until the user picks would be one line here:
 * return SYSTEM_LANGUAGE for an unset value.
 */
export function resolveSavedLanguage(language: string | undefined): string {
  if (language === SYSTEM_LANGUAGE) return SYSTEM_LANGUAGE;
  return language !== undefined && SUPPORTED_LOCALES.includes(language) ? language : DEFAULT_LOCALE;
}
