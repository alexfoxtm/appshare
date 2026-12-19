/**
 * The list-scroll activity set gates offline cache writes, so these rows pin
 * the set semantics: several scrollers can share the screen, a release from an
 * owner that never claimed must clear nothing, and every idle waiter resumes
 * exactly when the last owner leaves.
 */

import { expect, it, vi } from "@effect/vitest";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Fiber from "effect/Fiber";

type Activity = typeof import("./list-scroll-activity");
type Owners = { readonly a: object; readonly b: object };

// The activity set is module state, so every case starts from a fresh module.
const loadActivity = Effect.promise(async (): Promise<Activity> => {
  vi.resetModules();
  return import("./list-scroll-activity");
});

const makeOwners = (): Owners => ({ a: {}, b: {} });

const forkWaiter = (activity: Activity) =>
  Effect.gen(function* () {
    const done = yield* Deferred.make<void>();
    const fiber = yield* activity.waitUntilScrollIdle.pipe(
      Effect.andThen(Deferred.succeed(done, void 0)),
      Effect.forkChild({ startImmediately: true }),
    );
    return { done, fiber };
  });

type Waiter = Effect.Success<ReturnType<typeof forkWaiter>>;

const isWaiterDone = (waiter: Waiter) => Deferred.isDone(waiter.done);

const finishWaiter = (waiter: Waiter) =>
  Deferred.await(waiter.done).pipe(Effect.andThen(Fiber.join(waiter.fiber)), Effect.asVoid);

const rows: ReadonlyArray<{
  readonly name: string;
  readonly run: (activity: Activity, owners: Owners) => Effect.Effect<ReadonlyArray<boolean>>;
  readonly expected: ReadonlyArray<boolean>;
}> = [
  {
    name: "a fresh module is idle",
    run: ({ isListScrolling }) => Effect.sync(() => [isListScrolling()]),
    expected: [false],
  },
  {
    name: "waiting while idle resolves",
    run: ({ waitUntilScrollIdle }) => waitUntilScrollIdle.pipe(Effect.as([true])),
    expected: [true],
  },
  {
    name: "one owner claims the set",
    run: ({ isListScrolling, setListScrolling }, { a }) =>
      Effect.sync(() => {
        setListScrolling(true, a);
        return [isListScrolling()];
      }),
    expected: [true],
  },
  {
    name: "the claiming owner's release clears the set",
    run: ({ isListScrolling, setListScrolling }, { a }) =>
      Effect.sync(() => {
        setListScrolling(true, a);
        setListScrolling(false, a);
        return [isListScrolling()];
      }),
    expected: [false],
  },
  {
    name: "a release keeps another owner's claim",
    run: ({ isListScrolling, setListScrolling }, { a, b }) =>
      Effect.sync(() => {
        setListScrolling(true, a);
        setListScrolling(true, b);
        setListScrolling(false, a);
        return [isListScrolling()];
      }),
    expected: [true],
  },
  {
    name: "the last owner's release clears the set",
    run: ({ isListScrolling, setListScrolling }, { a, b }) =>
      Effect.sync(() => {
        setListScrolling(true, a);
        setListScrolling(true, b);
        setListScrolling(false, a);
        setListScrolling(false, b);
        return [isListScrolling()];
      }),
    expected: [false],
  },
  {
    name: "an unknown owner releases nothing",
    run: ({ isListScrolling, setListScrolling }, { a }) =>
      Effect.sync(() => {
        setListScrolling(true, a);
        setListScrolling(false, {});
        return [isListScrolling()];
      }),
    expected: [true],
  },
  {
    name: "claims without an owner share the default one",
    run: ({ isListScrolling, setListScrolling }) =>
      Effect.sync(() => {
        setListScrolling(true);
        setListScrolling(false);
        return [isListScrolling()];
      }),
    expected: [false],
  },
  {
    name: "a waiter survives a release from an owner it does not depend on",
    run: (activity, { a, b }) =>
      Effect.gen(function* () {
        activity.setListScrolling(true, a);
        activity.setListScrolling(true, b);
        const waiter = yield* forkWaiter(activity);
        activity.setListScrolling(false, a);
        const pendingAfterFirstRelease = yield* isWaiterDone(waiter);
        activity.setListScrolling(false, b);
        yield* finishWaiter(waiter);
        return [pendingAfterFirstRelease];
      }),
    expected: [false],
  },
  {
    name: "every waiter completes when the last owner releases",
    run: (activity, { a, b }) =>
      Effect.gen(function* () {
        activity.setListScrolling(true, a);
        activity.setListScrolling(true, b);
        const first = yield* forkWaiter(activity);
        const second = yield* forkWaiter(activity);
        activity.setListScrolling(false, a);
        const pendingAfterFirstRelease = [yield* isWaiterDone(first), yield* isWaiterDone(second)];
        activity.setListScrolling(false, b);
        yield* finishWaiter(first);
        yield* finishWaiter(second);
        return pendingAfterFirstRelease;
      }),
    expected: [false, false],
  },
  {
    name: "a waiter forked while idle completes with no release",
    run: (activity) =>
      Effect.gen(function* () {
        const waiter = yield* forkWaiter(activity);
        yield* finishWaiter(waiter);
        return [true];
      }),
    expected: [true],
  },
  {
    name: "the wait is not cached: the next scroll waits again",
    run: (activity, { a }) =>
      Effect.gen(function* () {
        yield* activity.waitUntilScrollIdle;
        activity.setListScrolling(true, a);
        const waiter = yield* forkWaiter(activity);
        const pending = yield* isWaiterDone(waiter);
        activity.setListScrolling(false, a);
        yield* finishWaiter(waiter);
        return [pending];
      }),
    expected: [false],
  },
];

it.effect.each(rows)("$name", (row) =>
  Effect.gen(function* () {
    const activity = yield* loadActivity;
    expect(yield* row.run(activity, makeOwners())).toEqual(row.expected);
  }),
);
