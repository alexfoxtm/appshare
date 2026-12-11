import { EnvironmentId } from "@t3tools/contracts";
import {
  AppShareRpcSession,
  Connection,
  PrimaryConnectionTarget,
  RpcSessionFactory,
  type PreparedConnection,
} from "@t3tools/client-runtime/connection";
import { describe, expect, it, vi } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Scope from "effect/Scope";

import { layerAppShare } from "./runtime";

const recorded = vi.hoisted(() => ({
  opens: [] as Array<string>,
  closes: [] as Array<string>,
}));

vi.mock("react-native", () => ({
  NativeModules: {
    AppShareNetwork: {
      call: async (request: string) => {
        const parsed = JSON.parse(request) as { op?: string; handle?: string };
        if (parsed.op === "dial") {
          return JSON.stringify({
            ok: true,
            port: 50123,
            handle: "bridge-1",
            token: "ab".repeat(32),
          });
        }
        if (parsed.op === "close") recorded.closes.push(`engine:${parsed.handle}`);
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
          close: async (session: string) => {
            recorded.closes.push(`session:${session}`);
            return JSON.stringify({ ok: true });
          },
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

// The runtime's transport choice is the thing under test: record which
// connection layer it builds instead of letting a switch back to the upstream
// WebSocket path go unnoticed.
vi.mock("@t3tools/client-runtime/connection", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@t3tools/client-runtime/connection")>();
  return {
    ...actual,
    Connection: {
      ...actual.Connection,
      layerWithAppShare: vi.fn(actual.Connection.layerWithAppShare),
      layerWithOptions: vi.fn(actual.Connection.layerWithOptions),
    },
  };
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
  it.effect("selects the AppShare connection layer", () =>
    Effect.gen(function* () {
      expect(Connection.layerWithAppShare).toHaveBeenCalledTimes(1);
      expect(Connection.layerWithOptions).not.toHaveBeenCalled();
    }),
  );

  it.effect("opens through AppShare and never constructs the production WebSocket", () => {
    let webSockets = 0;
    const original = globalThis.WebSocket;
    globalThis.WebSocket = class {
      constructor() {
        webSockets += 1;
        throw new Error("the upstream WebSocket must not be constructed");
      }
    } as unknown as typeof WebSocket;
    return Effect.gen(function* () {
      const factory = yield* RpcSessionFactory.pipe(
        Effect.provide(AppShareRpcSession.layer),
        Effect.provide(layerAppShare),
      );
      const scope = yield* Scope.make();
      const session = yield* factory.connect(PREPARED).pipe(Scope.provide(scope));
      yield* session.probe;
      expect(recorded.opens).toHaveLength(1);
      expect(recorded.opens[0]).toContain('"port":50123');
      expect(recorded.opens[0]).toContain('"appId":"app-1"');
      expect(recorded.opens[0]).toContain('"macKey":"key-1"');
      expect(webSockets).toBe(0);
      yield* Scope.close(scope, Exit.void);
      expect(recorded.closes).toEqual(["session:s1", "engine:bridge-1"]);
    }).pipe(
      Effect.ensuring(
        Effect.sync(() => {
          globalThis.WebSocket = original;
        }),
      ),
    );
  });
});
