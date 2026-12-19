import { describe, expect, it, vi } from "vite-plus/test";

/**
 * The font table is built once at import from Platform.OS, so every platform
 * gets a fresh module: reset the registry, then import again with the other OS.
 */
const platform = vi.hoisted(() => ({ os: "ios" as "ios" | "android" }));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
}));

async function loadFontFamilies(os: "ios" | "android") {
  platform.os = os;
  vi.resetModules();
  return import("./fontFamilies");
}

const PLATFORMS = ["ios", "android"] as const;
type PlatformOS = (typeof PLATFORMS)[number];

const systemFamilies: Readonly<Record<PlatformOS, Record<string, string>>> = {
  ios: { regular: "System", medium: "System", semibold: "System", bold: "System" },
  android: {
    regular: "sans-serif",
    medium: "sans-serif",
    semibold: "sans-serif-medium",
    bold: "sans-serif",
  },
};

const systemMonoFamily: Readonly<Record<PlatformOS, string>> = {
  ios: "ui-monospace",
  android: "monospace",
};

const defaultFontId: Readonly<Record<PlatformOS, string>> = {
  ios: "system",
  android: "dm-sans",
};

describe.each(PLATFORMS)("fontFamilies on %s", (os) => {
  it("builds the system family table per weight", async () => {
    const { MOBILE_FONT_FAMILIES } = await loadFontFamilies(os);

    expect(MOBILE_FONT_FAMILIES.system).toEqual(systemFamilies[os]);
  });

  it("maps the system mono family", async () => {
    const { MOBILE_MONO_FONT_FAMILIES } = await loadFontFamilies(os);

    expect(MOBILE_MONO_FONT_FAMILIES.system).toBe(systemMonoFamily[os]);
  });

  it("defaults the font id per platform", async () => {
    const { DEFAULT_MOBILE_FONT_ID } = await loadFontFamilies(os);

    expect(DEFAULT_MOBILE_FONT_ID).toBe(defaultFontId[os]);
  });

  it.each(["system", "dm-sans"] as const)("resolveMobileFontId passes %s through", async (id) => {
    const { resolveMobileFontId } = await loadFontFamilies(os);

    expect(resolveMobileFontId(id)).toBe(id);
  });

  it.each([null, undefined, "", "serif", 1] as const)(
    "resolveMobileFontId falls back to the platform default for %s",
    async (value) => {
      const { resolveMobileFontId } = await loadFontFamilies(os);

      expect(resolveMobileFontId(value)).toBe(defaultFontId[os]);
    },
  );

  it.each(["system", "meslo"] as const)("resolveMobileMonoFontId passes %s through", async (id) => {
    const { resolveMobileMonoFontId } = await loadFontFamilies(os);

    expect(resolveMobileMonoFontId(id)).toBe(id);
  });

  it.each([null, undefined, "", "serif", "dm-sans", 1] as const)(
    "resolveMobileMonoFontId falls back to meslo for %s",
    async (value) => {
      const { resolveMobileMonoFontId } = await loadFontFamilies(os);

      expect(resolveMobileMonoFontId(value)).toBe("meslo");
    },
  );
});

describe("bundled families", () => {
  it("maps the dm-sans weights", async () => {
    const { MOBILE_FONT_FAMILIES } = await loadFontFamilies("ios");

    expect(MOBILE_FONT_FAMILIES["dm-sans"]).toEqual({
      regular: "DMSans-Regular",
      medium: "DMSans-Medium",
      semibold: "DMSans-Bold",
      bold: "DMSans-Bold",
    });
  });

  it("defaults mono to meslo and maps it", async () => {
    const { DEFAULT_MOBILE_MONO_FONT_ID, MOBILE_MONO_FONT_FAMILIES } =
      await loadFontFamilies("ios");

    expect(DEFAULT_MOBILE_MONO_FONT_ID).toBe("meslo");
    expect(MOBILE_MONO_FONT_FAMILIES.meslo).toBe("MesloLGS-NF-Regular");
  });
});

describe("resolveFontFamilyVariables", () => {
  it("sets every family variable from the font and mono font ids", async () => {
    const { MOBILE_FONT_FAMILIES, MOBILE_MONO_FONT_FAMILIES, resolveFontFamilyVariables } =
      await loadFontFamilies("ios");
    const families = MOBILE_FONT_FAMILIES["dm-sans"];

    expect(resolveFontFamilyVariables("dm-sans", "meslo")).toEqual({
      "--font-sans": families.regular,
      "--font-medium": families.medium,
      "--t3-font-semibold": families.semibold,
      "--font-bold": families.bold,
      "--font-mono": MOBILE_MONO_FONT_FAMILIES.meslo,
    });
  });

  it("leaves --font-mono unchanged when only the font id changes", async () => {
    const { resolveFontFamilyVariables } = await loadFontFamilies("ios");

    expect(resolveFontFamilyVariables("dm-sans", "meslo")["--font-mono"]).toBe(
      resolveFontFamilyVariables("system", "meslo")["--font-mono"],
    );
  });
});
