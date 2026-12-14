import type { HomeDiscoverySnapshot } from "../../connection/homeDiscovery";
import type { Row } from "../../connection/homePairing";

/**
 * Honest saved-Mac reachability.
 *
 * A saved Mac is reachable only when its exact authenticated identity
 * (`macId`) has been seen. Identity is proven by the pairing handshake (or,
 * on the native seam, a recognition-tag match) — never by a Bonjour name, an
 * IP literal, or any other unauthenticated label. See `savedMacs.ts`
 * ("unauthenticated Bonjour labels cannot hide or merge a saved peer") and
 * `HomeDiscoverySection.tsx` ("only the pairing handshake proves identity").
 *
 * The existing JS discovery snapshot carries names only and no identity, so
 * deriving from it alone always yields "not seen". That is the honest
 * answer: no fake green dot from a matching name.
 */

/** Authenticated Mac identities seen on this network. Exactly `Row["macId"]`. */
export type SeenMacIdentities = ReadonlySet<string>;

const NO_SEEN: SeenMacIdentities = new Set();

/**
 * The seen identities behind a discovery snapshot plus any
 * identity-bearing source the caller already holds. Discovery names are
 * accepted as context but never consulted: they are unauthenticated and
 * cannot mark a saved Mac reachable, even when the strings are equal.
 */
export function deriveSeenMacIds(options: {
  readonly discovery: HomeDiscoverySnapshot | null;
  readonly authenticatedIds?: SeenMacIdentities | undefined;
}): SeenMacIdentities {
  void options.discovery;
  return options.authenticatedIds ?? NO_SEEN;
}

/**
 * Reachable when — and only when — the row's exact authenticated identity
 * is in the seen set. Name, address and revision play no part: a matching
 * name with a different `macId` (evil twin, renamed Mac, stale entry) stays
 * "Not seen".
 */
export function isSavedMacReachable(row: Pick<Row, "macId">, seen: SeenMacIdentities): boolean {
  return seen.has(row.macId);
}

export function countReachableSavedMacs(
  rows: readonly Pick<Row, "macId">[],
  seen: SeenMacIdentities,
): number {
  let count = 0;
  for (const row of rows) {
    if (isSavedMacReachable(row, seen)) count += 1;
  }
  return count;
}
