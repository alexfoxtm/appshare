import { useMemo } from "react";
import { NativeModules } from "react-native";

import {
  createAppShareNetworkManagement,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

/**
 * The AppShare Network module is optional: it is linked on Apple builds and
 * still unregistered on Android. Resolve it on every call so the page reports
 * what this build actually has instead of caching a stale answer.
 */
export function useAppShareNetworkManagement() {
  return useMemo(
    () =>
      createAppShareNetworkManagement(
        () =>
          (NativeModules as Record<string, AppShareNetworkNative | undefined>).AppShareNetwork,
      ),
    [],
  );
}
