import { EnvironmentId } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";

import * as AppShare from "./appshare.ts";
import * as AppShareDriver from "./appshareDriver.ts";
import { BearerConnectionProfile, type ConnectionCatalogEntry } from "./catalog.ts";
import * as ConnectionDriver from "./driver.ts";
import { BearerConnectionTarget, RelayConnectionTarget } from "./model.ts";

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

const route = { target: ENTRY.target, profile: ENTRY.profile };

const driverLayer = (input: {
  readonly macs: ReadonlyArray<AppShare.AppShareMacRecord> | string;
  readonly calls?: Array<AppShare.AppShareRequest>;
  readonly opens?: Array<string>;
  readonly statusPeers?: ReadonlyArray<AppShare.AppSharePeer>;
}) =>
  AppShareDriver.layer.pipe(
    Layer.provide(
      AppShare.layerFromNative({
        engine: {
          call: async (request) => {
            const parsed = JSON.parse(request) as AppShare.AppShareRequest;
            input.calls?.push(parsed);
            if (parsed.op === "status") {
              return JSON.stringify({
                ok: true,
                state: "running",
                peers: input.statusPeers ?? [],
              });
            }
            return JSON.stringify({ ok: true });
          },
        },
        link: {
          open: async (request) => {
            input.opens?.push(request);
            return JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 });
          },
          request: async () => JSON.stringify({ ok: true, reply: null }),
          subscribe: () => () => {},
          close: async () => JSON.stringify({ ok: true }),
        },
        macs: () => (typeof input.macs === "string" ? input.macs : JSON.stringify(input.macs)),
      }),
    ),
  );

const connect = (driver: ConnectionDriver.ConnectionDriver["Service"]) =>
  driver.connect(ENTRY, () => Effect.void).pipe(Effect.flip);

describe("AppShare connection driver", () => {
  it.effect("blocks the ordinary session on the current host without dialing or opening", () => {
    const calls: Array<AppShare.AppShareRequest> = [];
    const opens: Array<string> = [];
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          driverLayer({
            macs: [{ peer: "mac-1-node", macId: "app-1", name: "Studio" }],
            calls,
            opens,
          }),
        ),
      );
      const error = yield* connect(driver);
      expect(error._tag).toBe("ConnectionBlockedError");
      if (error._tag === "ConnectionBlockedError") {
        expect(error.reason).toBe("unsupported");
        expect(error.userActionRequired).toBe(true);
        expect(error.detail).toContain("does not serve T3 Code sessions");
      }
      // The bridge is never called, so there is no dial, status or close, and
      // the link module never opens a session.
      expect(calls).toEqual([]);
      expect(opens).toEqual([]);
    });
  });

  it.effect("blocks with configuration when the Mac is not saved natively", () => {
    const calls: Array<AppShare.AppShareRequest> = [];
    const opens: Array<string> = [];
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(driverLayer({ macs: [], calls, opens })),
      );
      const error = yield* connect(driver);
      expect(error._tag).toBe("ConnectionBlockedError");
      if (error._tag === "ConnectionBlockedError") {
        expect(error.reason).toBe("configuration");
        expect(error.userActionRequired).toBe(true);
      }
      expect(calls).toEqual([]);
      expect(opens).toEqual([]);
    });
  });

  it.effect("blocks with identity when the saved Mac id does not match the pairing", () => {
    const calls: Array<AppShare.AppShareRequest> = [];
    const opens: Array<string> = [];
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          driverLayer({
            macs: [{ peer: "mac-1-node", macId: "another-mac", name: "Studio" }],
            calls,
            opens,
          }),
        ),
      );
      const error = yield* connect(driver);
      expect(error._tag).toBe("ConnectionBlockedError");
      if (error._tag === "ConnectionBlockedError") {
        expect(error.reason).toBe("identity");
        expect(error.userActionRequired).toBe(true);
      }
      expect(calls).toEqual([]);
      expect(opens).toEqual([]);
    });
  });

  it.effect("preflights unchecked even when the engine lists the peer online", () => {
    const calls: Array<AppShare.AppShareRequest> = [];
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(
          driverLayer({
            macs: [{ peer: "mac-1-node", macId: "app-1", name: "Studio" }],
            calls,
            statusPeers: [{ id: "mac-1-node", name: "Studio", online: true }],
          }),
        ),
      );
      expect(yield* driver.preflight(ENTRY, route)).toBe("unchecked");
      // Status is never consulted, so it cannot claim readiness.
      expect(calls).toEqual([]);
    });
  });

  it("maps a policy-forbidden dial to a blocked outcome, not a retry", () => {
    const mapped = AppShareDriver.mapAppShareError(
      new AppShare.AppShareError({ op: "dial", code: "not-allowed", detail: "not allowed" }),
    );
    expect(mapped._tag).toBe("ConnectionBlockedError");
    if (mapped._tag === "ConnectionBlockedError") {
      expect(mapped.reason).toBe("unsupported");
      expect(mapped.userActionRequired).toBe(true);
    }
  });

  it.effect("refuses a saved Mac with no AppShare peer id instead of opening a socket", () => {
    const calls: Array<AppShare.AppShareRequest> = [];
    return Effect.gen(function* () {
      const driver = yield* ConnectionDriver.ConnectionDriver.pipe(
        Effect.provide(driverLayer({ macs: [], calls })),
      );
      const relay: ConnectionCatalogEntry = {
        target: new RelayConnectionTarget({
          environmentId: EnvironmentId.make("environment-3"),
          label: "Relay",
        }),
        profile: Option.none(),
        enabled: true,
      };
      const error = yield* driver.connect(relay, () => Effect.void).pipe(Effect.flip);
      expect(error._tag).toBe("ConnectionBlockedError");
      expect(calls).toEqual([]);
    });
  });
});
