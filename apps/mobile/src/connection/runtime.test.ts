import { EnvironmentId } from "@t3tools/contracts";
import {
  AppShareConnection,
  ConnectionOnboarding,
  EnvironmentRegistry,
} from "@t3tools/client-runtime/connection";
import type { ConnectionTarget } from "@t3tools/client-runtime/connection";
import { provideAtomRuntime, runAtomCommand } from "@t3tools/client-runtime/state/runtime";
import { describe, expect, it } from "@effect/vitest";
import { vi } from "vite-plus/test";
import * as Cause from "effect/Cause";
import * as Context from "effect/Context";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Fiber from "effect/Fiber";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as PubSub from "effect/PubSub";
import { AtomRegistry } from "effect/reactivity";
import * as Schema from "effect/Schema";
import * as Scope from "effect/Scope";
import * as Stream from "effect/Stream";
import * as SubscriptionRef from "effect/SubscriptionRef";
import * as TestClock from "effect/testing/TestClock";

import { scanPairing } from "./onboarding";
import { connectionAtomRuntime, layerConnection } from "./runtime";

type Waiter = { readonly promise: Promise<void>; readonly resolve: () => void };

const shared = vi.hoisted(() => ({
  opens: [] as Array<string>,
  requests: [] as Array<string>,
  engineOps: [] as Array<string>,
  log: [] as Array<string>,
  webSockets: 0,
  dialPort: 50123,
  openMacKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
  openWaiter: undefined as Waiter | undefined,
  probeWaiter: undefined as Waiter | undefined,
  wakeups: undefined as unknown,
  lastSession: "",
  wakeupSubscribers: 0,
  deliveries: [] as Array<Array<string>>,
  pairingAvailable: true,
  scanCalls: [] as Array<unknown>,
  scanReplyFor: undefined as ((options: unknown) => string | Promise<string>) | undefined,
  failNextRegister: false,
  macReads: 0,
  macsJson: JSON.stringify([{ peer: "mac-1-node", macId: "0000000000000000", name: "Studio" }]),
  scanReply: JSON.stringify({
    ok: true,
    peer: "mac-1-node",
    appId: "0000000000000000",
    macKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    environmentId: "appshare-mac-1-node",
  }),
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove() {} }),
  },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) => {
    if (name === "AppShareNetwork") {
      return {
        call: async (request: string) => {
          const parsed = JSON.parse(request) as { op?: string; handle?: string; peer?: string };
          shared.engineOps.push(parsed.op ?? "unknown");
          if (parsed.op === "dial") {
            return JSON.stringify({
              ok: true,
              port: shared.dialPort,
              handle: "bridge-1",
              token: "ab".repeat(32),
            });
          }
          if (parsed.op === "close") shared.log.push(`engine:${parsed.handle}`);
          if (parsed.op === "status") {
            return JSON.stringify({
              ok: true,
              state: "running",
              peers: [{ id: parsed.peer ?? "mac-1-node", name: "Studio", online: true }],
            });
          }
          return JSON.stringify({ ok: true });
        },
        isPairingAvailable: () => shared.pairingAvailable,
        getMacs: () => {
          shared.macReads += 1;
          return shared.macsJson;
        },
        scanAndPair: async (options: unknown) => {
          shared.scanCalls.push(options);
          return shared.scanReplyFor === undefined
            ? shared.scanReply
            : await shared.scanReplyFor(options);
        },
      };
    }
    return name === "AppShareLink"
      ? {
          open: async (request: string) => {
            shared.opens.push(request);
            shared.log.push("open");
            shared.lastSession = "s1";
            shared.openWaiter?.resolve();
            return JSON.stringify({
              ok: true,
              session: "s1",
              macKey: shared.openMacKey,
              port: shared.dialPort,
            });
          },
          request: (session: string, request: string) => {
            const parsed = JSON.parse(request) as { method?: string };
            shared.requests.push(parsed.method ?? "");
            if (parsed.method === "server.getConfig") {
              return Promise.resolve(JSON.stringify({ ok: true, reply: {} }));
            }
            if (parsed.method === "server.probe" && session === shared.lastSession) {
              shared.probeWaiter?.resolve();
            }
            return new Promise<string>(() => {});
          },
          subscribe: () => {},
          unsubscribe: () => {},
          close: async (session: string) => {
            shared.log.push(`session:${session}`);
            return JSON.stringify({ ok: true });
          },
          addListener: () => ({ remove() {} }),
          onClosed: () => () => {},
        }
      : null;
  },
}));

