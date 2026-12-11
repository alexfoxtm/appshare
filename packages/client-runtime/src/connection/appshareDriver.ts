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
import * as RpcSession from "../rpc/session.ts";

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

function mapAppShareError(error: AppShare.AppShareError): ConnectionAttemptError {
  if (error.code === "bridge-unavailable") {
    return new ConnectionBlockedError({
      reason: "configuration",
      detail: error.detail,
      hop: "device",
    });
  }
  if (
    error.code === "not-found" ||
    error.code === "offline" ||
    error.code === "peer-offline"
  ) {
    return new ConnectionTransientError({
      reason: "endpoint-unavailable",
      ...translatableDetail(msg`The Mac is not reachable through AppShare Network.`),
      hop: "device",
    });
  }  return new ConnectionTransientError({
    reason: "transport",
    detail: error.detail,
    hop: "device",
  });
}

export const make = Effect.gen(function* () {
  const appShare = yield* AppShare.AppShareNetwork;
  const sessions = yield* RpcSession.RpcSessionFactory;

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
      });
    }
    const bridge = yield* appShare.dial(identity.peer).pipe(Effect.mapError(mapAppShareError));
    yield* Effect.addFinalizer(() =>
      appShare.close(bridge.handle).pipe(Effect.catch(() => Effect.void)),
    );
    const prepared: PreparedConnection = {
      environmentId: target.environmentId,
      label: target.label,
      httpBaseUrl: `https://${identity.peer}`,
      socketUrl: `appshare://${identity.peer}`,
      httpAuthorization: null,
      target,
      appShare: {
        peer: identity.peer,
        port: bridge.port,
        handle: bridge.handle,
        proof: bridge.token,
        appId: identity.appId,
        macKey: identity.macKey,
      },
    };
    yield* reportProgress({ stage: "opening", prepared });
    const session = yield* sessions.connect(prepared);
    yield* reportProgress({ stage: "synchronizing", prepared, session });
    yield* session.ready;
    return {
      prepared,
      session,
      refusedRouteIds: [],
    } satisfies ConnectionDriver.EnvironmentConnectionLease;
  });

  const preflight = (
    entry: ConnectionCatalogEntry,
    _route: ConnectionRoute,
  ): Effect.Effect<ConnectionDriver.RoutePreflight> => {
    const identity = appShareIdentityForEntry(entry);
    if (identity === null) return Effect.succeed("unchecked");
    return appShare.status().pipe(
      Effect.map((status): ConnectionDriver.RoutePreflight =>
        status.peers.some((candidate) => candidate.id === identity.peer && candidate.online)
          ? "ready"
          : "silent",
      ),
      Effect.catch(() => Effect.succeed("unchecked")),
    );
  };

  const checkHost = (_prepared: PreparedConnection): Effect.Effect<ConnectionDriver.RouteCheck> =>
    Effect.succeed("unchecked");

  return ConnectionDriver.ConnectionDriver.of({ connect, preflight, checkHost });
});

export const layer = Layer.effect(ConnectionDriver.ConnectionDriver, make);
