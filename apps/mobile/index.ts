// Must stay first: the render counter wraps the DevTools hook before any React commit.
import "./src/features/development/render-counter-entry";
// Crash reporting loads preferences, which can load GT and capture Hermes's Intl constructors.
import "./src/i18n/intl-polyfills";
import "./src/features/files/text-decoder-polyfill";
// Record errors thrown while the rest of the app loads.
import "./src/features/observability/observe";
import { createAppLoader, LaunchRoot } from "./src/launch";
import { registerRootComponent } from "expo";
import { createElement, type ComponentType } from "react";
import { LogBox } from "react-native";

if (process.env.EXPO_PUBLIC_SHOWCASE === "1") {
  LogBox.ignoreAllLogs();
}

function loadApp(): ComponentType {
  require("react-native-gesture-handler");
  const { featureFlags } = require("react-native-screens") as typeof import("react-native-screens");
  // Enables iOS FormSheet sizing for nested native stacks in non-fitToContents sheets.
  featureFlags.experiment.synchronousScreenUpdatesEnabled = true;
  return (require("./src/App") as typeof import("./src/App")).default;
}

// Startup mounts registries while it evaluates, so the guarded loader imports it lazily: a
// failure must reach LaunchRoot, which owns presenting it, instead of escaping before it mounts.
function loadStartup(): Promise<void> {
  return import("./src/startup").then(({ waitForEarlyStartup }) => waitForEarlyStartup());
}

function resetStartup(): void {
  void import("./src/startup").then(
    ({ resetEarlyStartup }) => resetEarlyStartup(),
    () => {
      // Startup failed to evaluate; reloading the runtime is the only recovery left.
    },
  );
}

const appLoader = createAppLoader(() => loadStartup().then(loadApp));

// Warm the app module while the splash is up; LaunchRoot owns presenting a failure.
void appLoader.load().catch(() => {});

function AppLaunchRoot() {
  return createElement(LaunchRoot, { loader: appLoader, onRetry: resetStartup });
}

registerRootComponent(AppLaunchRoot);
