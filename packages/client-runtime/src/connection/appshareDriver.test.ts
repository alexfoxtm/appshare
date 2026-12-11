import { EnvironmentId } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as Scope from "effect/Scope";

import * as AppShare from "./appshare.ts";
import * as AppShareDriver from "./appshareDriver.ts";
import type { ConnectionCatalogEntry } from "./catalog.ts";
import * as ConnectionDriver from "./driver.ts";
import { PrimaryConnectionTarget, RelayConnectionTarget } from "./model.ts";
import * as RpcSession from "../rpc/session.ts";

const ENTRY: ConnectionCatalogEntry = {
  target: new PrimaryConnectionTarget({
    environmentId: EnvironmentId.make("environment-1"),
    label: "Studio",
    httpBaseUrl: "https://mac-1.appshare.local",
    wsBaseUrl: "wss://mac-1.appshare.local",
  }),
  profile: Option.none(),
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
  it.effect("constructs the AppShare seam, dials the paired Mac and closes the bridge", () => {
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
        Effect.provide(AppShareDriver.layer),
        Effect.provide(AppShare.layerFromBridge(bridge)),
        Effect.provide(layerSessions),
      );
      const progress: Array<ConnectionDriver.ConnectionDriverProgress> = [];
      const scope = yield* Scope.make();
      const lease = yield* driver
        .connect(ENTRY, (event) => Effect.sync(() => progress.push(event)))
        .pipe(Scope.provide(scope));
      expect(requests).toEqual([{ op: "dial", peer: "mac-1.appshare.local" }]);
      expect(lease.prepared.socketUrl).toBe("ws://127.0.0.1:50123/ws");
      expect(lease.prepared.socketHeaders?.["x-appshare-proof"]).toBe("ab".repeat(32));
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
          peers: [{ id: "mac-1.appshare.local", name: "Studio", online: true }],
        });
      },
    };
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(AppShareDriver.layer),
        Effect.provide(AppShare.layerFromBridge(bridge)),
        Effect.provide(layerSessions),
      );
      const route = (ENTRY.alternateRoutes ?? [
        { target: ENTRY.target, profile: ENTRY.profile },
      ])[0]!;
      expect(yield* driver.preflight(ENTRY, route)).toBe("ready");
      const other: ConnectionCatalogEntry = {
        ...ENTRY,
        target: new PrimaryConnectionTarget({
          environmentId: EnvironmentId.make("environment-2"),
          label: "Elsewhere",
          httpBaseUrl: "https://mac-2.appshare.local",
          wsBaseUrl: "wss://mac-2.appshare.local",
        }),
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
        Effect.provide(AppShareDriver.layer),
        Effect.provide(AppShare.layerFromBridge(bridge)),
        Effect.provide(layerSessions),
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
