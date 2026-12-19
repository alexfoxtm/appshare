import {
  type ConnectionCatalogEntry,
  type EnvironmentPresentation,
  PrimaryConnectionTarget,
  type PreparedConnection,
  RelayConnectionTarget,
} from "@t3tools/client-runtime/connection";
import { EnvironmentId, type ServerConfig } from "@t3tools/contracts";
import * as Option from "effect/Option";
import { Atom, AtomRegistry } from "effect/reactivity";
import { afterEach, beforeEach, describe, expect, it } from "vite-plus/test";

import {
  createRemoteEnvironmentProjectionAtoms,
  createSavedEnvironmentLabelsAtom,
} from "./remote-environment-projections";

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");
const OTHER_ENVIRONMENT_ID = EnvironmentId.make("environment-2");

const directTarget = (httpBaseUrl = "https://mac.example") =>
  new PrimaryConnectionTarget({
    environmentId: ENVIRONMENT_ID,
    label: "Mac",
    httpBaseUrl,
    wsBaseUrl: httpBaseUrl.replace(/^http/, "ws"),
  });

const relayTarget = () =>
  new RelayConnectionTarget({ environmentId: ENVIRONMENT_ID, label: "Mac" });

const catalogEntry = (target: ConnectionCatalogEntry["target"]): ConnectionCatalogEntry => ({
  target,
  profile: Option.none(),
  enabled: true,
});

const presentation = (
  overrides: Partial<EnvironmentPresentation> = {},
): EnvironmentPresentation => ({
  entry: catalogEntry(directTarget()),
  connection: { phase: "connected", error: null, traceId: null },
  serverConfig: null,
  refusedRouteIds: [],
  ...overrides,
});

const preparedConnection = (overrides: Partial<PreparedConnection> = {}): PreparedConnection => ({
  environmentId: ENVIRONMENT_ID,
  label: "Mac",
  httpBaseUrl: "https://mac.example",
  socketUrl: "",
  httpAuthorization: null,
  target: directTarget(),
  ...overrides,
});

const serverConfig = (hostname: string): ServerConfig =>
  ({ hostname, providers: [], issues: [] }) as unknown as ServerConfig;

function makeHarness() {
  const registry = AtomRegistry.make();
  const presentationAtom = Atom.make<EnvironmentPresentation | null>(null);
  const preparedConnectionAtom = Atom.make<Option.Option<PreparedConnection>>(Option.none());
  const serverConfigAtom = Atom.make<ServerConfig | null>(null);
  const atoms = createRemoteEnvironmentProjectionAtoms({
    presentationAtom: () => presentationAtom,
    preparedConnectionAtom: () => preparedConnectionAtom,
    serverConfigAtom: () => serverConfigAtom,
  });

  return {
    registry,
    savedConnection: () => registry.get(atoms.savedConnectionAtom(ENVIRONMENT_ID)),
    runtimeState: () => registry.get(atoms.runtimeStateAtom(ENVIRONMENT_ID)),
    showPresentation: (value: EnvironmentPresentation | null) =>
      registry.set(presentationAtom, value),
    usePreparedConnection: (value: PreparedConnection | null) =>
      registry.set(preparedConnectionAtom, value === null ? Option.none() : Option.some(value)),
    useServerConfig: (value: ServerConfig | null) => registry.set(serverConfigAtom, value),
    dispose: () => registry.dispose(),
  };
}

