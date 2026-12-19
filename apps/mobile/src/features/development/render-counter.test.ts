/**
 * The render counter walks the React fiber tree on every devtools commit to
 * attribute renders and their causes. These rows pin that walk: which fibers
 * count, how they are named, when a subtree is skipped, how a cause is chosen,
 * and the report a debugging session reads.
 */

import { afterEach, expect, it, vi } from "vite-plus/test";

type RenderCounterReport = import("./render-counter").RenderCounterReport;

interface HookSlot {
  memoizedState: unknown;
  queue: unknown;
  next: HookSlot | null;
}

interface Fiber {
  tag: number;
  type: unknown;
  flags: number;
  alternate: Fiber | null;
  child: Fiber | null;
  sibling: Fiber | null;
  memoizedProps: Record<string, unknown> | null;
  memoizedState: HookSlot | null;
}

interface CommitRoot {
  current: { child: Fiber | null };
}

interface DevToolsHook {
  onCommitFiberRoot?: (id: unknown, root: CommitRoot, ...rest: unknown[]) => unknown;
  __t3RenderCounter?: true;
}

interface RenderCounterGlobals {
  __t3RenderCounterStart: () => boolean;
  __t3RenderCounterStop: () => RenderCounterReport;
}

const PERFORMED_WORK = 1;
const ORIGINAL_RESULT = "original";

const original = vi.fn((_id: unknown, _root: CommitRoot, ..._rest: unknown[]) => ORIGINAL_RESULT);

function fiber(overrides: Partial<Fiber> = {}): Fiber {
  return {
    tag: 0,
    type: { name: "Component" },
    flags: PERFORMED_WORK,
    alternate: null,
    child: null,
    sibling: null,
    memoizedProps: null,
    memoizedState: null,
    ...overrides,
  };
}

function named(name: string, overrides: Partial<Fiber> = {}): Fiber {
  return fiber({ type: { name }, ...overrides });
}

function siblings(...nodes: Fiber[]): Fiber | null {
  for (let index = nodes.length - 1; index > 0; index -= 1) {
    nodes[index - 1]!.sibling = nodes[index]!;
  }
  return nodes[0] ?? null;
}

function slots(...entries: Array<{ value: unknown; queue?: unknown }>): HookSlot | null {
  let head: HookSlot | null = null;
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index]!;
    head = { memoizedState: entry.value, queue: entry.queue ?? null, next: head };
  }
  return head;
}

const scope = () =>
  globalThis as unknown as {
    __REACT_DEVTOOLS_GLOBAL_HOOK__?: DevToolsHook;
    __t3RenderCounterStart?: RenderCounterGlobals["__t3RenderCounterStart"];
    __t3RenderCounterStop?: RenderCounterGlobals["__t3RenderCounterStop"];
  };

const counter = () => globalThis as unknown as RenderCounterGlobals;

// The module installs itself on import, so every case gets a fresh module and
// a fresh devtools hook.
async function load(
  hook: DevToolsHook | null = { onCommitFiberRoot: original },
): Promise<DevToolsHook> {
  vi.resetModules();
  if (hook) scope().__REACT_DEVTOOLS_GLOBAL_HOOK__ = hook;
  else delete scope().__REACT_DEVTOOLS_GLOBAL_HOOK__;
  await import("./render-counter");
  return hook ?? {};
}

function commit(hook: DevToolsHook, child: Fiber | null, id: unknown = {}): unknown {
  return hook.onCommitFiberRoot?.(id, { current: { child } });
}

function measure(hook: DevToolsHook, ...trees: Array<Fiber | null>): RenderCounterReport {
  counter().__t3RenderCounterStart();
  for (const tree of trees) commit(hook, tree);
  return counter().__t3RenderCounterStop();
}

const asCounts = (entries: RenderCounterReport["components"]) =>
  Object.fromEntries(entries.map((entry) => [entry.key, entry.count]));

afterEach(() => {
  vi.useRealTimers();
  delete scope().__REACT_DEVTOOLS_GLOBAL_HOOK__;
  original.mockClear();
});

