import * as NodeModule from "node:module";
import * as NodeURL from "node:url";
import { defineConfig, normalizePath } from "vite-plus";
import "vite-plus/test/config";

const reactTests = [
  "src/features/navigation/AndroidNavigationSurface.test.tsx",
  "src/features/navigation/useTopRouteName.test.ts",
  "index.test.tsx",
  "src/launch.test.tsx",
  "src/components/ui/EmptyState.test.tsx",
  "src/components/ui/ListSection.test.tsx",
  "src/components/ui/OverlayPortal.test.tsx",
  "src/components/ui/SliderRow.test.tsx",
  "src/components/ui/SliderRow.pin.test.tsx",
  "src/features/mirror/MirrorChromeSurface.test.tsx",
  "src/features/mirror/MirrorCommandStrip.test.tsx",
  "src/features/mirror/MirrorDisplayPopover.test.tsx",
  "src/features/mirror/MirrorStagePermissions.test.tsx",
  "src/features/mirror/MirrorUpdate.test.tsx",
  "src/features/mirror/MirrorStageControls.test.tsx",
  "src/features/mirror/MirrorInstalledApps.test.tsx",
  "src/features/mirror/MirrorWindowChooser.test.tsx",
  "src/features/mirror/useMirrorPosture.test.tsx",
  "src/features/mirror/MirrorWindowList.test.tsx",
  "src/features/mirror/useMirrorKeyboard.mounted.test.tsx",
  "src/features/mirror/useMirrorKeyboard.test.tsx",
  "src/features/mirror/useStartingWait.test.tsx",
  "src/features/connection/ConnectionEnvironmentRow.test.tsx",
  "src/features/connection/ConnectionScrollView.test.tsx",
  "src/features/connection/ConnectionDiagnosisDetails.test.tsx",
  "src/features/connection/HomeDiscoverySection.test.tsx",
  "src/features/connection/EnvironmentConnectionNotice.test.tsx",
  "src/features/connection/PairEnvironmentSheet.test.tsx",
  "src/features/connection/PairEnvironmentSheet.pin.test.tsx",
  "src/features/connection/PairLinkIngress.test.tsx",
  "src/features/connection/PairingScanCard.test.tsx",
  "src/features/connection/SavedMacMirrorSection.test.tsx",
  "src/features/connection/SetupChecklistSection.test.tsx",
  "src/features/mirror/MirrorRailA11y.test.tsx",
  "src/features/mirror/MirrorRouteScreen.pin.test.tsx",
  "src/features/mirror/mirrorZoomAccess.test.tsx",
  "src/features/terminal/HomeTerminalRouteScreen.test.tsx",
  "src/features/terminal/NativeTerminalSurface.test.tsx",
  "src/features/files/FileTreeBrowser.test.tsx",
  "src/features/files/FilesRouteScreen.test.tsx",
  "src/features/layout/AdaptiveWorkspaceLayout.test.tsx",
  "src/features/layout/inspector-panes.test.tsx",
  "src/features/terminal/TerminalAccessory.test.tsx",
  "src/features/terminal/useTerminalExitNavigation.test.tsx",
  "src/components/ui/DuoRail.test.tsx",
  "src/components/ui/Menu.test.tsx",
  "src/components/ui/DuoEdgeRail.test.tsx",
  "src/components/ui/DuoEdgeRail.rects.test.tsx",
  "src/features/connection/ConnectionsDuoRail.test.tsx",
  "src/features/connection/ConnectionsRouteScreen.test.tsx",
  "src/features/connection/DeviceNavigation.test.tsx",
  "src/features/settings/components/SettingsScreen.test.tsx",
  "src/features/settings/components/SettingsScreen.pin.test.tsx",
  "src/features/settings/appshare-network/SettingsAppShareNetworkRouteScreen.railwidth.test.tsx",
  "src/features/settings/appearance/sections/ThemeAppearanceSection.test.tsx",
  "src/components/ui/Sheet.test.tsx",
  "src/components/ui/useBarInset.test.tsx",
];

const sourceRoot = `${normalizePath(NodeURL.fileURLToPath(new URL("./src", import.meta.url)))}/`;
const require = NodeModule.createRequire(import.meta.url);
const babel: {
  transformAsync: (
    code: string,
    options: Record<string, unknown>,
  ) => Promise<{ code?: string | null; map?: object | null } | null>;
} = require("@babel/core");
const babelConfig = require("./babel.config.js")({ cache: () => {} });
const testPlatform = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";

export default defineConfig({
  resolve: {
    // gt-react-native loads react-native; its testing entry does not, and renders English with no provider.
    alias: [{ find: /^gt-react-native$/, replacement: "gt-react-native/testing" }],
  },
  test: {
    hookTimeout: 60_000,
    testTimeout: 60_000,
    projects: [
      {
        extends: true,
        test: {
          name: "unit",
          include: ["**/*.test.{ts,tsx,mjs}"],
          exclude: ["**/node_modules/**", ...reactTests],
          setupFiles: [
            "../../packages/shared/src/testing/longTempDir.ts",
            "../../packages/shared/src/testing/providerEnv.ts",
            "../../packages/shared/src/testing/gitEnv.ts",
          ],
        },
      },
      {
        extends: true,
        plugins: [
          {
            name: `mobile-release-react-compiler-${testPlatform}`,
            enforce: "pre",
            async transform(code, id) {
              if (
                !normalizePath(id).startsWith(sourceRoot) ||
                !/\.tsx?$/.test(id) ||
                /\.test\.tsx?$/.test(id)
              ) {
                return;
              }
              const result = await babel.transformAsync(code, {
                ...babelConfig,
                presets: babelConfig.presets.map(([name, options]: [string, object]) => [
                  require.resolve(name),
                  // Vite runs in Node; inline Babel helpers instead of Metro runtime imports.
                  { ...options, enableBabelRuntime: false },
                ]),
                filename: id,
                babelrc: false,
                configFile: false,
                sourceMaps: true,
                caller: {
                  name: "metro",
                  bundler: "metro",
                  platform: testPlatform,
                  isDev: false,
                  isServer: false,
                  isNodeModule: false,
                  supportsStaticESM: true,
                  supportsReactCompiler: true,
                },
              });
              if (result?.code) return { code: result.code, map: result.map };
            },
          },
        ],
        test: {
          name: "react",
          include: reactTests,
          // Native components mock React Native and render through react-dom in these tests.
          environment: "jsdom",
          setupFiles: [
            "../../packages/shared/src/testing/providerEnv.ts",
            "../../packages/shared/src/testing/gitEnv.ts",
          ],
        },
      },
    ],
  },
});