describe("createRemoteEnvironmentProjectionAtoms", () => {
  let harness: ReturnType<typeof makeHarness>;

  beforeEach(() => {
    harness = makeHarness();
  });

  afterEach(() => {
    harness.dispose();
  });

  describe("saved connection", () => {
    it("maps a direct target's display URL to the pairing, HTTP and websocket URLs", () => {
      harness.showPresentation(
        presentation({ entry: catalogEntry(directTarget("https://mac.example")) }),
      );

      expect(harness.savedConnection()).toEqual({
        environmentId: ENVIRONMENT_ID,
        environmentLabel: "Mac",
        pairingUrl: "https://mac.example",
        displayUrl: "https://mac.example",
        httpBaseUrl: "https://mac.example",
        wsBaseUrl: "wss://mac.example",
        bearerToken: null,
        authenticationMethod: "bearer",
      });

      harness.showPresentation(
        presentation({ entry: catalogEntry(directTarget("http://192.168.1.5:3000")) }),
      );

      expect(harness.savedConnection()).toMatchObject({
        displayUrl: "http://192.168.1.5:3000",
        pairingUrl: "http://192.168.1.5:3000",
        httpBaseUrl: "http://192.168.1.5:3000",
        wsBaseUrl: "ws://192.168.1.5:3000",
      });
    });

    it("takes the prepared connection's HTTP base URL and websocket origin", () => {
      harness.showPresentation(
        presentation({ entry: catalogEntry(directTarget("https://mac.example")) }),
      );
      harness.usePreparedConnection(
        preparedConnection({
          httpBaseUrl: "https://prepared.example",
          socketUrl: "wss://relay.example/socket",
        }),
      );

      expect(harness.savedConnection()).toMatchObject({
        httpBaseUrl: "https://prepared.example",
        wsBaseUrl: "wss://relay.example",
      });
    });

    it("keeps bearer authorization on a direct route", () => {
      harness.showPresentation(presentation());
      harness.usePreparedConnection(
        preparedConnection({ httpAuthorization: { _tag: "Bearer", token: "bearer-token" } }),
      );

      expect(harness.savedConnection()).toMatchObject({
        authenticationMethod: "bearer",
        bearerToken: "bearer-token",
      });
    });

    it("reads DPoP authorization on a relay route as relay-managed", () => {
      harness.showPresentation(presentation());
      harness.usePreparedConnection(
        preparedConnection({
          target: relayTarget(),
          httpAuthorization: {
            _tag: "Dpop",
            accessToken: "dpop-access-token",
            expiresAtEpochMs: 1,
          },
        }),
      );

      const saved = harness.savedConnection();
      expect(saved).toMatchObject({
        authenticationMethod: "dpop",
        relayManaged: true,
        dpopAccessToken: "dpop-access-token",
      });
      expect(saved?.bearerToken).toBeNull();
    });

    it("treats a relay target with no prepared connection as relay-managed DPoP", () => {
      harness.showPresentation(presentation({ entry: catalogEntry(relayTarget()) }));

      const saved = harness.savedConnection();
      expect(saved).toMatchObject({ authenticationMethod: "dpop", relayManaged: true });
      expect(saved?.bearerToken).toBeNull();
      expect(saved?.dpopAccessToken).toBeUndefined();
    });

    it("projects nothing without a presentation", () => {
      harness.showPresentation(null);

      expect(harness.savedConnection()).toBeNull();
      expect(harness.runtimeState()).toBeNull();
    });

    it("keeps the saved connection while the entry and prepared connection stay the same", () => {
      const entry = catalogEntry(directTarget());
      harness.showPresentation(presentation({ entry }));
      harness.usePreparedConnection(preparedConnection());

      const first = harness.savedConnection();
      expect(harness.savedConnection()).toBe(first);

      harness.showPresentation(presentation({ entry }));
      expect(harness.savedConnection()).toBe(first);

      harness.usePreparedConnection(preparedConnection({ httpBaseUrl: "https://next.example" }));
      const next = harness.savedConnection();
      expect(next).not.toBe(first);
      expect(next?.httpBaseUrl).toBe("https://next.example");
    });
  });

  describe("runtime state", () => {
    const connection: EnvironmentPresentation["connection"] = {
      phase: "connected",
      error: null,
      traceId: null,
    };

    it("maps the connection and keeps the same object while its fields and config are unchanged", () => {
      const config = serverConfig("mac.example");
      harness.showPresentation(presentation({ connection }));
      harness.useServerConfig(config);

      const first = harness.runtimeState();
      expect(first).toEqual({
        connectionState: "connected",
        connectionError: null,
        connectionErrorTraceId: null,
        serverConfig: config,
      });
      expect(harness.runtimeState()).toBe(first);

      harness.showPresentation(presentation({ connection: { ...connection } }));
      expect(harness.runtimeState()).toBe(first);
    });

    it("replaces the runtime state when a mapped field changes", () => {
      const config = serverConfig("mac.example");
      harness.showPresentation(presentation({ connection }));
      harness.useServerConfig(config);

      const readChange = (change: () => void) => {
        const previous = harness.runtimeState();
        change();
        const next = harness.runtimeState();
        expect(next).not.toBe(previous);
        return next;
      };

      const reconnecting = readChange(() =>
        harness.showPresentation(
          presentation({ connection: { ...connection, phase: "reconnecting" } }),
        ),
      );
      expect(reconnecting).toMatchObject({ connectionState: "reconnecting" });

      const failed = readChange(() =>
        harness.showPresentation(
          presentation({ connection: { ...connection, phase: "reconnecting", error: "boom" } }),
        ),
      );
      expect(failed).toMatchObject({ connectionState: "reconnecting", connectionError: "boom" });

      const traced = readChange(() =>
        harness.showPresentation(
          presentation({
            connection: {
              ...connection,
              phase: "reconnecting",
              error: "boom",
              traceId: "trace-1",
            },
          }),
        ),
      );
      expect(traced).toMatchObject({
        connectionState: "reconnecting",
        connectionError: "boom",
        connectionErrorTraceId: "trace-1",
      });

      const awaiting = readChange(() =>
        harness.showPresentation(
          presentation({
            connection: {
              ...connection,
              phase: "reconnecting",
              error: "boom",
              traceId: "trace-1",
              awaitingApproval: true,
            },
          }),
        ),
      );
      expect(awaiting).toMatchObject({ connectionAwaitingApproval: true });

      const nextConfig = serverConfig("other.example");
      const reconfigured = readChange(() => harness.useServerConfig(nextConfig));
      expect(reconfigured).toMatchObject({ serverConfig: nextConfig });
    });
  });
});