vi.mock("../lib/runtime", async () => {
  const [
    Effect,
    Layer,
    Option,
    Ref,
    Persistence,
    ClientCapabilities,
    PullRequestRoutingPermissions,
    ManagedRelay,
    TokenStore,
    Random,
    NativeWebSocket,
    HttpClient,
    ProfileStore,
    CredentialStore,
    makePullRequestRoutingPermissions,
  ] = await Promise.all([
    import("effect/Effect"),
    import("effect/Layer"),
    import("effect/Option"),
    import("effect/Ref"),
    import("@t3tools/client-runtime/platform").then((m) => m.Persistence),
    import("@t3tools/client-runtime/platform").then((m) => m.ClientCapabilities),
    import("@t3tools/client-runtime/connection").then((m) => m.PullRequestRoutingPermissions),
    import("@t3tools/client-runtime/relay").then((m) => m.ManagedRelay),
    import("@t3tools/client-runtime/authorization").then((m) => m.TokenStore),
    import("effect/Random"),
    import("../native/nativeWebSocket"),
    import("effect/http/HttpClient"),
    import("@t3tools/client-runtime/connection").then((m) => m.ProfileStore),
    import("@t3tools/client-runtime/connection").then((m) => m.CredentialStore),
    import("@t3tools/client-runtime/connection").then((m) => m.makePullRequestRoutingPermissions),
  ]);

  // Everything mutable is allocated when the graph is built, so a second case
  // never inherits the first case's saved target or platform state.
  const makeFoundation = Effect.gen(function* () {
    const targets = yield* Ref.make<ReadonlyArray<ConnectionTarget>>([]);
    const disabled = yield* Ref.make<Set<EnvironmentId>>(new Set());
    const pinned = yield* Ref.make<Set<EnvironmentId>>(new Set());
    const profiles = yield* Ref.make(new Map<string, unknown>());
    const credentials = yield* Ref.make(new Map<string, unknown>());

    const targetStore = Persistence.ConnectionTargetStore.of({
      list: Ref.get(targets),
      listDisabled: Ref.get(disabled).pipe(Effect.map((ids) => [...ids])),
      listRemoved: Effect.succeed([]),
      listPinned: Ref.get(pinned).pipe(Effect.map((ids) => [...ids])),
    });
    const registrationStore = Persistence.ConnectionRegistrationStore.of({
      register: (registration, routes) =>
        shared.failNextRegister
          ? Effect.suspend(() => {
              shared.failNextRegister = false;
              return Effect.fail(
                new Persistence.ConnectionPersistenceError({
                  operation: "register-connection",
                  message: "persist failed",
                }),
              );
            })
          : Ref.update(targets, (current) => [
              ...current.filter(
                (target) => target.environmentId !== registration.target.environmentId,
              ),
              ...routes,
            ]),
      setRoutes: (environmentId, routes) =>
        Ref.update(targets, (current) => [
          ...current.filter((target) => target.environmentId !== environmentId),
          ...routes,
        ]),
      remove: () => Effect.void,
      setEnabled: (environmentId, enabled) =>
        Ref.update(disabled, (current) => {
          const next = new Set(current);
          if (enabled) next.delete(environmentId);
          else next.add(environmentId);
          return next;
        }),
      forgetRemoved: Effect.void,
      setPinned: () => Effect.void,
    });
    const profileStore = {
      get: (connectionId: string) =>
        Ref.get(profiles).pipe(
          Effect.map((current) => Option.fromUndefinedOr(current.get(connectionId))),
        ),
      put: (profile: { readonly connectionId: string }) =>
        Ref.update(profiles, (current) => new Map(current).set(profile.connectionId, profile)),
      remove: (connectionId: string) =>
        Ref.update(profiles, (current) => {
          const next = new Map(current);
          next.delete(connectionId);
          return next;
        }),
    };
    const credentialStore = {
      get: (connectionId: string) =>
        Ref.get(credentials).pipe(
          Effect.map((current) => Option.fromUndefinedOr(current.get(connectionId))),
        ),
      put: (connectionId: string, credential: unknown) =>
        Ref.update(credentials, (current) => new Map(current).set(connectionId, credential)),
      remove: (connectionId: string) =>
        Ref.update(credentials, (current) => {
          const next = new Map(current);
          next.delete(connectionId);
          return next;
        }),
    };

    return Layer.mergeAll(
      Layer.succeed(Persistence.ConnectionTargetStore, targetStore),
      Layer.succeed(Persistence.ConnectionRegistrationStore, registrationStore),
      Layer.mock(Persistence.EnvironmentCacheStore, { clear: () => Effect.void }),
      Layer.mock(ClientCapabilities.SshEnvironmentGateway, {}),
      Layer.mock(ClientCapabilities.ClientPresentation, { metadata: {} }),
      Layer.mock(ClientCapabilities.PrimaryEnvironmentAuth, {}),
      Layer.mock(ClientCapabilities.CloudSession, {}),
      Layer.mock(ClientCapabilities.RelayDeviceIdentity, {}),
      Layer.mock(ManagedRelay.ManagedRelayClient, { relayUrl: "https://relay.invalid" }),
      Layer.mock(ManagedRelay.ManagedRelayDpopSigner, {}),
      Layer.mock(TokenStore.RemoteDpopAccessTokenStore, {}),
      Layer.succeed(
        HttpClient.HttpClient,
        HttpClient.make(() => Effect.die("Unexpected HTTP request")),
      ),
      Layer.succeed(ProfileStore.ConnectionProfileStore, profileStore as never),
      Layer.succeed(CredentialStore.ConnectionCredentialStore, credentialStore as never),
      Layer.effect(
        PullRequestRoutingPermissions,
        makePullRequestRoutingPermissions({
          read: Effect.succeed([]),
          write: () => Effect.void,
        }),
      ),
      Layer.succeed(Random.Random, {
        nextDoubleUnsafe: () => 0.5,
        nextIntUnsafe: () => 0,
      } as never),
      NativeWebSocket.layer,
    );
  });

  return { layer: Layer.unwrap(makeFoundation) };
});

