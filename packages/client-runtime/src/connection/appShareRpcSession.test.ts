import { EnvironmentId, WS_METHODS } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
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
  appShare: {
    peer: "mac-1-node",
    port: 50123,
    handle: "bridge-1",
    proof: "ab".repeat(32),
    appId: "app-1",
    macKey: "key-1",
  },
};

describe("AppShare RPC session", () => {
  it.effect("opens through the native link and never constructs a WebSocket", () => {
    const opens: Array<string> = [];
    const requests: Array<string> = [];
    const subscriptions: Array<string> = [];
    let webSockets = 0;
    const link: AppShare.AppShareNativeSession = {
      open: async (request) => {
        opens.push(request);
        return JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 });
      },
      request: async (_session, request) => {
        requests.push(request);
        return JSON.stringify({ ok: true, reply: {} });
      },
      subscribe: (_session, request, listener) => {
        subscriptions.push(request);
        listener(JSON.stringify({ ok: true, reply: 1 }));
        return () => {};
      },
      close: async () => JSON.stringify({ ok: true }),
    };
    const layerWebSocket = Layer.succeed(Socket.WebSocketConstructor, (() => {
      webSockets += 1;
      throw new Error("the upstream WebSocket must not be constructed");
    }) as unknown as Socket.WebSocketConstructor["Service"]);
    return Effect.gen(function* () {
      const factory = yield* RpcSession.RpcSessionFactory.pipe(
        Effect.provide(
          Layer.merge(
            AppShareRpcSession.layer.pipe(
              Layer.provide(AppShare.layerFromNative({ engine: undefined, link })),
            ),
            layerWebSocket,
          ),
        ),
      );
      const session = yield* factory.connect(PREPARED).pipe(Effect.scoped);
      yield* session.probe;
      const attach = session.client[WS_METHODS.terminalAttach] as unknown as (
        input: unknown,
      ) => Stream.Stream<unknown>;
      const events = yield* Stream.runCollect(
        attach({ terminalId: "terminal-1" }).pipe(Stream.take(1)),
      );
      expect(Array.from(events)).toEqual([1]);
      expect(opens).toHaveLength(1);
      expect(requests).toHaveLength(1);
      expect(subscriptions).toHaveLength(1);
      expect(webSockets).toBe(0);
    });
  });

  it.effect("reports a Mac with no AppShare bridge as configuration", () => {
    const link: AppShare.AppShareNativeSession = {
      open: async () => JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const factory = yield* RpcSession.RpcSessionFactory.pipe(
        Effect.provide(
          AppShareRpcSession.layer.pipe(
            Layer.provide(AppShare.layerFromNative({ engine: undefined, link })),
          ),
        ),
      );
      const { appShare: _appShare, ...unpaired } = PREPARED;
      const error = yield* factory.connect(unpaired).pipe(Effect.scoped, Effect.flip);
      expect(error._tag).toBe("ConnectionBlockedError");
    });
  });

  it.effect("blocks a session for a different Mac identity", () => {
    const link: AppShare.AppShareNativeSession = {
      open: async () =>
        JSON.stringify({ ok: true, session: "s1", macKey: "other-key", port: 50123 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const factory = yield* RpcSession.RpcSessionFactory.pipe(
        Effect.provide(
          AppShareRpcSession.layer.pipe(
            Layer.provide(AppShare.layerFromNative({ engine: undefined, link })),
          ),
        ),
      );
      const error = yield* factory.connect(PREPARED).pipe(Effect.scoped, Effect.flip);
      expect(error._tag).toBe("ConnectionBlockedError");
      expect(error.reason).toBe("identity");
    });
  });
});
