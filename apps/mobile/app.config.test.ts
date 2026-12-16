import * as NodeChildProcess from "node:child_process";
import * as NodeCrypto from "node:crypto";
import * as NodeFSP from "node:fs/promises";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as NodeVM from "node:vm";
import type { ExpoConfig } from "expo/config";
import {
  AndroidConfig,
  compileModsAsync,
  IOSConfig,
  withAndroidManifest,
  withInfoPlist,
  withPlugins,
} from "expo/config-plugins";
import { afterEach, expect, it, vi } from "vite-plus/test";

const require = NodeModule.createRequire(import.meta.url);
const plist = NodeModule.createRequire(require.resolve("expo/config-plugins"))(
  "@expo/plist",
).default;

// Keep config parsing independent of local env files and build credentials.
vi.mock("../../scripts/lib/public-config.ts", () => ({
  loadRepoEnv: () => ({
    APP_VARIANT: process.env.APP_VARIANT,
    APPSHARE_HOME_PAIRING: process.env.APPSHARE_HOME_PAIRING,
    T3CODE_IOS_PERSONAL_TEAM: process.env.T3CODE_IOS_PERSONAL_TEAM,
    T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID: process.env.T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID,
  }),
}));

afterEach(() => {
  vi.unstubAllEnvs();
});

async function loadConfig(variant: string | undefined) {
  vi.resetModules();
  vi.stubEnv("APP_VARIANT", variant);
  return (await import("./app.config.ts")).default;
}

