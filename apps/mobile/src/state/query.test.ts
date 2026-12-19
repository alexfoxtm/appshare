/**
 * The environment query view: which text a failed request reports, and that
 * only a settled success proves a new response.
 */

import * as NodeModule from "node:module";
import { act, createElement, type ReactNode } from "react";
import * as Cause from "effect/Cause";
import { AsyncResult } from "effect/reactivity";
import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  result: null as unknown,
  refresh: vi.fn(),
  resolve: vi.fn((message: string) => `resolved:${message}`),
}));

vi.mock("@effect/atom-react", () => ({
  useAtomValue: () => harness.result,
  useAtomRefresh: () => harness.refresh,
}));

vi.mock("gt-react-native", () => ({
  msg: (message: string) => message,
  useMessages: () => harness.resolve,
}));

vi.mock("../i18n/messages", () => ({
  m: (message: string) => `default:${message}`,
}));

import { formatEnvironmentQueryError, useEnvironmentQuery } from "./query";

const { createRoot } = NodeModule.createRequire(import.meta.url)("react-dom/client") as {
  createRoot(container: Element): {
    render(children: ReactNode): void;
    unmount(): void;
  };
};

type QueryAtom = Parameters<typeof useEnvironmentQuery<unknown, unknown>>[0];
type QueryView = ReturnType<typeof useEnvironmentQuery<unknown, unknown>>;

const atom = {} as NonNullable<QueryAtom>;
let root: ReturnType<typeof createRoot>;
let rendered: boolean;
let view: QueryView;

function render(selected: QueryAtom): QueryView {
  function Probe() {
    view = useEnvironmentQuery(selected);
    return null;
  }
  act(() => root.render(createElement(Probe)));
  rendered = true;
  return view;
}

beforeEach(() => {
  harness.result = AsyncResult.initial(false);
  harness.refresh.mockClear();
  harness.resolve.mockClear();
  rendered = false;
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
  if (rendered) await act(() => root.unmount());
  vi.unstubAllGlobals();
});

it("an interrupt-only cause says the connection dropped", () => {
  expect(formatEnvironmentQueryError(Cause.interrupt(), harness.resolve)).toBe(
    "resolved:The connection dropped before this finished.",
  );
});

it("an Error keeps its non-empty message", () => {
  expect(formatEnvironmentQueryError(Cause.fail(new Error("offline")), harness.resolve)).toBe(
    "offline",
  );
  expect(harness.resolve).not.toHaveBeenCalled();
});

it.each(["", "   ", "\n\t "])(
  "an Error with the empty message %j falls back to the generic message",
  (message) => {
    expect(formatEnvironmentQueryError(Cause.fail(new Error(message)), harness.resolve)).toBe(
      "resolved:The environment request failed.",
    );
  },
);

it.each([
  ["a string", "nope"],
  ["undefined", undefined],
])("a non-Error failure (%s) falls back to the generic message", (_label, failure) => {
  expect(formatEnvironmentQueryError(Cause.fail(failure), harness.resolve)).toBe(
    "resolved:The environment request failed.",
  );
});

it("uses the supplied resolver for every message it formats", () => {
  const resolve = vi.fn((message: string) => `R:${message}`);

  expect(formatEnvironmentQueryError(Cause.interrupt(), resolve)).toBe(
    "R:The connection dropped before this finished.",
  );
  expect(formatEnvironmentQueryError(Cause.fail("nope"), resolve)).toBe(
    "R:The environment request failed.",
  );
  expect(resolve.mock.calls.map(([message]) => message)).toEqual([
    "The connection dropped before this finished.",
    "The environment request failed.",
  ]);
});

it("a null atom is an empty, settled view", () => {
  const queried = render(null);
  expect(queried.data).toBeNull();
  expect(queried.isPending).toBe(false);
  expect(queried.error).toBeNull();
  expect(queried.successResult).toBeNull();
});

it("a waiting success stays pending and exposes no successResult", () => {
  harness.result = AsyncResult.success("thread", { waiting: true });
  const queried = render(atom);
  expect(queried.isSuccess).toBe(true);
  expect(queried.isPending).toBe(true);
  expect(queried.successResult).toBeNull();
});

it("a settled success exposes its result", () => {
  const settled = AsyncResult.success("thread");
  harness.result = settled;
  const queried = render(atom);
  expect(queried.isPending).toBe(false);
  expect(queried.successResult).toBe(settled);
});

it("a failure exposes the squashed cause, the formatted error and no data", () => {
  harness.result = AsyncResult.failure(Cause.fail("nope"));
  const queried = render(atom);
  expect(queried.failure).toBe("nope");
  expect(queried.error).toBe("resolved:The environment request failed.");
  expect(queried.data).toBeNull();
});

it("refresh is the atom refresh function", () => {
  const queried = render(atom);
  expect(queried.refresh).toBe(harness.refresh);
  queried.refresh();
  expect(harness.refresh).toHaveBeenCalledTimes(1);
});
