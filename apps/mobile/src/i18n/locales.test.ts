import { describe, expect, it } from "vite-plus/test";

import { DEFAULT_LOCALE, resolveSavedLanguage, SUPPORTED_LOCALES } from "./locales";

describe("resolveSavedLanguage", () => {
  it("stays English until the user picks a language", () => {
    expect(DEFAULT_LOCALE).toBe("en");
    expect(resolveSavedLanguage(undefined)).toBe("en");
  });

  it("follows the device only when System was picked", () => {
    expect(resolveSavedLanguage("system")).toBe("system");
  });

  it("applies every supported language", () => {
    for (const locale of SUPPORTED_LOCALES) {
      expect(resolveSavedLanguage(locale)).toBe(locale);
    }
  });

  it("falls back to English for an unknown value, never to a blank screen", () => {
    expect(resolveSavedLanguage("de-DE")).toBe("en");
    expect(resolveSavedLanguage("")).toBe("en");
    expect(resolveSavedLanguage("klingon")).toBe("en");
  });
});