it("names components, ignoring host and null types, and strips compiler wrappers", async () => {
  const hook = await load();
  const report = measure(
    hook,
    siblings(
      named("Plain"),
      fiber({ type: "div" }),
      fiber({ type: null }),
      fiber({ type: { name: "Forget(Alpha)" } }),
      fiber({ type: { name: "Memo(Beta)" } }),
      fiber({ type: { name: "Gamma)" } }),
    ),
  );

  expect(asCounts(report.components)).toEqual({ Plain: 1, Alpha: 1, Beta: 1, Gamma: 1 });
});

it("falls back from displayName to the inner type or render name", async () => {
  const hook = await load();
  const report = measure(
    hook,
    siblings(
      fiber({ type: { displayName: "Outer", name: "OuterName" } }),
      fiber({ type: { type: { displayName: "InnerType" } } }),
      fiber({ type: { render: { name: "RenderName" } } }),
      fiber({ type: { name: "PlainName" } }),
    ),
  );

  expect(asCounts(report.components)).toEqual({
    Outer: 1,
    InnerType: 1,
    RenderName: 1,
    PlainName: 1,
  });
});

it("counts only component fibers that performed work", async () => {
  const hook = await load();
  const report = measure(
    hook,
    siblings(
      fiber({ tag: 0 }),
      fiber({ tag: 1 }),
      fiber({ tag: 11 }),
      fiber({ tag: 14 }),
      fiber({ tag: 15 }),
      fiber({ tag: 5 }),
      fiber({ tag: 0, flags: 0 }),
      fiber({ tag: 0, flags: 2 }),
    ),
  );

  expect(report.components).toEqual([{ key: "Component", count: 5 }]);
  expect(report.causes).toEqual([{ key: "Component mount", count: 5 }]);
});

it("skips a child shared with the alternate when the parent did not render", async () => {
  const hook = await load();
  const shared = named("Hidden");
  const quiet = named("Quiet", { flags: 0, child: shared });
  quiet.alternate = fiber({ child: shared });
  const visible = named("Visible");

  expect(asCounts(measure(hook, siblings(quiet, visible)).components)).toEqual({ Visible: 1 });

  // The same shared child is visited once the parent renders.
  const rendered = named("Parent", { child: shared });
  rendered.alternate = fiber({ child: shared });

  expect(asCounts(measure(hook, rendered).components)).toEqual({ Parent: 1, Hidden: 1 });
});

it("reads the first changed state slot and ignores effect-like values", async () => {
  const hook = await load();
  const props = { value: 1 };
  const stateNode = fiber({
    memoizedProps: props,
    memoizedState: slots(
      { value: "after", queue: null },
      { value: 2, queue: {} },
      { value: 3, queue: {} },
    ),
    alternate: fiber({
      memoizedProps: props,
      memoizedState: slots(
        { value: "before", queue: null },
        { value: 1, queue: {} },
        { value: 2, queue: {} },
      ),
    }),
  });

  // Slot 0 has no queue, so it is ignored even though it changed; slot 1 is
  // the first real change, and slot 2 never wins over it.
  expect(asCounts(measure(hook, stateNode).causes)).toEqual({ "Component state#1": 1 });

  const effectNode = fiber({
    memoizedProps: props,
    memoizedState: slots({ value: { create: () => {}, deps: [], tag: 2 }, queue: {} }),
    alternate: fiber({
      memoizedProps: props,
      memoizedState: slots({ value: { create: () => {}, deps: [], tag: 1 }, queue: {} }),
    }),
  });

  // Effect objects change on every commit but are not render causes.
  expect(asCounts(measure(hook, effectNode).causes)).toEqual({ "Component context": 1 });

  const unchanged = fiber({
    memoizedProps: props,
    memoizedState: slots({ value: 1, queue: {} }),
    alternate: fiber({
      memoizedProps: props,
      memoizedState: slots({ value: 1, queue: {} }),
    }),
  });

  expect(asCounts(measure(hook, unchanged).causes)).toEqual({ "Component context": 1 });
});

