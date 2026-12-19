// @vitest-environment jsdom
/**
 * The link and refresh selection rules of peerLinks.ts: which machines the
 * linked list shows, and when the server is asked again for names it lacks.
 */

import { act, createElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { Atom, AtomRegistry } from "effect/reactivity";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";
import type { EnvironmentId } from "@t3tools/contracts";
import { RegistryContext } from "@effect/atom-react";

import { useLinkableMachines, useLinkedEnvironments } from "./peerLinks";
import {
  connectedEnvironmentIdsAtom,
  environmentIdentitiesAtom,
  environmentPresentations,
} from "./presentation";
import { relayEnvironmentDiscovery } from "./relay";

const shared = vi.hoisted(() => ({
  namesCalls: [] as Array<{ environmentId: string; input: object }>,
  listCalls: [] as Array<{ environmentId: string; input: object }>,
  queryCalls: [] as unknown[],
  linksByEnvironment: new Map<string, ReadonlyArray<unknown>>(),
  listByEnvironment: new Map<string, ReadonlyArray<unknown>>(),
  refreshCalls: [] as Array<{ environmentId: string; wanted: ReadonlyArray<string> }>,
  linkableCalls: [] as unknown[],
  environments: [] as ReadonlyArray<unknown>,
  refreshDiscovery: vi.fn(),
}));

vi.mock("../connection/runtime", () => ({ connectionAtomRuntime: {} }));

vi.mock("@t3tools/client-runtime/state/peerLinks", () => ({
  createPeerLinkEnvironmentAtoms: () => ({
    names: (args: { environmentId: string; input: object }) => {
      shared.namesCalls.push(args);
      return { kind: "names", environmentId: args.environmentId };
    },
    list: (args: { environmentId: string; input: object }) => {
      shared.listCalls.push(args);
      return { kind: "list", environmentId: args.environmentId };
    },
    refreshNamesLacking: (
      _registry: unknown,
      environmentId: string,
      wanted: ReadonlyArray<string>,
    ) => {
      shared.refreshCalls.push({ environmentId, wanted: [...wanted] });
    },
  }),
}));

vi.mock("@t3tools/client-runtime/link-request", () => ({
  offersLinkedEnvironments: (config: { peerLinks?: boolean } | null | undefined) =>
    config?.peerLinks === true,
  linkedEnvironmentNames: (input: {
    links: ReadonlyArray<{ environmentId: string; label: string }>;
    environments: ReadonlyArray<{ environmentId: string; label: string }>;
  }) => {
    const names = new Map(
      input.environments.map((environment) => [environment.environmentId, environment.label]),
    );
    return new Map(
      input.links.map((link) => [link.environmentId, names.get(link.environmentId) ?? link.label]),
    );
  },
  linkableMachines: (input: unknown) => {
    shared.linkableCalls.push(input);
    return [{ environmentId: "machine" }];
  },
}));

vi.mock("./query", () => ({
  useEnvironmentQuery: (query: { kind: string; environmentId: string } | null) => {
    shared.queryCalls.push(query);
    if (query === null) return { data: undefined };
    const links = (
      query.kind === "names" ? shared.linksByEnvironment : shared.listByEnvironment
    ).get(query.environmentId);
    return { data: links === undefined ? undefined : { links } };
  },
}));

vi.mock("./use-atom-command", () => ({
  useAtomCommand: () => shared.refreshDiscovery,
}));

vi.mock("./relay", async () => {
  const { Atom } = await import("effect/reactivity");
  return {
    relayEnvironmentDiscovery: {
      stateValueAtom: Atom.make({ environments: new Map(), refreshing: false }),
      refresh: { label: "relay-environment-discovery:refresh" },
    },
  };
});

vi.mock("./environments", () => ({
  useEnvironments: () => ({ environments: shared.environments }),
}));

vi.mock("./presentation", async () => {
  const { Atom } = await import("effect/reactivity");
  return {
    environmentPresentations: {
      presentationAtom: Atom.family((_environmentId: string) =>
        Atom.make<{ serverConfig?: { peerLinks?: boolean } } | null>(null),
      ),
    },
    environmentIdentitiesAtom: Atom.make<ReadonlyArray<{ environmentId: string; label: string }>>(
      [],
    ),
    connectedEnvironmentIdsAtom: Atom.make<ReadonlyArray<string>>([]),
  };
});

const env = (id: string) => id as EnvironmentId;

const SELF = env("env-self");
const OTHER = env("env-other");
const THIRD = env("env-third");
const FOURTH = env("env-fourth");
const UNKNOWN = env("env-unknown");

interface PresentationLike {
  readonly serverConfig?: { readonly peerLinks?: boolean } | null;
}

interface IdentityLike {
  readonly environmentId: EnvironmentId;
  readonly label: string;
}

interface DiscoveryLike {
  readonly environments: ReadonlyMap<string, unknown>;
  readonly refreshing: boolean;
}

const writable = <A>(atom: Atom.Atom<A>) => atom as unknown as Atom.Writable<A, A>;
const presentation = (environmentId: EnvironmentId, offers: boolean) =>
  writable(environmentPresentations.presentationAtom(environmentId)) as unknown as Atom.Writable<
    PresentationLike | null,
    PresentationLike | null
  >;
const identitiesAtom = environmentIdentitiesAtom as unknown as Atom.Writable<
  ReadonlyArray<IdentityLike>,
  ReadonlyArray<IdentityLike>
>;
const connectedAtom = connectedEnvironmentIdsAtom as unknown as Atom.Writable<
  ReadonlyArray<EnvironmentId>,
  ReadonlyArray<EnvironmentId>
>;
const discoveryAtom = relayEnvironmentDiscovery.stateValueAtom as unknown as Atom.Writable<
  DiscoveryLike,
  DiscoveryLike
>;

function mount<T>(
  useHook: () => T,
  prepare?: (registry: AtomRegistry.AtomRegistry) => void,
): {
  readonly registry: AtomRegistry.AtomRegistry;
  readonly read: () => T;
  readonly renders: () => number;
  readonly set: <A>(atom: Atom.Atom<A>, value: A) => void;
  readonly [Symbol.dispose]: () => void;
} {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const registry = AtomRegistry.make();
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  const seen: T[] = [];
  function Probe(): ReactNode {
    seen.push(useHook());
    return null;
  }
  prepare?.(registry);
  act(() => {
    root.render(createElement(RegistryContext.Provider, { value: registry }, createElement(Probe)));
  });
  return {
    registry,
    read: () => seen.at(-1) as T,
    renders: () => seen.length,
    set: <A>(atom: Atom.Atom<A>, value: A) => {
      act(() => registry.set(writable(atom), value));
    },
    [Symbol.dispose]: () => {
      act(() => root.unmount());
      host.remove();
    },
  };
}

beforeEach(() => {
  shared.namesCalls.length = 0;
  shared.listCalls.length = 0;
  shared.queryCalls.length = 0;
  shared.linksByEnvironment.clear();
  shared.listByEnvironment.clear();
  shared.refreshCalls.length = 0;
  shared.linkableCalls.length = 0;
  shared.environments = [];
  shared.refreshDiscovery.mockClear();
});

describe("useLinkedEnvironments", () => {
  it("reads no names and returns an empty map without an environment", () => {
    using harness = mount(() => useLinkedEnvironments(null));

    expect(shared.namesCalls).toEqual([]);
    expect(shared.queryCalls).toEqual([null]);
    expect(harness.read()).toEqual(new Map());
  });

  it("reads no names and shows nothing when the environment offers no links, even with link rows", () => {
    shared.linksByEnvironment.set(SELF, [{ environmentId: OTHER, label: "Other Mac" }]);
    using harness = mount(
      () => useLinkedEnvironments(SELF),
      (registry) => registry.set(presentation(SELF, false), { serverConfig: {} }),
    );

    expect(shared.namesCalls).toEqual([]);
    expect(shared.queryCalls).toEqual([null]);
    expect(harness.read()).toEqual(new Map());
  });

  it("queries the names for an offering environment and maps rows through the identities", () => {
    shared.linksByEnvironment.set(SELF, [
      { environmentId: OTHER, label: "other-host" },
      { environmentId: THIRD, label: "third-host" },
      { environmentId: UNKNOWN, label: "Unknown Host" },
    ]);
    using harness = mount(
      () => useLinkedEnvironments(SELF),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(identitiesAtom, [
          { environmentId: OTHER, label: "My Mac" },
          { environmentId: THIRD, label: "Third Mac" },
        ]);
      },
    );

    expect(shared.namesCalls).toEqual([{ environmentId: SELF, input: {} }]);
    expect(harness.read()).toEqual(
      new Map([
        [OTHER, "My Mac"],
        [THIRD, "Third Mac"],
        [UNKNOWN, "Unknown Host"],
      ]),
    );
  });

  it("returns an empty map when the names answer has no link rows", () => {
    using noRows = mount(
      () => useLinkedEnvironments(SELF),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(identitiesAtom, [{ environmentId: OTHER, label: "My Mac" }]);
        registry.set(connectedAtom, []);
      },
    );
    expect(noRows.read()).toEqual(new Map());

    shared.linksByEnvironment.set(SELF, []);
    using emptyRows = mount(
      () => useLinkedEnvironments(SELF),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(identitiesAtom, [{ environmentId: OTHER, label: "My Mac" }]);
      },
    );
    expect(emptyRows.read()).toEqual(new Map());
  });

  it("deduplicates, sorts and excludes the queried environment, refreshing only the wanted ids it is not connected to", () => {
    using harness = mount(
      () => useLinkedEnvironments(SELF, [FOURTH, THIRD, THIRD, SELF, FOURTH]),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(connectedAtom, [THIRD]);
      },
    );

    expect(shared.refreshCalls).toEqual([{ environmentId: SELF, wanted: [FOURTH] }]);
    expect(harness.read()).toEqual(new Map());
  });

  it("sorts two missing wanted ids before refreshing, even when they are passed in reverse", () => {
    using harness = mount(
      () => useLinkedEnvironments(SELF, [THIRD, OTHER]),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(connectedAtom, [FOURTH]);
      },
    );

    expect(shared.refreshCalls).toEqual([{ environmentId: SELF, wanted: [OTHER, THIRD] }]);
    void harness;
  });

  it("does not refresh when every wanted environment is connected", () => {
    mount(
      () => useLinkedEnvironments(SELF, [OTHER, THIRD]),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(connectedAtom, [THIRD, OTHER, FOURTH]);
      },
    );

    expect(shared.refreshCalls).toEqual([]);
  });

  it("keeps the refresh key on the disconnected subset through unrelated host churn", () => {
    using harness = mount(
      () => useLinkedEnvironments(SELF, [OTHER, THIRD]),
      (registry) => {
        registry.set(presentation(SELF, true), { serverConfig: { peerLinks: true } });
        registry.set(connectedAtom, [OTHER]);
      },
    );
    expect(shared.refreshCalls).toEqual([{ environmentId: SELF, wanted: [THIRD] }]);
    const rendersAfterMount = harness.renders();

    // A host that is not wanted becomes connected: the selected subset is unchanged.
    harness.set(connectedAtom, [OTHER, FOURTH]);
    expect(shared.refreshCalls).toHaveLength(1);
    expect(harness.renders()).toBe(rendersAfterMount);

    // The last missing machine connects: the key empties and the effect has nothing to ask for.
    harness.set(connectedAtom, [OTHER, THIRD, FOURTH]);
    expect(shared.refreshCalls).toHaveLength(1);
  });
});

