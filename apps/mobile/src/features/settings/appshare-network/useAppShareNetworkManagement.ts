import { requireOptionalNativeModule } from "expo";
import { useMemo } from "react";

import {
  createAppShareNetworkManagement,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

/**
 * Resolve on each call so a build without the native network engine reports
 * unavailability without caching a stale module.
 */
export function useAppShareNetworkManagement() {
  return useMemo(
    () =>
      createAppShareNetworkManagement(
        () => requireOptionalNativeModule<AppShareNetworkNative>("AppShareNetwork") ?? undefined,
      ),
    [],
  );
}
