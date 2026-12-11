import { EnvironmentId } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as Scope from "effect/Scope";

import * as AppShare from "./appshare.ts";
import * as AppShareDriver from "./appshareDriver.ts";
import { BearerConnectionProfile, type ConnectionCatalogEntry } from "./catalog.ts";
import * as ConnectionDriver from "./driver.ts";
import { BearerConnectionTarget, RelayConnectionTarget } from "./model.ts";
import * as RpcSession from "../rpc/session.ts";

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");

const ENTRY: ConnectionCatalogEntry = {
  target: new BearerConnectionTarget({
    environmentId: ENVIRONMENT_ID,
    label: "Studio",
    connectionId: "mac-1-node",
  }),
  profile: Option.some(
    new BearerConnectionProfile({
      connectionId: "mac-1-node",
      environmentId: ENVIRONMENT_ID,
      label: "Studio",
      httpBaseUrl: "https://mac-1.appshare.local",
      wsBaseUrl: "wss://mac-1.appshare.local",
      appShare: { peer: "mac-1-node", appId: "app-1", macKey: "key-1" },
    }),
  ),
  enabled: true,
};

const fakeSession = {
  ready: Effect.void,
} as unknown as RpcSession.RpcSession;

const layerSessions = Layer.succeed(
  RpcSession.RpcSessionFactory,
  RpcSession.RpcSessionFactory.of({
    connect: () => Effect.succeed(fakeSession),
  }),
);

describe("AppShare connection driver", () => {
  it.effect("dials the saved AppShare peer and closes the bridge", () => {
    const requests: Array<AppShare.AppShareRequest> = [];
    const bridge: AppShare.AppShareBridge = {
      call: async (request) => {
        requests.push(request);
        return request.op === "dial"
          ? JSON.stringify({ ok: true, port: 50123, handle: "bridge-1", token: "ab".repeat(32) })
          : JSON.stringify({ ok: true });
      },
    };
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          AppShareDriver.layer.pipe(
            Layer.provide(Layer.merge(AppShare.layerFromBridge(bridge), layerSessions)),
          ),
        ),
      );
      const progress: Array<ConnectionDriver.ConnectionDriverProgress> = [];
      const scope = yield* Scope.make();
      const lease = yield* driver
        .connect(ENTRY, (event) => Effect.sync(() => progress.push(event)))
        .pipe(Scope.provide(scope));
      expect(requests).toEqual([{ op: "dial", peer: "mac-1-node" }]);
      expect(lease.prepared.socketUrl).toBe("appshare://mac-1-node");
      expect(lease.prepared.appShare).toEqual({
        peer: "mac-1-node",
        port: 50123,
        handle: "bridge-1",
        proof: "ab".repeat(32),
        appId: "app-1",
        macKey: "key-1",
      });
      expect(lease.refusedRouteIds).toEqual([]);
      expect(progress.map((event) => event.stage)).toEqual([
        "preparing",
        "opening",
        "synchronizing",
      ]);
      yield* Scope.close(scope, Exit.void);
      expect(requests.at(-1)).toEqual({ op: "close", handle: "bridge-1" });
    });
  });

  it.effect("preflights an online peer as ready and an unknown one as silent", () => {
    const bridge: AppShare.AppShareBridge = {
      call: async (request) => {
        if (request.op !== "status") return JSON.stringify({ ok: true });
        return JSON.stringify({
          ok: true,
          state: "running",
          peers: [{ id: "mac-1-node", name: "Studio", online: true }],
        });
      },
    };
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          AppShareDriver.layer.pipe(
            Layer.provide(Layer.merge(AppShare.layerFromBridge(bridge), layerSessions)),
          ),
        ),
      );
      const route = { target: ENTRY.target, profile: ENTRY.profile };
      expect(yield* driver.preflight(ENTRY, route)).toBe("ready");
      const other: ConnectionCatalogEntry = {
        ...ENTRY,
        profile: Option.some(
          new BearerConnectionProfile({
            connectionId: "mac-2-node",
            environmentId: EnvironmentId.make("environment-2"),
            label: "Elsewhere",
            httpBaseUrl: "https://mac-2.appshare.local",
            wsBaseUrl: "wss://mac-2.appshare.local",
            appShare: { peer: "mac-2-node", appId: "app-2", macKey: "key-2" },
          }),
        ),
      };
      expect(yield* driver.preflight(other, route)).toBe("silent");
    });
  });

  it.effect("refuses a saved Mac with no AppShare peer id instead of opening a socket", () => {
    const bridge: AppShare.AppShareBridge = {
      call: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          AppShareDriver.layer.pipe(
            Layer.provide(Layer.merge(AppShare.layerFromBridge(bridge), layerSessions)),
          ),
        ),
      );
      const relay: ConnectionCatalogEntry = {
        target: new RelayConnectionTarget({
          environmentId: EnvironmentId.make("environment-3"),
          label: "Relay",
        }),
        profile: Option.none(),
        enabled: true,
      };
      const error = yield* driver
        .connect(relay, () => Effect.void)
        .pipe(Effect.scoped, Effect.flip);
      expect(error._tag).toBe("ConnectionBlockedError");
    });
  });
});
