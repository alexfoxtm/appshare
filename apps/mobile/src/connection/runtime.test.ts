import { EnvironmentId } from "@t3tools/contracts";
import {
  AppShareConnection,
  ConnectionOnboarding,
  EnvironmentRegistry,
} from "@t3tools/client-runtime/connection";
import type { ConnectionTarget } from "@t3tools/client-runtime/connection";
import { describe, expect, it } from "@effect/vitest";
import { vi } from "vite-plus/test";
import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as PubSub from "effect/PubSub";
import * as Scope from "effect/Scope";
import * as Stream from "effect/Stream";
import * as SubscriptionRef from "effect/SubscriptionRef";
import * as TestClock from "effect/testing/TestClock";

import { layerConnection } from "./runtime";

type Waiter = { readonly promise: Promise<void>; readonly resolve: () => void };

const makeWaiter = (): Waiter => {
  let resolve!: () => void;
  const promise = new Promise<void>((done) => {
    resolve = done;
  });
  return { promise, resolve };
};

const shared = vi.hoisted(() => ({
  opens: [] as Array<string>,
  requests: [] as Array<string>,
  log: [] as Array<string>,
  webSockets: 0,
  dialPort: 50123,
  openMacKey: "key-1",
  openWaiter: undefined as Waiter | undefined,
  probeWaiter: undefined as Waiter | undefined,
  wakeups: undefined as unknown,
  lastSession: "",
  wakeupSubscribers: 0,
  deliveries: [] as Array<Array<string>>,
  scanCalls: [] as Array<unknown>,
  scanReply: JSON.stringify({
    ok: true,
    peer: "mac-1-node",
    appId: "app-1",
    macKey: "key-1",
    environmentId: "environment-1",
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
        isPairingAvailable: () => true,
        scanAndPair: async (options: unknown) => {
          shared.scanCalls.push(options);
          return shared.scanReply;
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
    SubscriptionRef,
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
    import("effect/SubscriptionRef"),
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
        Ref.update(targets, (current) => [
          ...current.filter((target) => target.environmentId !== registration.target.environmentId),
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
      Layer.mock(Persistence.EnvironmentCacheStore, {}),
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
  const [Layer, BackgroundActivity] = await Promise.all([
    import("effect/Layer"),
    import("@t3tools/client-runtime/rpc").then((m) => m.BackgroundActivity),
  ]);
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

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");
const SCAN_SUCCESS = shared.scanReply;

const awaitState = (
  registry: EnvironmentRegistry.EnvironmentRegistry["Service"],
  predicate: (state: {
    readonly phase: string;
    readonly stage: string | null;
    readonly attempt: number;
    readonly lastFailure: { readonly _tag: string; readonly reason?: string } | null;
  }) => boolean,
) =>
  registry.stateChanges(ENVIRONMENT_ID).pipe(
    Stream.filter((state) => predicate(state)),
    Stream.runHead,
    Effect.map(Option.getOrThrow),
  );

const resetRecorded = () => {
  shared.opens.length = 0;
  shared.requests.length = 0;
  shared.log.length = 0;
  shared.webSockets = 0;
  shared.openWaiter = undefined;
  shared.probeWaiter = undefined;
  shared.lastSession = "";
  shared.wakeupSubscribers = 0;
  shared.deliveries.length = 0;
  shared.scanCalls.length = 0;
  shared.scanReply = SCAN_SUCCESS;
};

describe("mobile connection runtime", () => {
  it.effect(
    "pairs through onboarding, opens AppShare once and closes the session before the engine",
    () =>
      Effect.gen(function* () {
        resetRecorded();
        shared.openMacKey = "key-1";
        const scope = yield* Scope.make();
        const context = yield* Layer.buildWithScope(layerConnection, scope);
        const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
        const pairing = Context.get(context, AppShareConnection.AppSharePairing);
        const paired = yield* pairing.scan({
          selectedPeer: "mac-1-node",
          copy: { cancel: "Cancel" },
        });
        // Only safe options cross to native: no QR payload, comparison code or answer.
        expect(shared.scanCalls).toEqual([
          { selectedPeer: "mac-1-node", copy: { cancel: "Cancel" } },
        ]);
        yield* ConnectionOnboarding.registerAppSharePairing(paired).pipe(
          Effect.provideService(EnvironmentRegistry.EnvironmentRegistry, registry),
        );
        yield* awaitState(registry, (state) => state.phase === "connected");

        // The probe starts only from a connected-session signal.
        shared.probeWaiter = makeWaiter();
        yield* awaitCondition("wakeup subscribers", () => shared.wakeupSubscribers >= 2);
        yield* PubSub.publish(
          shared.wakeups as PubSub.PubSub<"application-active-long">,
          "application-active-long",
        );
        yield* Effect.promise(() => shared.probeWaiter!.promise);

        expect(shared.opens).toHaveLength(1);
        const body = JSON.parse(shared.opens[0]!) as {
          proof: Array<number>;
          port: number;
          appId: string;
          macKey: string;
        };
        expect(body.proof).toEqual(Array.from({ length: 32 }, () => 0xab));
        expect(body.port).toBe(shared.dialPort);
        expect(body.appId).toBe("app-1");
        expect(body.macKey).toBe("key-1");
        expect(shared.requests).toContain("server.probe");
        expect(shared.webSockets).toBe(0);
        expect(shared.log).toEqual(["open"]);

        yield* Scope.close(scope, Exit.void);
        expect(shared.log).toEqual(["open", "session:s1", "engine:bridge-1"]);
      }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("holds a wrong key across wakeups and an hour, then retries explicitly", () =>
    Effect.gen(function* () {
      resetRecorded();
      shared.openMacKey = "other-key";
      const scope = yield* Scope.make();
      const context = yield* Layer.buildWithScope(layerConnection, scope);
      const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
      yield* ConnectionOnboarding.registerAppSharePairing({
        peer: "mac-1-node",
        appId: "app-1",
        macKey: "key-1",
        environmentId: "environment-1",
      }).pipe(Effect.provideService(EnvironmentRegistry.EnvironmentRegistry, registry));
      yield* awaitState(
        registry,
        (state) => state.phase === "blocked" && state.lastFailure?.reason === "identity",
      );
      expect(shared.log).toEqual(["open", "session:s1", "engine:bridge-1"]);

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
      expect(shared.opens).toHaveLength(1);

      shared.openWaiter = makeWaiter();
      yield* registry.retryNow(ENVIRONMENT_ID);
      yield* Effect.promise(() => shared.openWaiter!.promise);
      expect(shared.opens).toHaveLength(2);
      yield* Scope.close(scope, Exit.void);
      shared.openMacKey = "key-1";
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );

  it.effect("surfaces a refused native scan without saving an environment", () =>
    Effect.gen(function* () {
      resetRecorded();
      shared.scanReply = JSON.stringify({ ok: false, error: "pairing-unavailable" });
      const scope = yield* Scope.make();
      const context = yield* Layer.buildWithScope(layerConnection, scope);
      const registry = Context.get(context, EnvironmentRegistry.EnvironmentRegistry);
      const pairing = Context.get(context, AppShareConnection.AppSharePairing);
      const error = yield* pairing.scan().pipe(Effect.flip);
      expect(error.code).toBe("pairing-unavailable");
      // No synthetic success: a refused scan saved nothing.
      expect((yield* SubscriptionRef.get(registry.entries)).size).toBe(0);
      yield* Scope.close(scope, Exit.void);
    }).pipe(withWebSocketSpy, Effect.provide(TestClock.layer())),
  );
});
