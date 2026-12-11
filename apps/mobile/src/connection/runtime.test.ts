import { EnvironmentId } from "@t3tools/contracts";
import {
  AppShareRpcSession,
  PrimaryConnectionTarget,
  RpcSessionFactory,
  type PreparedConnection,
} from "@t3tools/client-runtime/connection";
import { describe, expect, it, vi } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Socket from "effect/socket/Socket";

import { layerAppShare } from "./runtime";

const recorded = vi.hoisted(() => ({
  opens: [] as Array<string>,
  webSockets: 0,
}));

vi.mock("react-native", () => ({
  NativeModules: {
    AppShareNetwork: {
      call: async (request: string) => {
        const parsed = JSON.parse(request) as { op?: string };
        if (parsed.op === "dial") {
          return JSON.stringify({
            ok: true,
            port: 50123,
            handle: "bridge-1",
            token: "ab".repeat(32),
          });
        }
        return JSON.stringify({ ok: true });
      },
    },
  },
  Platform: { OS: "ios" },
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove() {} }),
  },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) =>
    name === "AppShareLink"
      ? {
          open: async (request: string) => {
            recorded.opens.push(request);
            return JSON.stringify({
              ok: true,
              session: "s1",
              macKey: "key-1",
              port: 50123,
            });
          },
          request: async () => JSON.stringify({ ok: true, reply: {} }),
          subscribe: () => {},
          unsubscribe: () => {},
          close: async () => JSON.stringify({ ok: true }),
          addListener: () => ({ remove() {} }),
        }
      : null,
}));

vi.mock("../lib/runtime", async () => {
  const Layer = await import("effect/Layer");
  return { layer: Layer.empty };
});

vi.mock("./platform", async () => {
  const Layer = await import("effect/Layer");
  return { layer: Layer.empty };
});

vi.mock("./background-activity", async () => {
  const Layer = await import("effect/Layer");
  return { layerObserver: Layer.empty, layerReporter: Layer.empty };
});

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");

const PREPARED: PreparedConnection = {
  environmentId: ENVIRONMENT_ID,
  label: "Studio",
  httpBaseUrl: "https://mac-1-node",
  socketUrl: "appshare://mac-1-node",
  httpAuthorization: null,
  target: new PrimaryConnectionTarget({
    environmentId: ENVIRONMENT_ID,
    label: "Studio",
    httpBaseUrl: "https://mac-1-node",
    wsBaseUrl: "wss://mac-1-node",
  }),
  appShare: {
    peer: "mac-1-node",
    port: 50123,
    handle: "bridge-1",
    proof: "ab".repeat(32),
    appId: "app-1",
    macKey: "key-1",
  },
};

describe("mobile connection runtime", () => {
  it.effect("opens the AppShare session and never constructs the upstream WebSocket", () => {
    const layerWebSocket = Layer.succeed(
      Socket.WebSocketConstructor,
      (() => {
        recorded.webSockets += 1;
        throw new Error("the upstream WebSocket must not be constructed");
      }) as unknown as Socket.WebSocketConstructor["Service"],
    );
    return Effect.gen(function* () {
      const factory = yield* RpcSessionFactory.pipe(
        Effect.provide(AppShareRpcSession.layer),
        Effect.provide(layerAppShare),
        Effect.provide(layerWebSocket),
      );
      const session = yield* factory.connect(PREPARED).pipe(Effect.scoped);
      yield* session.probe;
      expect(recorded.opens).toHaveLength(1);
      expect(recorded.opens[0]).toContain('"port":50123');
      expect(recorded.opens[0]).toContain('"appId":"app-1"');
      expect(recorded.opens[0]).toContain('"macKey":"key-1"');
      expect(recorded.webSockets).toBe(0);
    });
  });
});
