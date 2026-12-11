import { EnvironmentId, WS_METHODS } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as Stream from "effect/Stream";
import * as Socket from "effect/socket/Socket";

import * as AppShare from "./appshare.ts";
import * as AppShareRpcSession from "./appShareRpcSession.ts";
import { PrimaryConnectionTarget, type PreparedConnection } from "./model.ts";
import * as RpcSession from "../rpc/session.ts";

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");

const TARGET = new PrimaryConnectionTarget({
  environmentId: ENVIRONMENT_ID,
  label: "Studio",
  httpBaseUrl: "https://mac-1-node",
  wsBaseUrl: "wss://mac-1-node",
});

const PREPARED: PreparedConnection = {
  environmentId: ENVIRONMENT_ID,
  label: "Studio",
  httpBaseUrl: "https://mac-1-node",
  socketUrl: "appshare://mac-1-node",
  httpAuthorization: null,
  target: TARGET,
  appShare: { peer: "mac-1-node", handle: "bridge-1", proof: "ab".repeat(32) },
};

describe("AppShare RPC session", () => {
  it.effect("opens the AppShare session and never constructs an upstream WebSocket", () => {
    const calls: Array<readonly [string, unknown]> = [];
    const opened: Array<AppShare.AppShareSessionDetails> = [];
    const layerSession = Layer.succeed(
      AppShare.AppShareSession,
      AppShare.AppShareSession.of({
        open: (details) => {
          opened.push(details);
          return Effect.succeed({
            sessionId: "session-1",
            request: (method, payload) => {
              calls.push([method, payload]);
              return Effect.succeed({});
            },
            subscribe: () => Stream.empty,
            inboundFrames: Effect.succeed(0),
            awaitingReply: Effect.succeed(false),
            closed: Effect.never,
            close: Effect.void,
          });
        },
      }),
    );
    return Effect.gen(function* () {
      const factory = yield* RpcSession.RpcSessionFactory.pipe(
        Effect.provide(AppShareRpcSession.layer),
        Effect.provide(layerSession),
      );
      const session = yield* factory.connect(PREPARED).pipe(Effect.scoped);
      expect(opened).toEqual([PREPARED.appShare]);
      yield* session.probe;
      expect(calls).toContainEqual([WS_METHODS.serverProbe, {}]);
      // Nothing in this context can build a WebSocket, so an upstream attempt would fail.
      expect(Option.isNone(yield* Effect.serviceOption(Socket.WebSocketConstructor))).toBe(true);
      const upstream = yield* RpcSession.layer({}).pipe(Layer.build, Effect.exit);
      expect(Exit.isFailure(upstream)).toBe(true);
    });
  });

  it.effect("reports a Mac with no AppShare bridge as configuration", () => {
    const layerSession = Layer.succeed(
      AppShare.AppShareSession,
      AppShare.AppShareSession.of({
        open: () => Effect.never,
      }),
    );
    return Effect.gen(function* () {
      const factory = yield* RpcSession.RpcSessionFactory.pipe(
        Effect.provide(AppShareRpcSession.layer),
        Effect.provide(layerSession),
      );
      const error = yield* factory
        .connect({ ...PREPARED, appShare: undefined })
        .pipe(Effect.scoped, Effect.flip);
      expect(error._tag).toBe("ConnectionBlockedError");
    });
  });
});
