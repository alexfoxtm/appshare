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

/** The chooser deduplicates and invents missing labels. Neither is safe in a confirmation. */
export function readDisconnectName(macId: string, owner: string): string | null {
  try {
    const native =
      requireOptionalNativeModule<AppShareConnection.AppShareNativeModule>("AppShareNetwork");
    const raw = native?.getMacs?.();
    if (typeof raw !== "string") return null;
    const rows: unknown = JSON.parse(raw);
    if (!Array.isArray(rows)) return null;
    const records: { macId?: unknown; name?: unknown; peer?: unknown }[] = rows;
    const matches = records.filter((row) => row?.macId === macId);
    const name = matches.length === 1 ? matches[0]?.name : null;
    // Check before trimming so even leading or trailing control characters are rejected.
    if (typeof name !== "string" || name.length > 48 || /[^a-zA-Z ’']/.test(name)) return null;
    const label = name.trim();
    const words = label.split(" ");
    if (
      words.length > 5 ||
      !words.every((word) => /^(?:[A-Z]?[a-z]{1,12}|MacBook|iMac)(?:['’]s)?$/.test(word))
    ) {
      return null;
    }
    if (
      /password|passcode|passwd|passphrase|secret|token|bearer|credential|localhost|https?|ssh|apikey|auth|fingerprint|endpoint|diagnostic|\b[a-f]{6,}\b/i.test(
        label,
      )
    ) {
      return null;
    }
    if (
      /\b(?:id|peer|owner|pin|key|url|host|error|debug|saved mac|code|basic|session|login|pairing|port|address|unknown|failed|offline)\b/i.test(
        label,
      )
    ) {
      return null;
    }
    const lower = label.toLowerCase();
    const contains = (value: unknown) => {
      if (typeof value !== "string") return false;
      const id = value.trim().toLowerCase();
      return id.length > 0 && (id.length < 4 ? lower.split(" ").includes(id) : lower.includes(id));
    };
    if (contains(owner) || records.some((row) => contains(row?.macId) || contains(row?.peer))) {
      return null;
    }
    return label;
  } catch {
    return null;
  }
}