vi.mock("./platform", async () => {
  const [
    Effect,
    Layer,
    SubscriptionRef,
    Stream,
    PubSub,
    Connectivity,
    Wakeups,
    PlatformConnectionSource,
  ] = await Promise.all([
    import("effect/Effect"),
    import("effect/Layer"),
    import("effect/SubscriptionRef"),
    import("effect/Stream"),
    import("effect/PubSub"),
    import("@t3tools/client-runtime/connection").then((m) => m.Connectivity),
    import("@t3tools/client-runtime/connection").then((m) => m.Wakeups),
    import("@t3tools/client-runtime/platform").then((m) => m.PlatformConnectionSource),
  ]);

  const makePlatform = Effect.gen(function* () {
    const network = yield* SubscriptionRef.make<"online" | "offline">("online");
    // A broadcast hub: relay discovery and the supervisor each receive every
    // wakeup, unlike a queue where one consumer takes the item.
    const wakeups = yield* PubSub.unbounded<"application-active-long" | "network-changed">();
    shared.wakeups = wakeups;
    return Layer.mergeAll(
      Layer.succeed(
        Connectivity.Connectivity,
        Connectivity.Connectivity.of({
          status: SubscriptionRef.get(network),
          changes: SubscriptionRef.changes(network),
        }),
      ),
      Layer.succeed(
        Wakeups.ConnectionWakeups,
        Wakeups.ConnectionWakeups.of({
          // Each consumer acquires its own subscription before it is counted
          // ready, and records deliveries against that subscription.
          changes: Stream.unwrap(
            Effect.gen(function* () {
              const subscription = yield* PubSub.subscribe(wakeups);
              const record: Array<string> = [];
              shared.deliveries.push(record);
              shared.wakeupSubscribers += 1;
              return Stream.fromSubscription(subscription).pipe(
                Stream.tap((reason) => Effect.sync(() => record.push(reason))),
              );
            }),
          ),
        }),
      ),
      Layer.succeed(
        PlatformConnectionSource.PlatformConnectionSource,
        PlatformConnectionSource.PlatformConnectionSource.of({ registrations: Stream.empty }),
      ),
    );
  });

  return { layer: Layer.unwrap(makePlatform) };
});

