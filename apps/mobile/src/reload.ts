import * as Updates from "expo-updates";
import { DevSettings } from "react-native";

import { isDevelopmentBuild } from "./dev-mode";

/**
 * Restarts the JS runtime. Retrying the failed `require` cannot recover: Metro caches a module
 * that threw while evaluating and rethrows that error for the same module id. Development builds
 * reload through React Native's dev settings; shipped builds reload through expo-updates, which is
 * only usable outside development mode and when updates are enabled.
 */
export async function reloadApp(): Promise<void> {
  if (isDevelopmentBuild()) {
    DevSettings.reload("The app failed to load");
    return;
  }
  await Updates.reloadAsync();
}
