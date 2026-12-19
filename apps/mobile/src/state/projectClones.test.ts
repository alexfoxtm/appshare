import {
  EnvironmentId,
  ProjectId,
  type ProjectCloneSnapshot,
  type ServerConfig,
} from "@t3tools/contracts";
import * as Cause from "effect/Cause";
import { Option } from "effect";
import { AsyncResult, Atom, AtomRegistry } from "effect/reactivity";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import { appAtomRegistry } from "./atom-registry";
import {
  environmentProjectCloneListAtom,
  useProjectClone,
  waitForHandoffClone,
} from "./projectClones";
import { serverEnvironment } from "./server";
import { sourceControlEnvironment } from "./sourceControl";

// The registry is faked so a test can emit a value the real registry would
// suppress (an AsyncResult identical to the one already cached) and count the
// subscription's one unsubscribe.
const harness = vi.hoisted(() => ({
  registry: null as unknown,
  emitted: new Map<object, unknown>(),
  listeners: new Map<object, Set<(value: unknown) => void>>(),
  subscriptions: 0,
  unsubscriptions: 0,
  refreshes: 0,
  onRefresh: null as (() => void) | null,
}));

vi.mock("./atom-registry", () => {
  const registry = () =>
    harness.registry as {
      get(atom: object): unknown;
      set(atom: object, value: unknown): void;
    };
  return {
    appAtomRegistry: {
      get: (atom: object) =>
        harness.emitted.has(atom) ? harness.emitted.get(atom) : registry().get(atom),
      set: (atom: object, value: unknown) => registry().set(atom, value),
      refresh: () => {
        harness.refreshes += 1;
        harness.onRefresh?.();
      },
      subscribe: (atom: object, listener: (value: unknown) => void) => {
        harness.subscriptions += 1;
        const listeners = harness.listeners.get(atom) ?? new Set();
        harness.listeners.set(atom, listeners);
        listeners.add(listener);
        return () => {
          if (listeners.delete(listener)) harness.unsubscriptions += 1;
        };
      },
      emit: (atom: object, value: unknown) => {
        harness.emitted.set(atom, value);
        for (const listener of harness.listeners.get(atom) ?? []) listener(value);
      },
    },
  };
});

vi.mock("./server", async () => {
  const { Atom } = await import("effect/reactivity");
  return {
    serverEnvironment: {
      configValueAtom: Atom.family((_environmentId: string) => Atom.make(null)),
    },
  };
});

vi.mock("./sourceControl", async () => {
  const { AsyncResult, Atom } = await import("effect/reactivity");
  const clones = Atom.family((_environmentId: string) => Atom.make(AsyncResult.initial()));
  return {
    sourceControlEnvironment: {
      projectClones: ({ environmentId }: { environmentId: string }) => clones(environmentId),
    },
  };
});

// useAtomValue is the only way to reach the module's private atoms from a test.
vi.mock("@effect/atom-react", async () => {
  const { appAtomRegistry } = await import("./atom-registry");
  const registry = appAtomRegistry as unknown as { get(atom: object): unknown };
  return { useAtomValue: (atom: object) => registry.get(atom) };
});

const ENV = EnvironmentId.make("env-1");
const PROJECT = ProjectId.make("project-1");
const OTHER_PROJECT = ProjectId.make("project-2");

const clone = (overrides: Partial<ProjectCloneSnapshot> = {}): ProjectCloneSnapshot => ({
  projectId: PROJECT,
  remoteUrl: "https://github.com/alexfoxtm/appshare.git",
  destinationPath: "/Users/dev/appshare",
  repository: null,
  phase: "done",
  stage: "checkout",
  percent: 100,
  detail: null,
  error: null,
  startedAt: "2026-12-19T00:00:00.000Z",
  endedAt: "2026-12-19T00:01:00.000Z",
  sequence: 1,
  ...overrides,
});

const failed = () => AsyncResult.fail(new Error("offline") as never);

const projectClonesAtom = () =>
  sourceControlEnvironment.projectClones({ environmentId: ENV, input: {} });
