/**
 * Session scope grants and denials: every read/operate gate asks these helpers
 * whether the host's session grants a scope, so a failure must never read as a
 * grant and a pending answer must never read as a denial.
 */

import * as NodeModule from "node:module";
import {
  AuthOrchestrationOperateScope,
  AuthOrchestrationReadScope,
  EnvironmentId,
  EnvironmentScopeRequiredError,
  type AuthEnvironmentScope,
  type AuthSessionState,
} from "@t3tools/contracts";
import * as Cause from "effect/Cause";
import * as Option from "effect/Option";
import { AsyncResult, Atom } from "effect/reactivity";
import { act, createElement, type ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

vi.mock("../connection/runtime", () => ({ connectionAtomRuntime: {} }));

vi.mock("./atom-registry", async () => {
  const { AtomRegistry } = await import("effect/reactivity");
  return { appAtomRegistry: AtomRegistry.make() };
});

// The session source is the connection runtime; stub it with writable atoms so
// each test can put the host's answer in place. `sessionDeniesScope` stays real.
vi.mock("@t3tools/client-runtime/state/session", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@t3tools/client-runtime/state/session")>();
  const { AsyncResult, Atom } = await import("effect/reactivity");
  const Option = await import("effect/Option");
  return {
    ...actual,
    createEnvironmentSessionAtoms: () => ({
      sessionStateAtom: Atom.family((_: string) => Atom.make(AsyncResult.initial())),
      preparedConnectionValueAtom: Atom.family((_: string) => Atom.make(Option.none())),
    }),
  };
});

import { RegistryContext } from "@effect/atom-react";

import { appAtomRegistry } from "./atom-registry";
import {
  environmentSession,
  readEnvironmentScope,
  readEnvironmentScopeDenied,
  sessionHasScope,
  useEnvironmentScope,
  useEnvironmentScopeDenied,
  useEnvironmentsWithScope,
  usePreparedConnection,
} from "./session";

const GRANTED_SCOPE = AuthOrchestrationReadScope;
const OTHER_SCOPE = AuthOrchestrationOperateScope;

let environmentCount = 0;
const newEnvironment = (): EnvironmentId =>
  EnvironmentId.make(`session-test-${++environmentCount}`);

function session(
  permissions: ReadonlyArray<AuthEnvironmentScope>,
  authenticated = true,
): AuthSessionState {
  return {
    authenticated,
    auth: {
      policy: "loopback-browser",
      bootstrapMethods: [],
      sessionMethods: [],
      sessionCookieName: "session",
    },
    scopes: [],
    permissions,
  };
}

type SessionResult = AsyncResult.AsyncResult<AuthSessionState, Error>;

const granting = (): SessionResult => AsyncResult.success(session([GRANTED_SCOPE]));
const denying = (): SessionResult => AsyncResult.success(session([OTHER_SCOPE]));
const pending = (waiting = false): SessionResult => AsyncResult.initial(waiting);
const failed = (): SessionResult =>
  AsyncResult.failure<AuthSessionState, Error>(Cause.fail(new Error("offline")));
const failedAfterGrant = (): SessionResult =>
  AsyncResult.failureWithPrevious<AuthSessionState, Error>(Cause.fail(new Error("offline")), {
    previous: Option.some(granting()),
  });
const rejected = (): SessionResult =>
  AsyncResult.failure(
    Cause.fail(
      new EnvironmentScopeRequiredError({
        code: "insufficient_scope",
        requiredScope: GRANTED_SCOPE,
        traceId: "trace-session-test",
      }),
    ),
  );

type SessionAtom = Atom.Writable<SessionResult, SessionResult>;

const sessionStateAtom = (environmentId: EnvironmentId): SessionAtom =>
  environmentSession.sessionStateAtom(environmentId) as unknown as SessionAtom;

function setSession(environmentId: EnvironmentId, result: SessionResult): void {
  appAtomRegistry.set(sessionStateAtom(environmentId), result);
}

const { createRoot } = NodeModule.createRequire(import.meta.url)("react-dom/client") as {
  createRoot(container: Element): {
    render(children: ReactNode): void;
    unmount(): void;
  };
};

let root: ReturnType<typeof createRoot>;
let mounted = false;

function renderHook<T>(hook: () => T): T {
  let view!: T;
  function Probe() {
    view = hook();
    return null;
  }
  act(() => {
    root.render(
      createElement(RegistryContext.Provider, { value: appAtomRegistry }, createElement(Probe)),
    );
  });
  mounted = true;
  return view;
}

beforeEach(() => {
  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  root = createRoot(container as unknown as HTMLElement);
});

afterEach(async () => {
  if (mounted) await act(() => root.unmount());
  mounted = false;
  vi.unstubAllGlobals();
});

describe("sessionHasScope", () => {
  it("is false for a failure even when a granted session value is inside it", () => {
    const result = failedAfterGrant();

    // The session is really there for `getOrElse` consumers...
    expect(AsyncResult.getOrElse(result, () => null)).toEqual(session([GRANTED_SCOPE]));
    // ...but a failure is never a grant.
    expect(sessionHasScope(result, GRANTED_SCOPE)).toBe(false);
  });

  it("is false when the result holds no session yet", () => {
    for (const waiting of [false, true]) {
      const result = pending(waiting);
      expect(AsyncResult.getOrElse(result, () => null)).toBeNull();
      expect(sessionHasScope(result, GRANTED_SCOPE)).toBe(false);
      expect(sessionHasScope(result, OTHER_SCOPE)).toBe(false);
    }
  });

  it("is true only when the session grants that scope", () => {
    const result = granting();
    expect(sessionHasScope(result, GRANTED_SCOPE)).toBe(true);
    expect(sessionHasScope(result, OTHER_SCOPE)).toBe(false);
  });

  it("is false for a session that grants nothing", () => {
    expect(sessionHasScope(AsyncResult.success(session([])), GRANTED_SCOPE)).toBe(false);
    expect(
      sessionHasScope(AsyncResult.success(session([GRANTED_SCOPE], false)), GRANTED_SCOPE),
    ).toBe(false);
  });
});