describe("createSavedEnvironmentLabelsAtom", () => {
  it("keeps the same map for the same labels and replaces it when one changes", () => {
    const catalogAtom = Atom.make<{
      entries: ReadonlyMap<EnvironmentId, { target: { label: string } }>;
    }>({
      entries: new Map([[ENVIRONMENT_ID, { target: { label: "Mac" } }]]),
    });
    const labelsAtom = createSavedEnvironmentLabelsAtom(catalogAtom);
    const registry = AtomRegistry.make();
    const read = (entries: Array<[EnvironmentId, { target: { label: string } }]>) => {
      registry.set(catalogAtom, { entries: new Map(entries) });
      return registry.get(labelsAtom);
    };

    const first = registry.get(labelsAtom);
    expect(first).toEqual(new Map([[ENVIRONMENT_ID, "Mac"]]));

    registry.set(catalogAtom, {
      entries: new Map([[ENVIRONMENT_ID, { target: { label: "Mac" } }]]),
    });
    expect(registry.get(labelsAtom)).toBe(first);

    const renamed = read([[ENVIRONMENT_ID, { target: { label: "Studio" } }]]);
    expect(renamed).not.toBe(first);
    expect(renamed).toEqual(new Map([[ENVIRONMENT_ID, "Studio"]]));

    const added = read([
      [ENVIRONMENT_ID, { target: { label: "Studio" } }],
      [OTHER_ENVIRONMENT_ID, { target: { label: "Other" } }],
    ]);
    expect(added).not.toBe(renamed);
    expect(added).toEqual(
      new Map([
        [ENVIRONMENT_ID, "Studio"],
        [OTHER_ENVIRONMENT_ID, "Other"],
      ]),
    );

    const removed = read([[OTHER_ENVIRONMENT_ID, { target: { label: "Other" } }]]);
    expect(removed).not.toBe(added);
    expect(removed).toEqual(new Map([[OTHER_ENVIRONMENT_ID, "Other"]]));

    registry.dispose();
  });
});