vi.mock("./background-activity", async () => {
  const BackgroundActivity = await import("@t3tools/client-runtime/rpc").then(
    (m) => m.BackgroundActivity,
  );
  const activity = BackgroundActivity.makeBackgroundActivity({
    clientKind: "mobile",
    clientId: (await import("effect/Effect")).succeed("test-client"),
    appState: {
      current: () => "active",
      onChange: () => () => {},
    },
  });
  return { layerObserver: activity.layerObserver, layerReporter: activity.layerReporter };
});

const withWebSocketSpy = <A, E, R>(effect: Effect.Effect<A, E, R>) =>
  Effect.acquireUseRelease(
    Effect.sync(() => {
      const original = globalThis.WebSocket;
      globalThis.WebSocket = class {
        constructor() {
          shared.webSockets += 1;
          throw new Error("the upstream WebSocket must not be constructed");
        }
      } as unknown as typeof WebSocket;
      return original;
    }),
    () => effect,
    (original) =>
      Effect.sync(() => {
        globalThis.WebSocket = original;
      }),
  );

const awaitCondition = (label: string, condition: () => boolean) =>
  Effect.gen(function* () {
    for (let turn = 0; turn < 500 && !condition(); turn += 1) yield* Effect.yieldNow;
    if (!condition()) return yield* Effect.die(new Error(`condition was not reached: ${label}`));
  });

const APP_ID = "0000000000000000";
const MAC_KEY = "A".repeat(43);
const ENVIRONMENT_ID = EnvironmentId.make("appshare-mac-1-node");
const isAppShareError = Schema.is(AppShareConnection.AppShareError);

// The registry records a blocked `unsupported` failure and stops that
// supervisor, so subscribe while the environment is disabled, then re-enable
// it: the blocked state is delivered on the live subscription.
const awaitLiveState = (
  registry: EnvironmentRegistry.EnvironmentRegistry["Service"],
  predicate: (state: {
    readonly phase: string;
    readonly lastFailure: { readonly reason?: string } | null;
  }) => boolean,
) =>
  Effect.gen(function* () {
    const subscribed = yield* Deferred.make<void>();
    const waiting = yield* registry.stateChanges(ENVIRONMENT_ID).pipe(
      Stream.tap(() => Deferred.succeed(subscribed, undefined)),
      Stream.filter(predicate),
      Stream.runHead,
      Effect.map(Option.getOrThrow),
      Effect.forkChild,
    );
    yield* Deferred.await(subscribed);
    return waiting;
  });

const awaitBlockedUnsupported = (registry: EnvironmentRegistry.EnvironmentRegistry["Service"]) =>
  awaitLiveState(
    registry,
    (state) => state.phase === "blocked" && state.lastFailure?.reason === "unsupported",
  );

const resetRecorded = () => {
  shared.opens.length = 0;
  shared.requests.length = 0;
  shared.engineOps.length = 0;
  shared.log.length = 0;
  shared.webSockets = 0;
  shared.openWaiter = undefined;
  shared.probeWaiter = undefined;
  shared.lastSession = "";
  shared.wakeupSubscribers = 0;
  shared.deliveries.length = 0;
  shared.pairingAvailable = true;
  shared.scanCalls.length = 0;
  shared.scanReplyFor = undefined;
  shared.failNextRegister = false;
  shared.macReads = 0;
  shared.macsJson = JSON.stringify([{ peer: "mac-1-node", macId: APP_ID, name: "Studio" }]);
  shared.scanReply = JSON.stringify({
    ok: true,
    peer: "mac-1-node",
    appId: APP_ID,
    macKey: MAC_KEY,
    environmentId: ENVIRONMENT_ID,
  });
};