describe("useEnvironmentScope", () => {
  it("reads the empty state for a null environment and the environment's session otherwise", () => {
    const environmentId = newEnvironment();
    setSession(environmentId, granting());

    expect(renderHook(() => useEnvironmentScope(null, GRANTED_SCOPE))).toBe(false);
    expect(renderHook(() => useEnvironmentScope(environmentId, GRANTED_SCOPE))).toBe(true);
    expect(renderHook(() => useEnvironmentScope(environmentId, OTHER_SCOPE))).toBe(false);
  });

  it("returns false, never true, while pending", () => {
    for (const waiting of [false, true]) {
      const environmentId = newEnvironment();
      setSession(environmentId, pending(waiting));
      expect(renderHook(() => useEnvironmentScope(environmentId, GRANTED_SCOPE))).toBe(false);
    }
  });

  it("returns false for a failure even when a granted session is inside it", () => {
    const environmentId = newEnvironment();
    setSession(environmentId, failedAfterGrant());
    expect(renderHook(() => useEnvironmentScope(environmentId, GRANTED_SCOPE))).toBe(false);
  });
});

describe("useEnvironmentScopeDenied", () => {
  it("is false while pending or for a failure that is not a rejection", () => {
    for (const [label, result] of [
      ["pending", pending()],
      ["waiting", pending(true)],
      ["network failure", failed()],
      ["network failure after a grant", failedAfterGrant()],
    ] as const) {
      const environmentId = newEnvironment();
      setSession(environmentId, result);
      expect(
        renderHook(() => useEnvironmentScopeDenied(environmentId, GRANTED_SCOPE)),
        label,
      ).toBe(false);
      expect(readEnvironmentScopeDenied(environmentId, GRANTED_SCOPE)).toBe(false);
    }
    expect(renderHook(() => useEnvironmentScopeDenied(null, GRANTED_SCOPE))).toBe(false);
  });

  it("is true only once the host answered without the scope", () => {
    const denied = newEnvironment();
    setSession(denied, denying());
    expect(renderHook(() => useEnvironmentScopeDenied(denied, GRANTED_SCOPE))).toBe(true);

    const rejectedEnvironment = newEnvironment();
    setSession(rejectedEnvironment, rejected());
    expect(renderHook(() => useEnvironmentScopeDenied(rejectedEnvironment, GRANTED_SCOPE))).toBe(
      true,
    );

    const granted = newEnvironment();
    setSession(granted, granting());
    expect(renderHook(() => useEnvironmentScopeDenied(granted, GRANTED_SCOPE))).toBe(false);
  });
});

describe("useEnvironmentsWithScope", () => {
  it("returns exactly the environments whose session grants the scope", () => {
    const granted = newEnvironment();
    const denied = newEnvironment();
    const failedEnvironment = newEnvironment();
    const pendingEnvironment = newEnvironment();
    setSession(granted, granting());
    setSession(denied, denying());
    setSession(failedEnvironment, failed());
    setSession(pendingEnvironment, pending());

    const environments = [granted, denied, failedEnvironment, pendingEnvironment].map(
      (environmentId) => ({ environmentId }),
    );

    expect([...renderHook(() => useEnvironmentsWithScope(environments, GRANTED_SCOPE))]).toEqual([
      granted,
    ]);
    expect([...renderHook(() => useEnvironmentsWithScope(environments, OTHER_SCOPE))]).toEqual([
      denied,
    ]);
  });

  it("returns an empty set for a failure", () => {
    const environmentId = newEnvironment();
    setSession(environmentId, failedAfterGrant());

    expect(
      renderHook(() => useEnvironmentsWithScope([{ environmentId }], GRANTED_SCOPE)).size,
    ).toBe(0);
  });
});

describe("readEnvironmentScope", () => {
  it("agrees with the hooks for the same registry state", () => {
    const states: ReadonlyArray<{
      name: string;
      result: SessionResult;
      expected: readonly [scope: boolean, denied: boolean];
    }> = [
      { name: "grant", result: granting(), expected: [true, false] },
      { name: "denial", result: denying(), expected: [false, true] },
      { name: "pending", result: pending(), expected: [false, false] },
      { name: "failure", result: failed(), expected: [false, false] },
      { name: "failure after grant", result: failedAfterGrant(), expected: [false, false] },
      { name: "rejection", result: rejected(), expected: [false, true] },
    ];

    for (const { name, result, expected } of states) {
      const environmentId = newEnvironment();
      setSession(environmentId, result);
      expect(
        [
          readEnvironmentScope(environmentId, GRANTED_SCOPE),
          readEnvironmentScopeDenied(environmentId, GRANTED_SCOPE),
        ],
        name,
      ).toEqual(expected);
      expect(
        [
          renderHook(() => useEnvironmentScope(environmentId, GRANTED_SCOPE)),
          renderHook(() => useEnvironmentScopeDenied(environmentId, GRANTED_SCOPE)),
        ],
        name,
      ).toEqual(expected);
    }
  });
});

describe("usePreparedConnection", () => {
  it("returns none for a null environment", () => {
    expect(Option.isNone(renderHook(() => usePreparedConnection(null)))).toBe(true);
  });
});