const serverConfigAtom = () => serverEnvironment.configValueAtom(ENV);
const connectServer = () => testRegistry.set(serverConfigAtom(), {} as ServerConfig);
const cloneList = () => testRegistry.get(environmentProjectCloneListAtom(ENV));
const projectClone = (projectId: ProjectId = PROJECT) =>
  useProjectClone({ environmentId: ENV, projectId });

interface TestRegistry {
  get<A>(atom: Atom.Atom<A>): A;
  set<A>(atom: Atom.Atom<A>, value: A): void;
  emit<A>(atom: Atom.Atom<A>, value: unknown): void;
}

const testRegistry = appAtomRegistry as unknown as TestRegistry;

// A resolved promise's callbacks run in a microtask, so an empty flush tells
// "not settled yet" from "settled".
const flush = () => new Promise<void>((resolve) => queueMicrotask(resolve));

const startWait = (projectId: ProjectId = PROJECT) => {
  const resolved = vi.fn();
  void waitForHandoffClone(ENV, projectId).then(resolved);
  return resolved;
};

let liveRegistry: ReturnType<typeof AtomRegistry.make>;

beforeEach(() => {
  liveRegistry = AtomRegistry.make();
  harness.registry = liveRegistry;
  harness.emitted.clear();
  harness.listeners.clear();
  harness.subscriptions = 0;
  harness.unsubscriptions = 0;
  harness.refreshes = 0;
  harness.onRefresh = null;
});

afterEach(() => {
  liveRegistry.dispose();
  harness.registry = null;
});

describe("waitForHandoffClone", () => {
  it("ignores the cached value on the first emission after the refresh", async () => {
    const cached = AsyncResult.success([clone({ phase: "done" })]);
    testRegistry.set(projectClonesAtom(), cached);
    const resolved = startWait();
    expect(harness.refreshes).toBe(1);

    // The stream re-emits what was cached before the refresh; it may even hold
    // the project, but it predates the server's registration.
    testRegistry.emit(projectClonesAtom(), cached);
    await flush();
    expect(resolved).not.toHaveBeenCalled();

    const fresh = clone({ sequence: 2 });
    testRegistry.emit(projectClonesAtom(), AsyncResult.success([fresh]));
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
    expect(resolved).toHaveBeenCalledWith(fresh);
  });

  it("never settles on a waiting or Initial result", async () => {
    const resolved = startWait();
    const atom = projectClonesAtom();

    testRegistry.emit(atom, AsyncResult.initial(true));
    testRegistry.emit(atom, AsyncResult.success([clone()], { waiting: true }));
    testRegistry.emit(atom, AsyncResult.fail(new Error("offline"), { waiting: true }));
    await flush();
    expect(resolved).not.toHaveBeenCalled();

    testRegistry.emit(atom, AsyncResult.success([clone()]));
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
  });

  it("settles a Failure with null", async () => {
    const resolved = startWait();
    testRegistry.emit(projectClonesAtom(), failed());
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
    expect(resolved).toHaveBeenCalledWith(null);
  });

  it("settles a success without the project with null", async () => {
    const resolved = startWait();
    testRegistry.emit(
      projectClonesAtom(),
      AsyncResult.success([clone({ projectId: OTHER_PROJECT })]),
    );
    await flush();
    expect(resolved).toHaveBeenCalledWith(null);
  });

  it("keeps waiting on a running clone and resolves the later non-running one", async () => {
    const resolved = startWait();
    const atom = projectClonesAtom();

    testRegistry.emit(atom, AsyncResult.success([clone({ phase: "running" })]));
    await flush();
    expect(resolved).not.toHaveBeenCalled();

    const done = clone({ phase: "done", sequence: 2 });
    testRegistry.emit(atom, AsyncResult.success([done]));
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
    expect(resolved).toHaveBeenCalledWith(done);
  });

  it("resolves and unsubscribes once; later emissions change nothing", async () => {
    const resolved = startWait();
    const atom = projectClonesAtom();

    testRegistry.emit(atom, failed());
    testRegistry.emit(atom, AsyncResult.success([clone()]));
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
    expect(resolved).toHaveBeenCalledWith(null);
    expect(harness.subscriptions).toBe(1);
    expect(harness.unsubscriptions).toBe(1);

    testRegistry.emit(atom, AsyncResult.success([clone({ sequence: 3 })]));
    await flush();
    expect(resolved).toHaveBeenCalledTimes(1);
    expect(harness.unsubscriptions).toBe(1);
  });

  it("settles on the refreshed value instead of the cached one", async () => {
    testRegistry.set(projectClonesAtom(), AsyncResult.success([clone({ phase: "running" })]));
    const done = clone({ phase: "done", sequence: 2 });
    harness.onRefresh = () => testRegistry.set(projectClonesAtom(), AsyncResult.success([done]));

    const resolved = startWait();
    await flush();
    expect(resolved).toHaveBeenCalledWith(done);
    expect(harness.unsubscriptions).toBe(1);
  });
});

