import type { AppShareConnection } from "@t3tools/client-runtime/connection";
import { NativeModules } from "react-native";

import { parseSavedMacs, type SavedMac } from "./savedMacs";

/** The saved Macs now; empty when the native module or call is absent. */
export function readSavedMacs(): SavedMac[] {
  const native = (
    NativeModules as Record<string, AppShareConnection.AppShareNativeModule | undefined>
  ).AppShareNetwork;
  try {
    return parseSavedMacs(native?.getMacs?.());
  } catch {
    return [];
  }
}
