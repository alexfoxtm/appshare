import type { AppShareConnection } from "@t3tools/client-runtime/connection";
import { requireOptionalNativeModule } from "expo";

import { parseSavedMacs, type SavedMac } from "./savedMacs";

/**
 * The saved Macs now, through the same optional Expo resolution the
 * connection runtime uses. Empty when the module or the call is absent.
 */
export function readSavedMacs(): SavedMac[] {
  const native =
    requireOptionalNativeModule<AppShareConnection.AppShareNativeModule>("AppShareNetwork");
  try {
    return parseSavedMacs(native?.getMacs?.());
  } catch {
    return [];
  }
}