describe("mobile connection runtime", () => {
  it.effect(
    "pairs through onboarding and blocks the ordinary session without dialing or opening AppShare",
    () =>
      Effect.gen(function* () {
        resetRecorded();
        const scope = yield* Scope.make();
        const context = yield* Layer.buildWithScope(layerConnection, scope);
        const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
        const pairing = Context.get(context, AppShareConnection.AppSharePairing);
        const paired = yield* pairing.scan({ anchorTag: 42, copy: { cancel: "Cancel" } });
        // Only safe options cross to native: no QR payload, comparison code or answer.
        expect(shared.scanCalls).toEqual([{ anchorTag: 42, copy: { cancel: "Cancel" } }]);
        const registered = yield* ConnectionOnboarding.registerAppSharePairing(paired).pipe(
          Effect.provideService(EnvironmentRegistry.EnvironmentRegistry, registry),
        );
        expect(registered._tag).toBe("registered");
        yield* registry.setEnabled(ENVIRONMENT_ID, false);
        const blocked = yield* awaitBlockedUnsupported(registry);
        yield* registry.setEnabled(ENVIRONMENT_ID, true);
        yield* Fiber.join(blocked);

        // The host profile serves no T3 Code RPC session: no bridge dial and no
        // link open, so there is no probe and no session to close.
        expect(shared.engineOps).toEqual([]);
        expect(shared.opens).toEqual([]);
        expect(shared.requests).toEqual([]);
        expect(shared.log).toEqual([]);
        expect(shared.webSockets).toBe(0);

        yield* Scope.close(scope, Exit.void);
        expect(shared.log).toEqual([]);
      }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("keeps a blocked ordinary session from retrying on wakeups or an hour", () =>
    Effect.gen(function* () {
      resetRecorded();
      const scope = yield* Scope.make();
      const context = yield* Layer.buildWithScope(layerConnection, scope);
      const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
      yield* ConnectionOnboarding.registerAppSharePairing({
        peer: "mac-1-node",
        appId: APP_ID,
        macKey: MAC_KEY,
        environmentId: ENVIRONMENT_ID,
      }).pipe(Effect.provideService(EnvironmentRegistry.EnvironmentRegistry, registry));
      yield* registry.setEnabled(ENVIRONMENT_ID, false);
      const blocked = yield* awaitBlockedUnsupported(registry);
      yield* registry.setEnabled(ENVIRONMENT_ID, true);
      yield* Fiber.join(blocked);
      expect(shared.macReads).toBe(1);
      expect(shared.engineOps).toEqual([]);
      expect(shared.opens).toEqual([]);

      const wakeups = shared.wakeups as PubSub.PubSub<
        "application-active-long" | "network-changed"
      >;
      // Both consumers must be attached before the events are published.
      yield* awaitCondition("wakeup subscribers", () => shared.wakeupSubscribers >= 2);
      yield* PubSub.publish(wakeups, "application-active-long");
      yield* PubSub.publish(wakeups, "network-changed");
      yield* awaitCondition(
        "wakeup deliveries",
        () =>
          shared.deliveries.filter(
            (record) =>
              record.includes("application-active-long") && record.includes("network-changed"),
          ).length >= 2,
      );
      yield* TestClock.adjust("1 hour");
      // Wakeups and time do not re-read the saved record or reopen transport.
      expect(shared.macReads).toBe(1);
      expect(shared.engineOps).toEqual([]);
      expect(shared.opens).toEqual([]);

      // An explicit retry rechecks the saved record exactly once.
      yield* registry.setEnabled(ENVIRONMENT_ID, false);
      yield* Fiber.join(yield* awaitLiveState(registry, (state) => state.phase === "available"));
      const reblocked = yield* awaitBlockedUnsupported(registry);
      yield* registry.setEnabled(ENVIRONMENT_ID, true);
      yield* Fiber.join(reblocked);
      expect(shared.macReads).toBe(2);
      expect(shared.engineOps).toEqual([]);
      expect(shared.opens).toEqual([]);
      yield* Scope.close(scope, Exit.void);
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("settles overlapping sheets on their own anchor, not the first flight", () =>
    Effect.gen(function* () {
      resetRecorded();
      const gates = new Map<number, (reply: string) => void>();
      const presented: Array<number> = [];
      shared.scanReplyFor = (options) => {
        const tag = (options as { readonly anchorTag: number }).anchorTag;
        presented.push(tag);
        return new Promise<string>((resolve) => gates.set(tag, resolve));
      };
      const registry = yield* Effect.acquireRelease(
        Effect.sync(() => AtomRegistry.make()),
        (registry) => Effect.sync(() => registry.dispose()),
      );
      const first = runAtomCommand(
        registry,
        scanPairing,
        { anchorTag: 11, mountToken: "mount-a" },
        {
          reportFailure: false,
        },
      );
      const second = runAtomCommand(
        registry,
        scanPairing,
        { anchorTag: 22, mountToken: "mount-b" },
        {
          reportFailure: false,
        },
      );
      yield* awaitCondition("both anchors presented", () => gates.size === 2);
      // One shared flight would present only the first tag and hand its
      // result to both callers; each sheet owns its own anchor.
      expect(presented).toEqual([11, 22]);
      gates.get(11)!(shared.scanReply);
      gates.get(22)!(JSON.stringify({ ok: false, error: "busy" }));
      const firstResult = yield* Effect.promise(() => first);
      const secondResult = yield* Effect.promise(() => second);
      expect(firstResult._tag).toBe("Success");
      expect(secondResult._tag).toBe("Failure");
      if (secondResult._tag === "Failure") {
        const error = Cause.squash(secondResult.cause);
        expect(isAppShareError(error) ? error.code : undefined).toBe("busy");
      }
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("rejects a Mac ID the pin does not produce before any registration", () =>
    Effect.gen(function* () {
      resetRecorded();
      shared.scanReply = JSON.stringify({
        ok: true,
        peer: "mac-1-node",
        // The all-zero pin's Mac ID is sixteen zeroes.
        appId: "0123456789ABCDEF",
        macKey: MAC_KEY,
        environmentId: ENVIRONMENT_ID,
      });
      const scope = yield* Scope.make();
      const context = yield* Layer.buildWithScope(layerConnection, scope);
      const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
      const pairing = Context.get(context, AppShareConnection.AppSharePairing);
      const error = yield* pairing.scan().pipe(
        Effect.flatMap((paired) => ConnectionOnboarding.registerAppSharePairing(paired)),
        Effect.provideService(EnvironmentRegistry.EnvironmentRegistry, registry),
        Effect.flip,
      );
      expect(isAppShareError(error) ? error.code : undefined).toBe("invalid-reply");
      // The registration never ran: a lax decode would have saved here.
      expect((yield* SubscriptionRef.get(registry.entries)).size).toBe(0);
      yield* Scope.close(scope, Exit.void);
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("keeps a held flight from a remount that reuses the same tag", () =>
    Effect.gen(function* () {
      resetRecorded();
      const gates: Array<(reply: string) => void> = [];
      const presented: Array<{ tag: number; token: string | undefined }> = [];
      shared.scanReplyFor = (options) => {
        const { anchorTag, mountToken } = options as {
          readonly anchorTag: number;
          readonly mountToken?: string;
        };
        presented.push({ tag: anchorTag, token: mountToken });
        return new Promise<string>((resolve) => gates.push(resolve));
      };
      const registry = yield* Effect.acquireRelease(
        Effect.sync(() => AtomRegistry.make()),
        (registry) => Effect.sync(() => registry.dispose()),
      );
      const first = runAtomCommand(
        registry,
        scanPairing,
        { anchorTag: 33, mountToken: "mount-a" },
        { reportFailure: false },
      );
      yield* awaitCondition("first mount presented", () => gates.length === 1);
      // The first mount is still held; a replacement gets the same number.
      const second = runAtomCommand(
        registry,
        scanPairing,
        { anchorTag: 33, mountToken: "mount-b" },
        { reportFailure: false },
      );
      yield* awaitCondition("replacement presented", () => gates.length === 2);
      expect(presented).toEqual([
        { tag: 33, token: "mount-a" },
        { tag: 33, token: "mount-b" },
      ]);
      gates[0]!(shared.scanReply);
      gates[1]!(JSON.stringify({ ok: false, error: "busy" }));
      const firstResult = yield* Effect.promise(() => first);
      const secondResult = yield* Effect.promise(() => second);
      expect(firstResult._tag).toBe("Success");
      expect(secondResult._tag).toBe("Failure");
      if (secondResult._tag === "Failure") {
        const error = Cause.squash(secondResult.cause);
        expect(isAppShareError(error) ? error.code : undefined).toBe("busy");
      }
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect(
    "reads back a surviving record after a failed upsert instead of asserting absence",
    () =>
      Effect.gen(function* () {
        resetRecorded();
        const scope = yield* Scope.make();
        const context = yield* Layer.buildWithScope(layerConnection, scope);
        const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
        const provideRegistry = Effect.provideService(
          EnvironmentRegistry.EnvironmentRegistry,
          registry,
        );
        const paired = {
          peer: "mac-1-node",
          appId: APP_ID,
          macKey: MAC_KEY,
          environmentId: ENVIRONMENT_ID,
        };
        expect(
          yield* ConnectionOnboarding.registerAppSharePairing(paired).pipe(provideRegistry),
        ).toEqual({ _tag: "registered", environmentId: ENVIRONMENT_ID });
        shared.failNextRegister = true;
        expect(
          yield* ConnectionOnboarding.registerAppSharePairing(paired).pipe(provideRegistry),
        ).toEqual({ _tag: "partial", environmentId: ENVIRONMENT_ID });
        // A different Mac with no surviving record is honestly absent.
        shared.failNextRegister = true;
        const otherId = EnvironmentId.make("appshare-mac-2-node");
        expect(
          yield* ConnectionOnboarding.registerAppSharePairing({
            ...paired,
            peer: "mac-2-node",
            environmentId: otherId,
          }).pipe(provideRegistry),
        ).toEqual({ _tag: "not-added", environmentId: otherId });
        yield* Scope.close(scope, Exit.void);
      }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("fences a real scan admitted before its environment was removed", () =>
    Effect.gen(function* () {
      resetRecorded();
      const atomRegistry = yield* Effect.acquireRelease(
        Effect.sync(() => AtomRegistry.make()),
        (registry) => Effect.sync(() => registry.dispose()),
      );

      yield* provideAtomRuntime(
        atomRegistry,
        connectionAtomRuntime,
      )(
        Effect.gen(function* () {
          const registry = yield* EnvironmentRegistry.EnvironmentRegistry;

          // The first scan saves the Mac normally.
          expect(
            yield* scanPairing.run(atomRegistry, {
              anchorTag: 51,
              mountToken: "mount-fence-first",
            }),
          ).toEqual({ _tag: "registered", environmentId: ENVIRONMENT_ID });
          expect((yield* SubscriptionRef.get(registry.entries)).has(ENVIRONMENT_ID)).toBe(true);

          // The second scan is admitted, then the saved environment is removed
          // while its native screen is still open.
          let releaseScan: ((reply: string) => void) | undefined;
          shared.scanReplyFor = () =>
            new Promise<string>((resolve) => {
              releaseScan = resolve;
            });
          const scanning = yield* Effect.forkChild(
            scanPairing.run(atomRegistry, {
              anchorTag: 52,
              mountToken: "mount-fence-second",
            }),
          );
          yield* awaitCondition("second scan presented", () => releaseScan !== undefined);
          yield* registry.remove(ENVIRONMENT_ID);
          expect((yield* SubscriptionRef.get(registry.entries)).has(ENVIRONMENT_ID)).toBe(false);
          releaseScan!(shared.scanReply);

          // The scan was admitted before the removal, so its result is refused
          // and reported as the existing not-added outcome.
          expect(yield* Fiber.join(scanning)).toEqual({
            _tag: "not-added",
            environmentId: ENVIRONMENT_ID,
          });
          expect((yield* SubscriptionRef.get(registry.entries)).has(ENVIRONMENT_ID)).toBe(false);

          // A scan admitted after the removal is a deliberate re-add.
          shared.scanReplyFor = undefined;
          expect(
            yield* scanPairing.run(atomRegistry, {
              anchorTag: 53,
              mountToken: "mount-fence-third",
            }),
          ).toEqual({ _tag: "registered", environmentId: ENVIRONMENT_ID });
          expect((yield* SubscriptionRef.get(registry.entries)).has(ENVIRONMENT_ID)).toBe(true);
        }),
      );
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );
});