it("labels mount, state, props and context causes", async () => {
  const hook = await load();

  expect(asCounts(measure(hook, named("Mounted")).causes)).toEqual({ "Mounted mount": 1 });

  const before = { alpha: 1, beta: 2, gamma: 3, delta: 4, epsilon: 5 };
  const after = { alpha: 9, beta: 9, gamma: 9, delta: 9, epsilon: 9 };
  const changedProps = fiber({
    memoizedProps: after,
    alternate: fiber({ memoizedProps: before }),
  });

  expect(asCounts(measure(hook, changedProps).causes)).toEqual({
    "Component props:alpha,beta,gamma,delta": 1,
  });

  const sameProps = fiber({
    memoizedProps: { a: 1 },
    alternate: fiber({ memoizedProps: { a: 1 } }),
  });

  expect(asCounts(measure(hook, sameProps).causes)).toEqual({
    "Component parent-same-props<-root": 1,
  });

  const sharedProps = { a: 1 };
  const contextOnly = fiber({
    memoizedProps: sharedProps,
    alternate: fiber({ memoizedProps: sharedProps }),
  });

  expect(asCounts(measure(hook, contextOnly).causes)).toEqual({ "Component context": 1 });
});

it("passes the rendered component's name down, or the previous name when it did not render", async () => {
  const hook = await load();
  const leaf = (name: string) =>
    fiber({
      type: { name },
      memoizedProps: { a: 1 },
      alternate: fiber({ memoizedProps: { a: 1 } }),
    });
  const quiet = named("Quiet", { flags: 0, child: leaf("QuietLeaf") });
  const outer = named("Outer", { child: quiet });
  const visible = named("Visible", { child: leaf("VisibleLeaf") });

  expect(asCounts(measure(hook, siblings(outer, visible)).causes)).toEqual({
    "Outer mount": 1,
    "Visible mount": 1,
    "QuietLeaf parent-same-props<-Outer": 1,
    "VisibleLeaf parent-same-props<-Visible": 1,
  });
});

it("clears on start and reports sorted totals on stop", async () => {
  const hook = await load();
  counter().__t3RenderCounterStart();
  commit(hook, named("Stale"));

  counter().__t3RenderCounterStart();
  commit(hook, siblings(named("Alpha"), named("Beta")));
  commit(hook, named("Beta"));

  const report = counter().__t3RenderCounterStop();

  expect(report.commits).toBe(2);
  expect(report.totalRenders).toBe(3);
  expect(report.components).toEqual([
    { key: "Beta", count: 2 },
    { key: "Alpha", count: 1 },
  ]);
  expect(report.causes).toEqual([
    { key: "Beta mount", count: 2 },
    { key: "Alpha mount", count: 1 },
  ]);
});

it("ignores commits while off and always calls the original devtools hook", async () => {
  const hook = await load();
  commit(hook, named("Ignored"), "off");

  counter().__t3RenderCounterStart();
  const result = commit(hook, named("Counted"), "on");
  const report = counter().__t3RenderCounterStop();

  expect(result).toBe(ORIGINAL_RESULT);
  expect(original.mock.calls.map(([id]) => id)).toEqual(["off", "on"]);
  expect(report.commits).toBe(1);
  expect(asCounts(report.components)).toEqual({ Counted: 1 });
});

it("retries install every 50 ms while the devtools hook is missing", async () => {
  vi.useFakeTimers();
  await load(null);

  await vi.advanceTimersByTimeAsync(49);
  const originalCommit = vi.fn();
  const hook: DevToolsHook = { onCommitFiberRoot: originalCommit };
  scope().__REACT_DEVTOOLS_GLOBAL_HOOK__ = hook;

  await vi.advanceTimersByTimeAsync(1);
  expect(hook.__t3RenderCounter).toBe(true);
  expect(hook.onCommitFiberRoot).not.toBe(originalCommit);
});

it("does not wrap a devtools hook that is already marked", async () => {
  const originalCommit = vi.fn();
  const hook: DevToolsHook = { onCommitFiberRoot: originalCommit, __t3RenderCounter: true };

  await load(hook);

  expect(hook.onCommitFiberRoot).toBe(originalCommit);
});
