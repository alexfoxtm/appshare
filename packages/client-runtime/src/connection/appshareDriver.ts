import { msg } from "gt-i18n";
import { translatableDetail } from "../errors/translatable.ts";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";

import * as AppShare from "./appshare.ts";
import type { ConnectionCatalogEntry, ConnectionRoute } from "./catalog.ts";
import * as ConnectionDriver from "./driver.ts";
import {
  ConnectionBlockedError,
  ConnectionTransientError,
  type ConnectionAttemptError,
  type PreparedConnection,
} from "./model.ts";
import { connectionRoutes } from "./routes.ts";

export interface AppShareSavedIdentity {
  readonly peer: string;
  readonly appId: string;
  readonly macKey: string;
}

/**
 * The stable Mac id and paired identity saved by AppShare pairing. They are
 * never derived from a hostname: an address can move, and a name is not an
 * authorization.
 */
export function appShareIdentityForEntry(
  entry: ConnectionCatalogEntry,
): AppShareSavedIdentity | null {
  for (const route of connectionRoutes(entry)) {
    const profile = Option.getOrNull(route.profile);
    if (profile?._tag === "BearerConnectionProfile" && profile.appShare !== undefined) {
      return profile.appShare;
    }
  }
  return null;
}

/** How the catalog's saved identity compares with the native saved Mac record. */
export type AppShareScanRecordMatch = "matched" | "missing" | "mismatch";

// Home-only Macs have no Network peer. Only a pairing producer's node ID can match.
const APPSHARE_PEER = /^[0-9A-Za-z_-]{1,128}$/;

/**
 * Classifies the catalog entry against the native saved Mac records. The peer
 * must be saved, and its Mac id must be the one the pairing pin produced; a
 * label alone is never an authorization. This reads no key material.
 */
export function scanRecordMatches(
  entry: ConnectionCatalogEntry,
  macs: ReadonlyArray<AppShare.AppShareMacRecord>,
): AppShareScanRecordMatch {
  const identity = appShareIdentityForEntry(entry);
  if (identity === null || !APPSHARE_PEER.test(identity.peer)) return "missing";
  const record = macs.find((candidate) => candidate.peer === identity.peer);
  if (record === undefined) return "missing";
  return record.macId === identity.appId ? "matched" : "mismatch";
}

export function mapAppShareError(error: AppShare.AppShareError): ConnectionAttemptError {
  if (error.code === "not-allowed") {
    return new ConnectionBlockedError({
      reason: "unsupported",
      ...translatableDetail(msg`This Mac's AppShare version does not serve T3 Code sessions yet.`),
      hop: "device",
      userActionRequired: true,
    });
  }
  if (error.code === "bridge-unavailable") {
    return new ConnectionBlockedError({
      reason: "configuration",
      ...translatableDetail(msg`AppShare is not available on this device.`),
      hop: "device",
      userActionRequired: true,
    });
  }
  if (error.code === "not-found" || error.code === "offline" || error.code === "peer-offline") {
    return new ConnectionTransientError({
      reason: "endpoint-unavailable",
      ...translatableDetail(msg`The Mac is not reachable through AppShare Network.`),
      hop: "device",
    });
  }
  return new ConnectionTransientError({
    reason: "transport",
    detail: error.detail,
    hop: "device",
  });
}

export const make = Effect.gen(function* () {
  const appShare = yield* AppShare.AppShareNetwork;

  const connect = Effect.fn("ConnectionDriver.connect")(function* (
    entry: ConnectionCatalogEntry,
    reportProgress: (progress: ConnectionDriver.ConnectionDriverProgress) => Effect.Effect<void>,
  ) {
    const target = entry.target;
    yield* Effect.annotateCurrentSpan({
      "connection.environment.id": target.environmentId,
      "connection.target.kind": target._tag,
      "connection.seam": "appshare",
    });
    yield* reportProgress({ stage: "preparing" });
    const identity = appShareIdentityForEntry(entry);
    if (identity === null) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        ...translatableDetail(msg`This saved Mac has no AppShare peer id. Pair it again.`),
        hop: "device",
        userActionRequired: true,
      });
    }
    const macs = yield* appShare.macs().pipe(
      Effect.mapError(
        () =>
          new ConnectionBlockedError({
            reason: "configuration",
            ...translatableDetail(
              msg`AppShare could not read this Mac's saved pairing. Pair it again.`,
            ),
            hop: "device",
            userActionRequired: true,
          }),
      ),
    );
    const match = scanRecordMatches(entry, macs);
    if (match === "missing") {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        ...translatableDetail(
          msg`This Mac is not saved in AppShare on this device. Pair it again.`,
        ),
        hop: "device",
        userActionRequired: true,
      });
    }
    if (match === "mismatch") {
      return yield* new ConnectionBlockedError({
        reason: "identity",
        ...translatableDetail(
          msg`This saved Mac does not match the Mac's AppShare identity. Pair it again.`,
        ),
        hop: "device",
        userActionRequired: true,
      });
    }
    // The 0.7 host profile serves AppShare pairing and Home Mirror, but no T3
    // Code RPC session. Fail closed instead of dialing, opening a link or
    // deriving readiness from engine status.
    return yield* new ConnectionBlockedError({
      reason: "unsupported",
      ...translatableDetail(msg`This Mac's AppShare version does not serve T3 Code sessions yet.`),
      hop: "device",
      userActionRequired: true,
    });
  });

  const preflight = (
    _entry: ConnectionCatalogEntry,
    _route: ConnectionRoute,
  ): Effect.Effect<ConnectionDriver.RoutePreflight> => Effect.succeed("unchecked");

  const checkHost = (_prepared: PreparedConnection): Effect.Effect<ConnectionDriver.RouteCheck> =>
    Effect.succeed("unchecked");

  return ConnectionDriver.ConnectionDriver.of({ connect, preflight, checkHost });
});

export const layer = Layer.effect(ConnectionDriver.ConnectionDriver, make);
