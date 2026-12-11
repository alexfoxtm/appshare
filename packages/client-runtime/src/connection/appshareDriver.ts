import { msg } from "gt-i18n";
import { translatableDetail } from "../errors/translatable.ts";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";

import * as AppShare from "./appshare.ts";
import type { ConnectionCatalogEntry, ConnectionRoute } from "./catalog.ts";
import * as ConnectionDriver from "./driver.ts";
import {
  ConnectionBlockedError,
  ConnectionTransientError,
  type ConnectionAttemptError,
  type PreparedConnection,
} from "./model.ts";
import { connectionRoutes, routeHttpBaseUrl } from "./routes.ts";
import * as RpcSession from "../rpc/session.ts";

/**
 * The stable Mac id is the host the pairing link names. AppShare never treats
 * an address as a destination: the embedded node resolves this id to an
 * eligible online peer.
 */
export function appSharePeerForEntry(entry: ConnectionCatalogEntry): string | null {
  for (const route of connectionRoutes(entry)) {
    const httpBaseUrl = routeHttpBaseUrl(route);
    if (httpBaseUrl === null) continue;
    try {
      return new URL(httpBaseUrl).hostname;
    } catch {
      continue;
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
    const peer = appSharePeerForEntry(entry);
    if (peer === null) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        detail: msg`This saved Mac has no AppShare peer id. Pair it again.`,
        hop: "device",
      });
    }
    const bridge = yield* appShare.dial(peer).pipe(Effect.mapError(mapAppShareError));
    yield* Effect.addFinalizer(() =>
      appShare.close(bridge.handle).pipe(Effect.catch(() => Effect.void)),
    );
    const prepared: PreparedConnection = {
      environmentId: target.environmentId,
      label: target.label,
      httpBaseUrl: `http://127.0.0.1:${bridge.port}`,
      socketUrl: `ws://127.0.0.1:${bridge.port}/ws`,
      socketHeaders: {
        "x-appshare-handle": bridge.handle,
        "x-appshare-proof": bridge.token,
      },
      httpAuthorization: { _tag: "Bearer", token: bridge.token },
      target,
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
    const peer = appSharePeerForEntry(entry);
    if (peer === null) return Effect.succeed("unchecked");
    return appShare.status().pipe(
      Effect.map((status): ConnectionDriver.RoutePreflight =>
        status.peers.some((candidate) => candidate.id === peer && candidate.online)
          ? "ready"
          : "silent",
      ),
      Effect.catch(() => Effect.succeed("unchecked")),
    );
  };

  const checkHost = (_prepared: PreparedConnection): Effect.Effect<ConnectionDriver.RouteCheck> =>
    Effect.succeed("unchecked");

  return ConnectionDriver.of({ connect, preflight, checkHost });
});

export const layer = Layer.effect(ConnectionDriver.ConnectionDriver, make);
