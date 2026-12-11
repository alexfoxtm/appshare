import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import * as AppShare from "./appshare.ts";

function bridgeReturning(reply: unknown, requests: Array<AppShare.AppShareRequest> = []) {
  return {
    requests,
    bridge: {
      call: async (request: AppShare.AppShareRequest) => {
        requests.push(request);
        return JSON.stringify(reply);
      },
    } satisfies AppShare.AppShareBridge,
  };
}

describe("AppShare connection seam", () => {
  it.effect("reads the embedded node status and its eligible Mac peers", () => {
    const { bridge, requests } = bridgeReturning({
      ok: true,
      state: "running",
      name: "ipad-7",
      selfID: "self-1",
      peers: [{ id: "mac-1", name: "Studio", online: true }],
    });
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerFromBridge(bridge)),
      );
      const status = yield* network.status();
      expect(status.state).toBe("running");
      expect(status.peers).toEqual([{ id: "mac-1", name: "Studio", online: true }]);
      expect(requests).toEqual([{ op: "status" }]);
    });
  });

  it.effect("dials a peer into a loopback bridge and closes its handle", () => {
    const token = "ab".repeat(32);
    const { bridge, requests } = bridgeReturning({
      ok: true,
      port: 50123,
      handle: "bridge-1",
      token,
    });
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerFromBridge(bridge)),
      );
      const dial = yield* network.dial("mac-1");
      expect(dial).toEqual({ ok: true, port: 50123, handle: "bridge-1", token });
      yield* network.close("bridge-1");
      expect(requests).toEqual([
        { op: "dial", peer: "mac-1" },
        { op: "close", handle: "bridge-1" },
      ]);
    });
  });

  it.effect("turns a failure envelope into a safe code without backend text", () => {
    const { bridge } = bridgeReturning({ ok: false, error: "peer-offline" });
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerFromBridge(bridge)),
      );
      const error = yield* network.dial("mac-1").pipe(Effect.flip);
      expect(error._tag).toBe("AppShareError");
      expect(error.code).toBe("peer-offline");
      expect(error.detail).not.toContain("mac-1");
    });
  });

  it.effect("rejects a reply that is not JSON", () => {
    const bridge: AppShare.AppShareBridge = { call: async () => "not-json" };
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerFromBridge(bridge)),
      );
      const error = yield* network.status().pipe(Effect.flip);
      expect(error.code).toBe("invalid-reply");
    });
  });

  it.effect("constructs the seam from the native module and reports none when it is absent", () => {
    const requests: Array<string> = [];
    const native: AppShare.AppShareNativeModule = {
      call: async (request) => {
        requests.push(request);
        return JSON.stringify({ ok: true, state: "running", peers: [] });
      },
    };
    const bridge = AppShare.bridgeFromNative(native);
    expect(bridge).not.toBeNull();
    expect(AppShare.bridgeFromNative(undefined)).toBeNull();
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerFromBridge(bridge!)),
      );
      yield* network.status();
      expect(requests).toEqual([JSON.stringify({ op: "status" })]);
    });
  });

  it.effect("reports an unavailable bridge as configuration, not a network attempt", () => {
    return Effect.gen(function* () {
      const network = yield* AppShare.AppShareNetwork.pipe(
        Effect.provide(AppShare.layerUnavailable("no native module")),
      );
      const error = yield* network.status().pipe(Effect.flip);
      expect(error.code).toBe("bridge-unavailable");
      expect(error.detail).toBe("no native module");
    });
  });
});
