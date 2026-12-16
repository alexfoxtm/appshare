import { requireOptionalNativeModule } from "expo";
import { useMemo } from "react";

import {
  createAppShareNetworkManagement,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

/**
 * The AppShare Network module is optional: it is linked on Apple builds and
 * still unregistered on Android. Resolve it through Expo's optional registry
 * on every call so the page reports what this build actually has instead of
 * caching a stale answer.
 */
export function useAppShareNetworkManagement() {
  return useMemo(
    () =>
      createAppShareNetworkManagement(() =>
        requireOptionalNativeModule<AppShareNetworkNative>("AppShareNetwork") ?? undefined,
      ),
    [],
  );
}
