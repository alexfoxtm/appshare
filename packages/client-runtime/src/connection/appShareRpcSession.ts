import { WS_METHODS, type ServerConfig } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Stream from "effect/Stream";

import * as AppShare from "./appshare.ts";
import {
  ConnectionBlockedError,
  ConnectionTransientError,
  type ConnectionAttemptError,
  type PreparedConnection,
} from "./model.ts";
import type { WsRpcProtocolClient } from "../rpc/protocol.ts";
import * as RpcSession from "../rpc/session.ts";

/**
 * The fork's RPC session. It keeps the `RpcSession` boundary the registry and
 * supervisor consume, but every request goes over AppShare's native TLS session
 * instead of an Effect WebSocket. There is no `Socket.WebSocketConstructor` in
 * this path, and no loopback URL.
 */

const mapError = (error: AppShare.AppShareError): ConnectionAttemptError =>
  error.code === "bridge-unavailable"
    ? new ConnectionBlockedError({
        reason: "configuration",
        detail: error.detail,
        hop: "device",
      })
    : new ConnectionTransientError({
        reason: "transport",
        detail: error.detail,
        hop: "device",
      });

export const make = Effect.gen(function* () {
  const sessions = yield* AppShare.AppShareSession;

  const connect = Effect.fn("AppShareRpcSession.connect")(function* (
    connection: PreparedConnection,
  ) {
    const details = connection.appShare;
    if (details === undefined) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        detail: "This Mac has no AppShare session. Pair it again.",
        hop: "device",
      });
    }
    const handle = yield* sessions.open(details).pipe(Effect.mapError(mapError));
    const call = (method: string, payload?: unknown) =>
      handle.request(method, payload).pipe(Effect.mapError(mapError));

    // Every client method is one AppShare request. Streams are reached through
    // `subscribeServerConfig`, which has its own subscription below.
    const client = new Proxy({} as WsRpcProtocolClient, {
      get: (_target, property) => {
        if (typeof property !== "string" || property === "then") return undefined;
        return (payload?: unknown) => call(property, payload);
      },
    });

    const session = {
      client,
      initialConfig: call(WS_METHODS.serverGetConfig, {}) as unknown as Effect.Effect<
        ServerConfig,
        ConnectionAttemptError
      >,
      subscribeServerConfig: (
        input?: Parameters<RpcSession.RpcSession["subscribeServerConfig"]>[0],
      ) =>
        handle.subscribe(WS_METHODS.subscribeServerConfig, input ?? {}).pipe(
          Stream.mapError(mapError),
        ) as unknown as ReturnType<RpcSession.RpcSession["subscribeServerConfig"]>,
      ready: Effect.void,
      probe: call(WS_METHODS.serverProbe, {}).pipe(Effect.asVoid),
      inboundFrames: handle.inboundFrames,
      awaitingReply: handle.awaitingReply,
      closed: handle.closed.pipe(Effect.mapError(mapError)),
    };
    return session as RpcSession.RpcSession;
  });

  return RpcSession.RpcSessionFactory.of({ connect });
});

export const layer = Layer.effect(RpcSession.RpcSessionFactory, make);