it("loads the Uniwind stylesheet before installing appearance in the release app", () => {
  // Lazy dev graphs inject the CSS entry automatically. Release relies on App's side-effect import.
  const app = require.resolve("./src/App.tsx");
  const fromApp = NodeModule.createRequire(app);
  const requireReactNative = NodeModule.createRequire(require.resolve("react-native/package.json"));
  const { code } = require("@babel/core").transformFileSync(app, {
    configFile: require.resolve("./babel.config.js"),
    envName: "production",
    caller: {
      name: "metro",
      platform: process.env.T3_MOBILE_TEST_PLATFORM ?? "ios",
      isDev: false,
      isServer: false,
    },
  });
  const startup: string[] = [];
  NodeVM.runInNewContext(code, {
    exports: {},
    require(id: string) {
      if (id === "../global.css") startup.push(fromApp.resolve(id));
      if (id.startsWith("@babel/runtime/")) return requireReactNative(id);
      if (id === "expo") return { requireNativeView: () => null };
      if (id === "./features/settings/appearance/AppearancePreferencesProvider") {
        return { installAppearanceRuntime: () => startup.push("appearance") };
      }
      return {};
    },
  });
  expect(startup).toEqual([require.resolve("./global.css"), "appearance"]);
});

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
    const plugin = "./plugins/withAppShareHomeAndroid.cjs";
    expect(config.plugins).toContainEqual([plugin, { enabled: false }]);
    expect(config.ios?.infoPlist?.AppShareHomePairingEnabled).toBeUndefined();
    vi.stubEnv("APPSHARE_HOME_PAIRING", "1");
    const acceptance = await loadConfig(value);
    expect(acceptance.plugins).toContainEqual([plugin, { enabled: true }]);
    expect(acceptance.android?.package).toBe("dev.appshare.android.debug");
    expect(acceptance.ios?.infoPlist).toMatchObject({
      AppShareHomePairingEnabled: true,
      AppSharePairingEnabled: true,
      AppShareMirrorLiveEnabled: true,
    });
    for (const other of ["development", "preview"]) {
      const disabled = await loadConfig(other);
      expect(disabled.plugins).toContainEqual([plugin, { enabled: false }]);
      expect(disabled.android?.package).not.toBe("dev.appshare.android.debug");
      expect(disabled.ios?.infoPlist?.AppShareHomePairingEnabled).toBeUndefined();
    }
    vi.stubEnv("T3CODE_IOS_PERSONAL_TEAM", "1");
    vi.stubEnv("T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID", "dev.example.personal");
    const personal = await loadConfig(value);
    expect(personal.plugins).toContainEqual([plugin, { enabled: false }]);
    expect(personal.ios?.infoPlist?.AppShareHomePairingEnabled).toBeUndefined();
    expect(personal.ios?.infoPlist?.AppShareMirrorLiveEnabled).toBeUndefined();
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
    const camera = config.plugins?.find(
      (entry) => Array.isArray(entry) && entry[0] === "expo-camera",
    );
    if (!Array.isArray(camera)) throw new Error("Missing camera configuration");
    const patched = withPlugins({ ...config, plugins: [], _internal: { projectRoot } }, [
      [require.resolve("expo-camera/app.plugin"), camera[1]],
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
    expect(Release.AppSharePairingEnabled).toBe(true);
    expect(Release.AppShareMirrorLiveEnabled).toBe(true);
    expect(Release.NSCameraUsageDescription).toContain("scan pairing QR codes");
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

it("localizes every system prompt in the catalog languages for both variants", async () => {
  const keys = [
    "NSCameraUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSLocalNetworkUsageDescription",
    "NSPhotoLibraryAddUsageDescription",
  ];
  const { locales: catalogLanguages } = JSON.parse(
    await NodeFSP.readFile(require.resolve("./gt.config.json"), "utf8"),
  ) as { locales: string[] };

  for (const variant of ["production", "development"]) {
    const config = await loadConfig(variant);
    const locales = config.locales ?? {};
    // One native translation per gt catalog language, and no native language the app cannot show.
    expect(Object.keys(locales).sort()).toEqual([...catalogLanguages].sort());

    const projectRoot = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-locales-"));
    try {
      NodeChildProcess.execFileSync("tar", [
        "-xf",
        require.resolve("expo/template.tgz"),
        "--strip-components=1",
        "-C",
        projectRoot,
        "package/ios",
        "package/android",
      ]);
      // The locales plugin resolves the config's file paths against the project root.
      await NodeFSP.cp(
        NodePath.dirname(require.resolve("./locales/es.json")),
        NodePath.join(projectRoot, "locales"),
        { recursive: true },
      );
      const patched = withPlugins({ ...config, plugins: [], _internal: { projectRoot } }, [
        IOSConfig.Locales.withLocales,
        AndroidConfig.Locales.withLocales,
      ]);
      await compileModsAsync(patched, { projectRoot, platforms: ["ios", "android"] });

      for (const language of Object.keys(locales)) {
        const translation = JSON.parse(
          await NodeFSP.readFile(require.resolve(`./locales/${language}.json`), "utf8"),
        ) as { ios?: Record<string, string> };
        // The file carries iOS keys only: top-level keys would also land in Android strings.xml.
        expect(Object.keys(translation)).toEqual(["ios"]);
        expect(Object.keys(translation.ios ?? {}).sort()).toEqual([...keys].sort());

        const strings = await NodeFSP.readFile(
          NodePath.join(
            projectRoot,
            "ios/HelloWorld/Supporting",
            `${language}.lproj`,
            "InfoPlist.strings",
          ),
          "utf8",
        );
        for (const key of keys) {
          expect(strings).toContain(`"${key}" = "${translation.ios?.[key] ?? ""}";`);
        }
      }

      // English lives in Info.plist itself, and a phone language without a catalog falls back to it.
      for (const language of ["en", "it"]) {
        await expect(
          NodeFSP.access(NodePath.join(projectRoot, "ios/HelloWorld/Supporting", `${language}.lproj`)),
        ).rejects.toThrow();
      }
    } finally {
      await NodeFSP.rm(projectRoot, { recursive: true, force: true });
    }
  }
});

it("omits native Observe before Android autolinking unless EAS has a project ID", async () => {
  const config = await loadConfig("production");
  const plugin = "./plugins/withAndroidObserve.cjs";
  expect(config.plugins).toContain(plugin);
  const projectRoot = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-observe-"));
  try {
    NodeChildProcess.execFileSync("tar", [
      "-xf",
      require.resolve("expo/template.tgz"),
      "--strip-components=1",
      "-C",
      projectRoot,
      "package/android",
    ]);
    const settings = NodePath.join(projectRoot, "android/settings.gradle");
    const original = await NodeFSP.readFile(settings, "utf8");
    for (const [extra, configured] of [
      [config.extra, false],
      [{ eas: { projectId: "invalid" } }, false],
      [{ eas: { projectId: NodeCrypto.randomUUID() } }, true],
    ] as const) {
      const patched = withPlugins({ ...config, extra, plugins: [], _internal: { projectRoot } }, [
        require.resolve(plugin),
      ]);
      await compileModsAsync(patched, { projectRoot, platforms: ["android"] });
      const contents = await NodeFSP.readFile(settings, "utf8");
      if (configured) {
        expect(contents).toBe(original);
      } else {
        expect(contents).toMatch(
          /expoAutolinking\.exclude = .*"expo-observe"\]\nexpoAutolinking\.useExpoModules\(\)/,
        );
      }
    }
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

it("refuses pairing links on the exact first-party alias set", async () => {
  const refusalPlugin = "./plugins/withAppSharePairingLinkRefusal.cjs";
  const productionDevClientPlugin = "./plugins/withAndroidProductionDevClientScheme.cjs";

  // A third-party plugin may register a scheme that merely looks like ours; prebuild must
  // still succeed, because ownership is not guessed from a name.
  const withExtraScheme =
    (scheme: string) =>
    (config: ExpoConfig): ExpoConfig => {
      config = withInfoPlist(config, (next) => {
        next.modResults = IOSConfig.Scheme.appendScheme(scheme, next.modResults);
        return next;
      });
      return withAndroidManifest(config, (next) => {
        next.modResults = AndroidConfig.Scheme.appendScheme(scheme, next.modResults);
        return next;
      });
    };

  const prebuild = async (config: ExpoConfig, extra?: (config: ExpoConfig) => ExpoConfig) => {
    const configured = (config.plugins ?? []).filter(
      (entry): entry is string => entry === productionDevClientPlugin || entry === refusalPlugin,
    );
    const projectRoot = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-alias-"));
    try {
      NodeChildProcess.execFileSync("tar", [
        "-xf",
        require.resolve("expo/template.tgz"),
        "--strip-components=1",
        "-C",
        projectRoot,
        "package/ios",
        "package/android",
      ]);
      // Same registration order as app.config.ts: configured plugins, expo-dev-client as an
      // auto plugin, then the built-in scheme plugins. Mods run in reverse.
      const patched = withPlugins({ ...config, plugins: [], _internal: { projectRoot } }, [
        ...configured.map((entry) => require.resolve(entry)),
        ...(extra ? [extra] : []),
        require.resolve("expo-dev-client/app.plugin"),
        IOSConfig.Scheme.withScheme,
        AndroidConfig.Scheme.withScheme,
      ]);
      await compileModsAsync(patched, { projectRoot, platforms: ["ios", "android"] });
      const read = (...segments: string[]) =>
        NodeFSP.readFile(NodePath.join(projectRoot, ...segments), "utf8");
      return {
        appDelegate: await read("ios/HelloWorld/AppDelegate.swift"),
        mainActivity: await read("android/app/src/main/java/com/helloworld/MainActivity.kt"),
        infoPlist: plist.parse(await read("ios/HelloWorld/Info.plist")),
        manifest: await AndroidConfig.Manifest.readAndroidManifestAsync(
          NodePath.join(projectRoot, "android/app/src/main/AndroidManifest.xml"),
        ),
      };
    } finally {
      await NodeFSP.rm(projectRoot, { recursive: true, force: true });
    }
  };

  for (const [variant, scheme, bundleIdentifier, registeredAndroid] of [
    ["production", "appshare", "dev.appshare.ipad", ["appshare"]],
    [
      "preview",
      "appshare-preview",
      "dev.appshare.ipad.preview",
      ["appshare-preview", "exp+appshare"],
    ],
    ["development", "appshare-dev", "dev.appshare.ipad.dev", ["appshare-dev", "exp+appshare"]],
  ] as const) {
    const expectedIos = [scheme, bundleIdentifier, "exp+appshare"].sort();
    const expectedAndroid = [scheme, "exp+appshare"].sort();
    const generated = await prebuild(await loadConfig(variant));
    const literal = (values: string[]) => values.map((value) => JSON.stringify(value)).join(", ");
    expect(generated.appDelegate).toContain(`Set<String> = [${literal(expectedIos)}]`);
    expect(generated.mainActivity).toContain(
      `appSharePairingSchemes = setOf(${literal(expectedAndroid)})`,
    );
    // The final registered lists, not a mid-chain snapshot: iOS keeps the variant scheme, the
    // bundle id and the Expo dev alias; production Android keeps only appshare after removal.
    expect([...new Set(IOSConfig.Scheme.getSchemesFromPlist(generated.infoPlist))].sort()).toEqual(
      expectedIos,
    );
    expect(AndroidConfig.Scheme.getSchemesFromManifest(generated.manifest)).toEqual(
      registeredAndroid,
    );
    // The guard stays on exact hosts only, so unrelated schemes and non-pairing routes pass.
    expect(generated.appDelegate).toContain('return host == "network-pair" || host == "pair"');
    expect(generated.mainActivity).toContain('(host == "network-pair" || host == "pair")');
  }

  // Unrelated and merely similar third-party registrations are not ours to reject.
  for (const thirdParty of ["com.third.party.example", "com.vendor.appshare.callback"]) {
    const generated = await prebuild(await loadConfig("production"), withExtraScheme(thirdParty));
    expect(IOSConfig.Scheme.getSchemesFromPlist(generated.infoPlist)).toContain(thirdParty);
    expect(AndroidConfig.Scheme.getSchemesFromManifest(generated.manifest)).toContain(thirdParty);
  }

  // ios.scheme / android.scheme are config inputs we own, and the built-in scheme plugin
  // registers them, so they must be refused aliases too.
  const production = await loadConfig("production");
  await expect(
    prebuild({
      ...production,
      ios: { ...production.ios, scheme: ["appshare", "dev.appshare.ipad"] },
      android: { ...production.android, scheme: "appshare" },
    }),
  ).resolves.toBeDefined();
  await expect(
    prebuild({ ...production, ios: { ...production.ios, scheme: "appshare-beta" } }),
  ).rejects.toThrow("configured ios scheme appshare-beta is not a refused pairing alias");
  await expect(
    prebuild({ ...production, android: { ...production.android, scheme: "appshare-preview" } }),
  ).rejects.toThrow("configured android scheme appshare-preview is not a refused pairing alias");

  // The bundle alias is normalized because the generated predicate lowercases url.scheme.
  const { pairingLinkAliases } = require("./plugins/withAppSharePairingLinkRefusal.cjs");
  expect(
    pairingLinkAliases(
      { ...production, ios: { ...production.ios, bundleIdentifier: "Com.Example.AppShare" } },
      "ios",
    ),
  ).toContain("com.example.appshare");
  expect(() => pairingLinkAliases({ ...production, slug: "renamed" }, "android")).toThrow("pinned");
  expect(() => pairingLinkAliases({ ...production, scheme: "appshare-other" }, "android")).toThrow(
    "expected a configured AppShare URL scheme",
  );
});

it("local dev scripts pick the development variant while release scripts keep production", async () => {
  const scripts = JSON.parse(await NodeFSP.readFile(require.resolve("./package.json"), "utf8"))
    .scripts as Record<string, string>;
  // A plain local launch is development: production identity in a debug run hides
  // variant bugs and forces the release fingerprint policy on every dev press.
  for (const name of ["dev", "start", "android", "ios"]) {
    expect(scripts[name]).toContain("APP_VARIANT=development");
  }
  // The explicit release entry points still take the production identity.
  for (const name of ["start:prod", "android:prod", "ios:prod", "ios:release", "showcase"]) {
    expect(scripts[name]).toContain("APP_VARIANT=production");
  }
});

it("delivers the variant to both phases of every native entrypoint", async () => {
  const scripts = JSON.parse(await NodeFSP.readFile(require.resolve("./package.json"), "utf8"))
    .scripts as Record<string, string>;
  const entrypoints = [
    "android",
    "android:dev",
    "android:preview",
    "android:prod",
    "ios",
    "ios:dev",
    "ios:preview",
    "ios:prod",
    "ios:release",
  ];
  const scratch = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-scripts-"));
  try {
    // A stub expo records what each phase actually receives, so the test proves
    // delivery instead of matching the script text.
    const stub = NodePath.join(scratch, "expo");
    await NodeFSP.writeFile(
      stub,
      '#!/bin/sh\nprintf "%s|%s|%s\\n" "$APP_VARIANT" "${REACT_NATIVE_PACKAGER_HOSTNAME:-}" "$*" >> "$APPSHARE_SCRIPT_LOG"\n',
    );
    await NodeFSP.chmod(stub, 0o755);
    for (const name of entrypoints) {
      const script = scripts[name];
      if (script === undefined)
        throw new Error(`missing ${name} script in apps/mobile/package.json`);
      const variant = script.includes("APP_VARIANT=production")
        ? "production"
        : script.includes("APP_VARIANT=preview")
          ? "preview"
          : "development";
      const log = NodePath.join(scratch, `${name.replaceAll(":", "-")}.log`);
      NodeChildProcess.execFileSync("/bin/sh", ["-c", script], {
        cwd: scratch,
        env: {
          ...process.env,
          PATH: `${scratch}:${process.env.PATH}`,
          APPSHARE_SCRIPT_LOG: log,
          APP_VARIANT: "",
        },
        stdio: "pipe",
      });
      const phases = (await NodeFSP.readFile(log, "utf8")).trim().split("\n");
      expect(phases).toHaveLength(2);
      for (const phase of phases) expect(phase.split("|")[0]).toBe(variant);
      if (name === "android:dev") {
        const [firstPhase, secondPhase] = phases;
        if (firstPhase === undefined || secondPhase === undefined) {
          throw new Error("android:dev must run both expo phases");
        }
        expect(firstPhase.split("|")[1]).toBe("");
        expect(secondPhase.split("|")[1]).toBe("localhost");
      }
    }
  } finally {
    await NodeFSP.rm(scratch, { recursive: true, force: true });
  }
});
