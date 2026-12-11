import { afterEach, expect, it, vi } from "vite-plus/test";

// Keep config parsing independent of local env files and build credentials.
vi.mock("../../scripts/lib/public-config.ts", () => ({
  loadRepoEnv: () => ({ APP_VARIANT: process.env.APP_VARIANT }),
}));

afterEach(() => {
  vi.unstubAllEnvs();
});

async function loadConfig(variant: string | undefined) {
  vi.resetModules();
  vi.stubEnv("APP_VARIANT", variant);
  return (await import("./app.config.ts")).default;
}

it.each(["prod"])("rejects APP_VARIANT=%j before selecting production IDs", async (value) => {
  await expect(loadConfig(value)).rejects.toThrow(
    "APP_VARIANT must be development, preview, or production.",
  );
});

it.each([
  [undefined, "dev.appshare.ipad", "dev.appshare.android"],
  ["production", "dev.appshare.ipad", "dev.appshare.android"],
])(
  "uses the AppShare identifiers for APP_VARIANT=%j",
  async (value, iosIdentifier, androidIdentifier) => {
    const config = await loadConfig(value);
    expect(config.version).toBe("0.7.0");
    expect(config.ios?.bundleIdentifier).toBe(iosIdentifier);
    expect(config.android?.package).toBe(androidIdentifier);
    // The fork's surviving screens are Connections and SettingsAppearance: no hosted
    // thread links, no Clerk app links or web credentials. The custom scheme remains.
    expect(config.ios?.associatedDomains ?? []).toEqual([]);
    expect(config.android?.intentFilters ?? []).toEqual([]);
    expect(config.scheme).toBe("appshare");
  },
);