describe("environmentProjectClonesAtom", () => {
  it("is an empty list without server config", () => {
    testRegistry.set(projectClonesAtom(), AsyncResult.success([clone()]));
    expect(cloneList()).toEqual([]);
    expect(projectClone()).toBeNull();
  });

  it("is an empty list on a subscription failure", () => {
    connectServer();
    testRegistry.set(projectClonesAtom(), failed());
    expect(cloneList()).toEqual([]);
    expect(projectClone()).toBeNull();
  });

  it("is an empty list on a failure that still carries a previous success", () => {
    connectServer();
    testRegistry.set(
      projectClonesAtom(),
      AsyncResult.failureWithPrevious(Cause.fail(new Error("offline") as never), {
        previous: Option.some(AsyncResult.success([clone()])),
      }) as never,
    );
    expect(cloneList()).toEqual([]);
    expect(projectClone()).toBeNull();
  });

  it("is pending while the stream has no value", () => {
    connectServer();
    testRegistry.set(projectClonesAtom(), AsyncResult.initial());
    expect(cloneList()).toEqual([]);
    expect(projectClone()).toBe("pending");
  });

  it("keeps the last clones while the stream refreshes", () => {
    connectServer();
    const current = clone({ phase: "running", sequence: 2 });
    testRegistry.set(projectClonesAtom(), AsyncResult.success([current], { waiting: true }));
    expect(cloneList()).toEqual([current]);
    expect(projectClone()).toBe(current);
  });
});

describe("environmentProjectCloneListAtom", () => {
  it("keeps real clones in their order", () => {
    connectServer();
    const second = clone({ projectId: OTHER_PROJECT, sequence: 2 });
    const first = clone({ projectId: PROJECT, sequence: 1 });
    testRegistry.set(projectClonesAtom(), AsyncResult.success([second, first]));
    expect(cloneList()).toEqual([second, first]);
  });
});

describe("projectCloneAtom", () => {
  it("is null for a malformed scoped key", () => {
    connectServer();
    testRegistry.set(projectClonesAtom(), AsyncResult.success([clone()]));
    // "env-1:" has no project id after the separator, which parseScopedProjectKey rejects.
    expect(projectClone("" as ProjectId)).toBeNull();
  });

  it("is the matching clone by project id", () => {
    connectServer();
    const other = clone({ projectId: OTHER_PROJECT, sequence: 2 });
    const match = clone({ projectId: PROJECT, sequence: 1 });
    testRegistry.set(projectClonesAtom(), AsyncResult.success([other, match]));
    expect(projectClone()).toBe(match);
  });

  it("is null when the project is absent", () => {
    connectServer();
    testRegistry.set(
      projectClonesAtom(),
      AsyncResult.success([clone({ projectId: OTHER_PROJECT })]),
    );
    expect(projectClone()).toBeNull();
  });

  it("is null without a ref", () => {
    expect(useProjectClone(null)).toBeNull();
  });
});