describe("useLinkableMachines", () => {
  const refreshCount = (state: DiscoveryLike, enabled: boolean): number => {
    shared.refreshDiscovery.mockClear();
    using harness = mount(
      () => useLinkableMachines(SELF, enabled),
      (registry) => registry.set(discoveryAtom, state),
    );
    void harness;
    return shared.refreshDiscovery.mock.calls.length;
  };

  it("refreshes discovery on open only when nothing was discovered and none is running", () => {
    const idleEmpty: DiscoveryLike = { environments: new Map(), refreshing: false };

    expect(refreshCount(idleEmpty, true)).toBe(1);
    expect(refreshCount({ environments: new Map([["mac-a", {}]]), refreshing: false }, true)).toBe(
      0,
    );
    expect(refreshCount({ environments: new Map(), refreshing: true }, true)).toBe(0);
    expect(refreshCount(idleEmpty, false)).toBe(0);
  });

  it("queries the links only while enabled and hands the picker its rows", () => {
    const links = [{ environmentId: OTHER, status: "reachable", label: "Other Mac" }];
    const connect = new Map([["mac-a", { environment: { environmentId: "mac-a" } }]]);
    shared.environments = [{ environmentId: OTHER }];
    shared.listByEnvironment.set(SELF, links);

    using harness = mount(
      () => useLinkableMachines(SELF, true),
      (registry) => registry.set(discoveryAtom, { environments: connect, refreshing: false }),
    );

    expect(shared.listCalls).toEqual([{ environmentId: SELF, input: {} }]);
    expect(shared.linkableCalls.at(-1)).toEqual({
      environments: shared.environments,
      threadEnvironmentId: SELF,
      links,
      connect,
    });

    shared.listCalls.length = 0;
    mount(
      () => useLinkableMachines(SELF, false),
      (registry) => registry.set(discoveryAtom, { environments: connect, refreshing: false }),
    );

    expect(shared.listCalls).toEqual([]);
    expect(shared.linkableCalls.at(-1)).toMatchObject({ links: [], connect });
    void harness;
  });

  it("hands the picker an empty link list when the list has no rows", () => {
    mount(() => useLinkableMachines(SELF, true));

    expect(shared.listCalls).toEqual([{ environmentId: SELF, input: {} }]);
    expect(shared.linkableCalls.at(-1)).toMatchObject({ links: [], connect: new Map() });
  });
});
