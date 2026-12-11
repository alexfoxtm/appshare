import * as NodeChildProcess from "node:child_process";
import * as NodeFSP from "node:fs/promises";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { AndroidConfig, compileModsAsync, IOSConfig, withPlugins } from "expo/config-plugins";
import { afterEach, expect, it, vi } from "vite-plus/test";

const require = NodeModule.createRequire(import.meta.url);
const plist = NodeModule.createRequire(require.resolve("expo/config-plugins"))(
  "@expo/plist",
).default;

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

it("generates separate Bonjour inputs for Debug and Release with the Expo dev launcher", async () => {
  const config = await loadConfig("production");
  const projectRoot = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-bonjour-"));
  try {
    NodeChildProcess.execFileSync("tar", [
      "-xf",
      require.resolve("expo/template.tgz"),
      "--strip-components=1",
      "-C",
      projectRoot,
      "package/ios",
    ]);
    const plugin = "./plugins/withIosBonjourBuildConfigurations.cjs";
    expect(config.plugins).toContain(plugin);
    const patched = withPlugins({ ...config, plugins: [], _internal: { projectRoot } }, [
      require.resolve(plugin),
      require.resolve("expo-dev-client/app.plugin"),
    ]);
    await compileModsAsync(patched, { projectRoot, platforms: ["ios"] });

    const project = IOSConfig.XcodeUtils.getPbxproj(projectRoot);
    const target = project.getTarget("com.apple.product-type.application").target;
    const configurations = IOSConfig.XcodeUtils.getBuildConfigurationsForListId(
      project,
      target.buildConfigurationList,
    );
    const plists = await Promise.all(
      configurations.map(async ([, { name, buildSettings }]) => [
        name,
        plist.parse(
          await NodeFSP.readFile(
            NodePath.join(projectRoot, "ios", buildSettings.INFOPLIST_FILE.replaceAll('"', "")),
            "utf8",
          ),
        ),
      ]),
    );
    const { Debug, Release } = Object.fromEntries(plists);
    expect(Debug.NSBonjourServices).toEqual(["_appshare._tcp", "_expo._tcp"]);
    expect(Release).toEqual({ ...Debug, NSBonjourServices: ["_appshare._tcp"] });
    expect(Release.NSLocalNetworkUsageDescription).toBe(
      "Allow AppShare to find and connect to your paired Mac on your local network.",
    );
    expect(target.buildPhases.map((phase: { comment: string }) => phase.comment)).not.toContain(
      "[Expo Dev Launcher] Strip Local Network Keys for Release",
    );
  } finally {
    await NodeFSP.rm(projectRoot, { recursive: true, force: true });
  }
});

it("keeps exp+appshare out of the production Android manifest only", async () => {
  const plugin = "./plugins/withAndroidProductionDevClientScheme.cjs";
  for (const [variant, expectedSchemes] of [
    ["production", ["appshare"]],
    ["development", ["appshare-dev", "exp+appshare"]],
  ] as const) {
    const config = await loadConfig(variant);
    const configuredPlugin = (config.plugins ?? []).find(
      (entry) => entry === plugin || (Array.isArray(entry) && entry[0] === plugin),
    );
    expect(Boolean(configuredPlugin)).toBe(variant === "production");

    const projectRoot = await NodeFSP.mkdtemp(
      NodePath.join(NodeOS.tmpdir(), "appshare-dev-client-scheme-"),
    );
    try {
      NodeChildProcess.execFileSync("tar", [
        "-xf",
        require.resolve("expo/template.tgz"),
        "--strip-components=1",
        "-C",
        projectRoot,
        "package/android",
      ]);
      // Prebuild registers configured plugins first, expo-dev-client as an auto plugin after
      // them and the built-in scheme plugin last; mods run in reverse registration order.
      const patched = withPlugins({ ...config, plugins: [], _internal: { projectRoot } }, [
        ...(configuredPlugin ? [require.resolve(plugin)] : []),
        require.resolve("expo-dev-client/app.plugin"),
        AndroidConfig.Scheme.withScheme,
      ]);
      await compileModsAsync(patched, { projectRoot, platforms: ["android"] });
      const manifest = await AndroidConfig.Manifest.readAndroidManifestAsync(
        NodePath.join(projectRoot, "android/app/src/main/AndroidManifest.xml"),
      );
      expect(AndroidConfig.Scheme.getSchemesFromManifest(manifest)).toEqual(expectedSchemes);
    } finally {
      await NodeFSP.rm(projectRoot, { recursive: true, force: true });
    }
  }
});
