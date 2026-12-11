import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Fiber from "effect/Fiber";
import * as Scope from "effect/Scope";
import * as Stream from "effect/Stream";

import * as AppShare from "./appshare.ts";

// The exact producer formats: node [0-9A-Za-z_-]{1,128}, a 16-char Crockford
// MacID, a canonical 43-char base64url pin, and the derived environment id.
const PEER = "mac-1";
const APP_ID = "0123456789ABCDEF";
const MAC_KEY = "A".repeat(43);
const ENVIRONMENT_ID = `appshare-${PEER}`;
const pairedReply = (overrides: Record<string, unknown> = {}): string =>
  JSON.stringify({
    ok: true,
    peer: PEER,
    appId: APP_ID,
    macKey: MAC_KEY,
    environmentId: ENVIRONMENT_ID,
    ...overrides,
  });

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

  it.effect("scans through the native screen and returns the Mac's stable identity", () => {
    const calls: Array<AppShare.AppSharePairingOptions | undefined> = [];
    const native: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => true,
      scanAndPair: async (options) => {
        calls.push(options);
        return pairedReply();
      },
    };
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(AppShare.layerPairingFromNative(native)),
      );
      expect(yield* pairing.scan({ copy: { cancel: "Cancel" } })).toEqual({
        peer: PEER,
        appId: APP_ID,
        macKey: MAC_KEY,
        environmentId: ENVIRONMENT_ID,
      });
      // Only safe options cross: no QR payload, comparison code or answer.
      expect(calls).toEqual([{ copy: { cancel: "Cancel" } }]);
    });
  });

  it.effect("fails closed with no native pairing entry point and never fakes success", () => {
    const native: AppShare.AppShareNativePairing = { isPairingAvailable: () => true };
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(AppShare.layerPairingFromNative(native)),
      );
      const error = yield* pairing.scan().pipe(Effect.flip);
      expect(error.code).toBe("pairing-unavailable");
    });
  });

  it.effect("treats a missing, false or throwing availability switch as unavailable", () => {
    const scanAndPair = async () => pairedReply();
    expect(AppShare.pairingAvailable(undefined)).toBe(false);
    expect(AppShare.pairingAvailable({ scanAndPair })).toBe(false);
    expect(AppShare.pairingAvailable({ isPairingAvailable: () => false, scanAndPair })).toBe(false);
    expect(
      AppShare.pairingAvailable({
        isPairingAvailable: () => {
          throw new Error("not configured");
        },
        scanAndPair,
      }),
    ).toBe(false);
    expect(AppShare.pairingAvailable({ isPairingAvailable: () => true, scanAndPair })).toBe(true);
    return Effect.void;
  });

  it.effect("keeps pairing unavailable when the native switch is off", () => {
    const calls: Array<unknown> = [];
    let reply = pairedReply();
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(
          AppShare.layerFromNative({
            engine: {
              isPairingAvailable: () => false,
              scanAndPair: async (options) => {
                calls.push(options);
                return reply;
              },
            },
            link: undefined,
          }),
        ),
      );
      const first = yield* pairing.scan().pipe(Effect.flip);
      // A malformed status/error reply is never decoded behind a false switch.
      reply = "not-json";
      const second = yield* pairing.scan().pipe(Effect.flip);
      expect(first.code).toBe("pairing-unavailable");
      expect(second.code).toBe("pairing-unavailable");
      // The disabled switch fails before the presenter is asked.
      expect(calls).toEqual([]);
    });
  });

  it.effect("surfaces only allowlisted native codes instead of a synthetic success", () =>
    Effect.gen(function* () {
      const version = (reply: string) => {
        const native: AppShare.AppShareNativePairing = {
          isPairingAvailable: () => true,
          scanAndPair: async () => reply,
        };
        return AppShare.AppSharePairing.pipe(
          Effect.provide(AppShare.layerPairingFromNative(native)),
          Effect.flatMap((pairing) => pairing.scan().pipe(Effect.flip)),
        );
      };
      expect((yield* version(JSON.stringify({ ok: false, error: "busy" }))).code).toBe("busy");
      expect((yield* version(JSON.stringify({ ok: false, error: "refused" }))).code).toBe(
        "refused",
      );
      expect((yield* version(JSON.stringify({ ok: false, error: "refused-busy" }))).code).toBe(
        "refused-busy",
      );
      // Unknown native text is projected, never copied into the code.
      expect(
        (yield* version(JSON.stringify({ ok: false, error: "Mac said: SECRET-LEAK" }))).code,
      ).toBe("invalid-reply");
    }),
  );

  it.effect("accepts exactly the presenter's success shape and identity formats", () => {
    expect(AppShare.decodePairingReply(pairedReply())).toEqual({
      _tag: "paired",
      result: {
        peer: PEER,
        appId: APP_ID,
        macKey: MAC_KEY,
        environmentId: ENVIRONMENT_ID,
      },
    });
    const refused = [
      pairedReply({ extra: "field" }),
      pairedReply({ environmentId: "appshare-other" }),
      pairedReply({ environmentId: "environment-1" }),
      pairedReply({ peer: "" }),
      pairedReply({ peer: "mac 1" }),
      pairedReply({ appId: "app-1" }),
      pairedReply({ appId: "0123456789ABCDEI" }),
      pairedReply({ macKey: "key-1" }),
      pairedReply({ macKey: "A".repeat(44) }),
      // 43 chars, 32 bytes, but the final sextet has nonzero padding bits:
      // re-encoding yields 43 A's, so the producer could not emit it.
      pairedReply({ macKey: `${"A".repeat(42)}B` }),
      JSON.stringify({ ok: true, peer: PEER, appId: APP_ID, macKey: MAC_KEY }),
      JSON.stringify({ ok: true }),
      "not-json",
    ];
    for (const reply of refused) {
      expect(AppShare.decodePairingReply(reply)).toEqual({
        _tag: "failure",
        code: "invalid-reply",
      });
    }
    expect(AppShare.decodePairingReply(JSON.stringify({ ok: false, error: "busy", x: 1 }))).toEqual(
      { _tag: "failure", code: "invalid-reply" },
    );
    return Effect.void;
  });

  it.effect("never puts a rejected native message in the error detail", () => {
    const native: AppShare.AppShareNativePairing = {
      isPairingAvailable: () => true,
      scanAndPair: async () => {
        throw new Error("SECRET-LEAK from native");
      },
    };
    return Effect.gen(function* () {
      const pairing = yield* AppShare.AppSharePairing.pipe(
        Effect.provide(AppShare.layerPairingFromNative(native)),
      );
      const error = yield* pairing.scan().pipe(Effect.flip);
      expect(error.code).toBe("bridge-unavailable");
      expect(error.detail).not.toContain("SECRET-LEAK");
    });
  });

  it.effect("classifies AppShare offers, wrapped offers and unresolvable wrappers", () => {
    expect(AppShare.classifyPairingInput("appshare://network-pair?v=1&secret=s3cret")).toBe(
      "app-share-offer",
    );
    expect(AppShare.classifyPairingInput(" appshare-dev://network-pair?secret=s3cret ")).toBe(
      "app-share-offer",
    );
    expect(AppShare.classifyPairingInput("appshare-preview://network-pair")).toBe(
      "app-share-offer",
    );
    const wrapped = `appshare://pair?pairingUrl=${encodeURIComponent("appshare://network-pair?secret=s3cret")}`;
    expect(AppShare.classifyPairingInput(wrapped)).toBe("app-share-offer");
    expect(AppShare.unwrapPairingAppLink(wrapped)).toBe("appshare://network-pair?secret=s3cret");

    // Three layers still resolve; a fourth, a malformed wrapper or a bare
    // wrapper cannot be read safely and is refused.
    const nest = (value: string, depth: number): string =>
      depth === 0
        ? value
        : `appshare://pair?pairingUrl=${encodeURIComponent(nest(value, depth - 1))}`;
    expect(AppShare.classifyPairingInput(nest("https://mac.example#token=abc", 3))).toBe(
      "ordinary",
    );
    expect(AppShare.classifyPairingInput(nest("https://mac.example#token=abc", 4))).toBe(
      "unresolved-wrapper",
    );
    expect(AppShare.classifyPairingInput(nest("appshare://network-pair?secret=s3cret", 4))).toBe(
      "unresolved-wrapper",
    );
    expect(AppShare.classifyPairingInput("appshare://pair?pairingUrl=")).toBe("unresolved-wrapper");
    expect(AppShare.classifyPairingInput("appshare://pair")).toBe("unresolved-wrapper");
    expect(AppShare.classifyPairingInput("paste: appshare://network-pair?secret=s3cret")).toBe(
      "app-share-offer",
    );
    expect(
      AppShare.classifyPairingInput(
        `text ${encodeURIComponent("appshare://network-pair?secret=s3cret")}`,
      ),
    ).toBe("app-share-offer");

    // A standalone encoded offer is refused without needing surrounding text.
    expect(
      AppShare.classifyPairingInput(encodeURIComponent("appshare://network-pair?secret=s3cret")),
    ).toBe("app-share-offer");
    expect(
      AppShare.classifyPairingInput(
        encodeURIComponent(encodeURIComponent("appshare://network-pair?secret=s3cret")),
      ),
    ).toBe("app-share-offer");
    // An ordinary URL carrying an offer in its query or fragment.
    expect(
      AppShare.classifyPairingInput(
        `https://mac.example/?next=${encodeURIComponent("appshare://network-pair?secret=s3cret")}`,
      ),
    ).toBe("app-share-offer");
    expect(
      AppShare.classifyPairingInput(
        "https://mac.example/#token=appshare://network-pair?secret=s3cret",
      ),
    ).toBe("app-share-offer");
    // Duplicate pairingUrl parameters: ambiguity is refused, identical values
    // are resolved by their payload.
    const one = encodeURIComponent("appshare://network-pair?secret=s3cret");
    expect(
      AppShare.classifyPairingInput(
        `appshare://pair?pairingUrl=${encodeURIComponent("https://mac.example")}&pairingUrl=${one}`,
      ),
    ).toBe("unresolved-wrapper");
    expect(
      AppShare.classifyPairingInput(`appshare://pair?pairingUrl=${one}&pairingUrl=${one}`),
    ).toBe("app-share-offer");
    // Undecodable AppShare-bearing text fails closed; other text keeps its %.
    expect(AppShare.classifyPairingInput("appshare%ZZ")).toBe("unresolved-wrapper");
    expect(AppShare.classifyPairingInput("100% done")).toBe("ordinary");
    // Over the length bound only what could carry an offer is refused.
    expect(AppShare.classifyPairingInput(`appshare://network-pair?${"a".repeat(9_000)}`)).toBe(
      "unresolved-wrapper",
    );
    expect(AppShare.classifyPairingInput(`https://mac.example/${"a".repeat(9_000)}`)).toBe(
      "ordinary",
    );

    expect(AppShare.classifyPairingInput("https://mac.example#token=abc")).toBe("ordinary");
    expect(AppShare.classifyPairingInput("ABC123")).toBe("ordinary");
    expect(AppShare.classifyPairingInput("")).toBe("ordinary");
    return Effect.void;
  });

  it.effect("composes the whole seam from the engine and the link module", () => {
    const engine: AppShare.AppShareNativeModule = {
      call: async () => JSON.stringify({ ok: true, state: "running", peers: [] }),
      isPairingAvailable: () => true,
      scanAndPair: async () => pairedReply(),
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
