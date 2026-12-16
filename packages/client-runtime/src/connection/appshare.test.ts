import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Fiber from "effect/Fiber";
import * as Scope from "effect/Scope";
import * as Stream from "effect/Stream";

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

  it.effect("opens a session over the native proof and routes requests", () => {
    const requests: Array<string> = [];
    const native: AppShare.AppShareNativeSession = {
      open: async (request) => {
        requests.push(request);
        return JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 });
      },
      request: async (session, request) => {
        requests.push(`${session}:${request}`);
        return JSON.stringify({ ok: true, reply: { value: 1 } });
      },
      subscribe: () => () => {},
      close: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const handle = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) =>
          sessions.open({
            peer: "mac-1",
            port: 50123,
            handle: "h1",
            proof: "ab".repeat(32),
            appId: "app-1",
            macKey: "key-1",
          }),
        ),
        Effect.scoped,
      );
      expect(yield* handle.request("serverGetConfig", {})).toEqual({ value: 1 });
      expect(requests[0]).toBe(
        JSON.stringify({
          peer: "mac-1",
          port: 50123,
          handle: "h1",
          proof: Array.from({ length: 32 }, () => 0xab),
          appId: "app-1",
          macKey: "key-1",
        }),
      );
      expect(requests[1]).toBe('s1:{"method":"serverGetConfig","payload":{}}');
    });
  });

  it.effect("scans through AppShare and returns the Mac's stable identity", () => {
    const calls: Array<AppShare.AppSharePairingOptions | undefined> = [];
    const native: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => true,
      scanAndPair: async (options) => {
        calls.push(options);
        return JSON.stringify({
          ok: true,
          peer: "mac-1",
          appId: "0000000000000000",
          macKey: "A".repeat(43),
          environmentId: "appshare-mac-1",
        });
      },
    };
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(AppShare.layerPairingFromNative(native)),
      );
      expect(yield* pairing.scan({ anchorTag: 42, copy: { cancel: "Cancel" } })).toEqual({
        peer: "mac-1",
        appId: "0000000000000000",
        macKey: "A".repeat(43),
        environmentId: "appshare-mac-1",
      });
      // Only safe options cross to native: no URL, code, digits or answer.
      expect(calls).toEqual([{ anchorTag: 42, copy: { cancel: "Cancel" } }]);
    });
  });

  it.effect("keeps a rejected bridge message out of the scan error", () => {
    const native: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => true,
      scanAndPair: async () => {
        throw new Error("native text with a secret-like value");
      },
    };
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(AppShare.layerPairingFromNative(native)),
      );
      const error = yield* pairing.scan({ anchorTag: 7 }).pipe(Effect.flip);
      expect(error.code).toBe("bridge-unavailable");
      expect(error.detail).toBe("The AppShare pairing screen did not answer.");
      expect(error.detail).not.toContain("native text");
      expect(error.message).not.toContain("native text");
    });
  });

  it.effect("refuses to scan when the configuration switch is off or absent", () => {
    let scanned = 0;
    const off: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => false,
      scanAndPair: async () => {
        scanned += 1;
        return JSON.stringify({ ok: false, error: "cancelled" });
      },
    };
    const throwing: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => {
        throw new Error("configuration unavailable");
      },
      scanAndPair: async () => {
        scanned += 1;
        return JSON.stringify({ ok: false, error: "cancelled" });
      },
    };
    return Effect.gen(function* () {
      for (const native of [off, throwing]) {
        const pairing = yield* AppShare.AppSharePairing.pipe(
          Effect.provide(AppShare.layerPairingFromNative(native)),
        );
        const error = yield* pairing.scan({ anchorTag: 7 }).pipe(Effect.flip);
        expect(error.code).toBe("pairing-unavailable");
      }
      expect(AppShare.pairingAvailable(undefined)).toBe(false);
      expect(AppShare.pairingAvailable({})).toBe(false);
      expect(scanned).toBe(0);
    });
  });

  it.effect("decodes only the exact canonical success envelope", () => {
    const success = {
      ok: true,
      peer: "mac-1-node",
      appId: "0000000000000000",
      macKey: "A".repeat(43),
      environmentId: "appshare-mac-1-node",
    };
    expect(AppShare.decodePairingReply(JSON.stringify(success))).toEqual({
      _tag: "paired",
      result: {
        peer: "mac-1-node",
        appId: "0000000000000000",
        macKey: "A".repeat(43),
        environmentId: "appshare-mac-1-node",
      },
    });
    // 32 bytes of 0xFF: Crockford of the first ten bytes is sixteen `Z`s.
    expect(
      AppShare.decodePairingReply(
        JSON.stringify({
          ...success,
          appId: "ZZZZZZZZZZZZZZZZ",
          macKey: `${"_".repeat(42)}8`,
        }),
      ),
    ).toEqual({
      _tag: "paired",
      result: {
        peer: "mac-1-node",
        appId: "ZZZZZZZZZZZZZZZZ",
        macKey: `${"_".repeat(42)}8`,
        environmentId: "appshare-mac-1-node",
      },
    });
    // Asymmetric: bytes 0x00…0x1F. A wrong endianness, byte selection or bit
    // order would not produce this Mac ID.
    expect(
      AppShare.decodePairingReply(
        JSON.stringify({
          ...success,
          appId: "000G40R40M30E209",
          macKey: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
        }),
      ),
    ).toEqual({
      _tag: "paired",
      result: {
        peer: "mac-1-node",
        appId: "000G40R40M30E209",
        macKey: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
        environmentId: "appshare-mac-1-node",
      },
    });
    const refused = [
      { ...success, extra: "field" },
      { ...success, environmentId: "appshare-other" },
      { ...success, macKey: `${"A".repeat(42)}B` },
      { ...success, macKey: "key-1" },
      // The Mac ID is not the one the pin's first ten bytes produce.
      { ...success, appId: "0123456789ABCDEF" },
      { ...success, appId: "app-1" },
      { ...success, peer: "" },
      { ...success, ok: false, error: "cancelled" },
    ];
    for (const value of refused) {
      expect(AppShare.decodePairingReply(JSON.stringify(value))).toEqual({
        _tag: "failure",
        code: "invalid-reply",
      });
    }
    expect(AppShare.decodePairingReply("not json")).toEqual({
      _tag: "failure",
      code: "invalid-reply",
    });
    return Effect.void;
  });

  it.effect("projects a failure to an allowlisted code and never echoes native text", () => {
    for (const code of [
      "anchor-required",
      "anchor-unavailable",
      "not-presentable",
      "busy",
      "cancelled",
      "camera-unconfigured",
      "duplicate",
      "re-pair-required",
      "unavailable",
      "unconfirmed",
    ]) {
      expect(AppShare.decodePairingReply(JSON.stringify({ ok: false, error: code }))).toEqual({
        _tag: "failure",
        code,
      });
    }
    expect(
      AppShare.decodePairingReply(JSON.stringify({ ok: false, error: "native text here" })),
    ).toEqual({ _tag: "failure", code: "invalid-reply" });
    expect(AppShare.decodePairingReply(JSON.stringify({ ok: false, error: 7 }))).toEqual({
      _tag: "failure",
      code: "invalid-reply",
    });
    expect(
      AppShare.decodePairingReply(JSON.stringify({ ok: false, error: "busy", extra: 1 })),
    ).toEqual({ _tag: "failure", code: "invalid-reply" });
    return Effect.void;
  });

  it.effect("composes the whole seam from the engine and the link module", () => {
    const engine: AppShare.AppShareNativeModule = {
      call: async () => JSON.stringify({ ok: true, state: "running", peers: [] }),
      isPairingAvailable: () => true,
      scanAndPair: async () =>
        JSON.stringify({
          ok: true,
          peer: "mac-1",
          appId: "0000000000000000",
          macKey: "A".repeat(43),
          environmentId: "appshare-mac-1",
        }),
    };
    const link: AppShare.AppShareNativeSession = {
      open: async () => JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const layer = AppShare.layerFromNative({ engine, link });
      const network = yield* AppShare.AppShareNetwork.pipe(Effect.provide(layer));
      expect((yield* network.status()).state).toBe("running");
    });
  });

  it.effect("closes an opened session before failing a key or port check", () => {
    const closes: Array<string> = [];
    const link = (macKey: string | undefined, port: number): AppShare.AppShareNativeSession => ({
      open: async () =>
        JSON.stringify({
          ok: true,
          session: "s1",
          port,
          ...(macKey === undefined ? {} : { macKey }),
        }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async (id) => {
        closes.push(id);
        return JSON.stringify({ ok: true });
      },
    });
    const details = {
      peer: "mac-1",
      port: 50123,
      handle: "h1",
      proof: "ab".repeat(32),
      appId: "app-1",
      macKey: "key-1",
    };
    const open = (native: AppShare.AppShareNativeSession) =>
      AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) => sessions.open(details)),
        Effect.scoped,
      );
    return Effect.gen(function* () {
      expect((yield* open(link("other", 50123)).pipe(Effect.flip)).code).toBe("identity-mismatch");
      expect((yield* open(link(undefined, 50123)).pipe(Effect.flip)).code).toBe(
        "identity-unverified",
      );
      expect((yield* open(link("key-1", 50000)).pipe(Effect.flip)).code).toBe("invalid-reply");
      expect(closes).toEqual(["s1", "s1", "s1"]);
    });
  });

  it.effect("closes a reply that arrives after the open was interrupted", () => {
    const closes: Array<string> = [];
    let resolveOpen!: (reply: string) => void;
    const pending = new Promise<string>((resolve) => {
      resolveOpen = resolve;
    });
    const native: AppShare.AppShareNativeSession = {
      open: () => pending,
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async (id) => {
        closes.push(id);
        return JSON.stringify({ ok: true });
      },
    };
    return Effect.gen(function* () {
      const fiber = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) =>
          sessions.open({
            peer: "mac-1",
            port: 50123,
            handle: "h1",
            proof: "ab".repeat(32),
            appId: "app-1",
            macKey: "key-1",
          }),
        ),
        Effect.scoped,
        Effect.forkChild,
      );
      yield* Effect.yieldNow;
      yield* Fiber.interrupt(fiber);
      resolveOpen(JSON.stringify({ ok: true, session: "late", macKey: "key-1", port: 50123 }));
      yield* Effect.promise(() => pending.then(() => undefined));
      expect(closes).toEqual(["late"]);
    });
  });

  it.effect("closes a session id carried with a malformed extra field", () => {
    const closes: Array<string> = [];
    const native: AppShare.AppShareNativeSession = {
      open: async () =>
        JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123, error: 42 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async (id) => {
        closes.push(id);
        return JSON.stringify({ ok: true });
      },
    };
    return Effect.gen(function* () {
      const error = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) =>
          sessions.open({
            peer: "mac-1",
            port: 50123,
            handle: "h1",
            proof: "ab".repeat(32),
            appId: "app-1",
            macKey: "key-1",
          }),
        ),
        Effect.scoped,
        Effect.flip,
      );
      expect(error.code).toBe("invalid-reply");
      expect(closes).toEqual(["s1"]);
    });
  });

  it.effect("completes a clean stream end", () => {
    const native: AppShare.AppShareNativeSession = {
      open: async () => JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: (_session, _request, listener) => {
        listener(JSON.stringify({ ok: true, end: true }));
        return () => {};
      },
      close: async () => JSON.stringify({ ok: true }),
    };
    return Effect.gen(function* () {
      const ended = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) =>
          sessions.open({
            peer: "mac-1",
            port: 50123,
            handle: "h1",
            proof: "ab".repeat(32),
            appId: "app-1",
            macKey: "key-1",
          }),
        ),
        Effect.scoped,
      );
      expect(Array.from(yield* ended.subscribe("m").pipe(Stream.runCollect))).toEqual([]);
    });
  });

  it.effect("settles the published handle on EOF with no subscription", () => {
    let closedListener: (() => void) | undefined;
    const native: AppShare.AppShareNativeSession = {
      open: async () => JSON.stringify({ ok: true, session: "s1", macKey: "key-1", port: 50123 }),
      request: async () => JSON.stringify({ ok: true, reply: null }),
      subscribe: () => () => {},
      close: async () => JSON.stringify({ ok: true }),
      onClosed: (_session, listener) => {
        closedListener = listener;
        return () => {};
      },
    };
    return Effect.gen(function* () {
      const scope = yield* Scope.make();
      const handle = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerSessionFromNative(native)),
        Effect.flatMap((sessions) =>
          sessions.open({
            peer: "mac-1",
            port: 50123,
            handle: "h1",
            proof: "ab".repeat(32),
            appId: "app-1",
            macKey: "key-1",
          }),
        ),
        Scope.provide(scope),
      );
      closedListener!();
      expect(Exit.isFailure(yield* handle.closed.pipe(Effect.exit))).toBe(true);
      yield* Scope.close(scope, Exit.void);
    });
  });

  it.effect("has no session when the link module is absent", () =>
    Effect.gen(function* () {
      const sessions = yield* AppShare.AppShareSession.pipe(
        Effect.provide(AppShare.layerFromNative({ engine: undefined, link: undefined })),
      );
      const error = yield* sessions
        .open({
          peer: "mac-1",
          port: 50123,
          handle: "h1",
          proof: "ab".repeat(32),
          appId: "app-1",
          macKey: "key-1",
        })
        .pipe(Effect.scoped, Effect.flip);
      expect(error.code).toBe("bridge-unavailable");
    }),
  );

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
