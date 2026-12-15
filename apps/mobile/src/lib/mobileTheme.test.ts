import { describe, expect, it } from "vite-plus/test";

import { DEFAULT_MOBILE_THEME_ID, resolveMobileThemeIds } from "./mobileTheme";

describe("resolveMobileThemeIds", () => {
  it("keeps Material You where the system offers wallpaper colors", () => {
    expect(resolveMobileThemeIds({ themeId: "material-you" }, true)).toEqual({
      light: "material-you",
      dark: "material-you",
    });
  });

  it("falls back to the AppShare palette without wallpaper colors", () => {
    expect(resolveMobileThemeIds({ themeId: "material-you" }, false)).toEqual({
      light: DEFAULT_MOBILE_THEME_ID,
      dark: DEFAULT_MOBILE_THEME_ID,
    });
  });

  it("drops other stored palettes from older builds", () => {
    expect(
      resolveMobileThemeIds({ lightThemeId: "t3-chat", darkThemeId: "material-you" }, true),
    ).toEqual({ light: DEFAULT_MOBILE_THEME_ID, dark: "material-you" });
    expect(resolveMobileThemeIds(undefined, true)).toEqual({
      light: DEFAULT_MOBILE_THEME_ID,
      dark: DEFAULT_MOBILE_THEME_ID,
    });
  });
});
