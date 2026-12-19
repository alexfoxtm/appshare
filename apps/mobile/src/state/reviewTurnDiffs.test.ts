import { reviewTurnDiffText } from "@t3tools/client-runtime/state/thread-repositories";
import { EnvironmentId, ThreadId, type OrchestrationGetTurnDiffResult } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import { AtomRegistry } from "effect/reactivity";

import { lastReviewTurnDiffsAtom, recordReviewTurnDiffAnswer } from "./reviewTurnDiffs";

const ENVIRONMENT = EnvironmentId.make("env-1");
const THREAD = ThreadId.make("thread-1");

const turnDiff = (
  overrides: Partial<OrchestrationGetTurnDiffResult> = {},
): OrchestrationGetTurnDiffResult => ({
  fromTurnCount: 2,
  toTurnCount: 3,
  threadId: THREAD,
  diff: "patch for turn 3",
  ...overrides,
});

const storedTurnDiffs = (
  registry: AtomRegistry.AtomRegistry,
  environmentId: EnvironmentId = ENVIRONMENT,
  threadId: ThreadId = THREAD,
) => registry.get(lastReviewTurnDiffsAtom(environmentId, threadId));

const record = (
  registry: AtomRegistry.AtomRegistry,
  value: OrchestrationGetTurnDiffResult,
  options: { readonly environmentId?: EnvironmentId; readonly ignoreWhitespace?: boolean } = {},
) =>
  recordReviewTurnDiffAnswer(
    {
      environmentId: options.environmentId ?? ENVIRONMENT,
      input: options.ignoreWhitespace === true ? { ignoreWhitespace: true } : {},
    },
    value,
    registry,
  );

const withRegistry = <A, E>(run: (registry: AtomRegistry.AtomRegistry) => Effect.Effect<A, E>) =>
  Effect.acquireRelease(
    Effect.sync(() => AtomRegistry.make()),
    (registry) => Effect.sync(() => registry.dispose()),
  ).pipe(Effect.flatMap(run));

describe("recordReviewTurnDiffAnswer", () => {
  it.effect("does not record a multi-turn range", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        const empty = storedTurnDiffs(registry);
        yield* record(registry, turnDiff({ fromTurnCount: 0, toTurnCount: 2 }));
        expect(storedTurnDiffs(registry)).toBe(empty);
        expect(Object.isFrozen(empty)).toBe(true);
        expect(empty).toEqual({});
      }),
    ),
  );

  it.effect("does not record an answer that ignores whitespace", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        const empty = storedTurnDiffs(registry);
        yield* record(registry, turnDiff(), { ignoreWhitespace: true });
        expect(storedTurnDiffs(registry)).toBe(empty);
        expect(empty).toEqual({});
      }),
    ),
  );

  it.effect("records a single turn's review text under its end turn", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        const value = turnDiff({ fromTurnCount: 2, toTurnCount: 3, diff: "turn three" });
        yield* record(registry, value);
        expect(storedTurnDiffs(registry)).toEqual({ 3: reviewTurnDiffText(value) });
      }),
    ),
  );

  it.effect("keeps earlier turns when a later turn arrives", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        yield* record(registry, turnDiff({ fromTurnCount: 2, toTurnCount: 3, diff: "three" }));
        yield* record(registry, turnDiff({ fromTurnCount: 3, toTurnCount: 4, diff: "four" }));
        expect(storedTurnDiffs(registry)).toEqual({ 3: "three", 4: "four" });
      }),
    ),
  );

  it.effect("leaves the record in place when the same answer arrives again", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        const value = turnDiff();
        yield* record(registry, value);
        const once = storedTurnDiffs(registry);
        yield* record(registry, value);
        expect(storedTurnDiffs(registry)).toBe(once);
      }),
    ),
  );

  it.effect("replaces only the turn whose diff changed", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        yield* record(registry, turnDiff({ fromTurnCount: 2, toTurnCount: 3, diff: "old three" }));
        yield* record(registry, turnDiff({ fromTurnCount: 3, toTurnCount: 4, diff: "four" }));
        const before = storedTurnDiffs(registry);
        yield* record(registry, turnDiff({ fromTurnCount: 2, toTurnCount: 3, diff: "new three" }));
        expect(storedTurnDiffs(registry)).toEqual({ 3: "new three", 4: "four" });
        expect(storedTurnDiffs(registry)[4]).toBe(before[4]);
        expect(storedTurnDiffs(registry)).not.toBe(before);
      }),
    ),
  );

  it.effect("records an empty diff as an answered turn", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        yield* record(registry, turnDiff({ diff: "" }));
        expect(storedTurnDiffs(registry)).toEqual({ 3: "" });
      }),
    ),
  );
});

describe("lastReviewTurnDiffsAtom", () => {
  it.effect("keeps environments and threads apart", () =>
    withRegistry((registry) =>
      Effect.gen(function* () {
        const otherEnvironment = EnvironmentId.make("env-2");
        const otherThread = ThreadId.make("thread-2");
        yield* record(registry, turnDiff({ diff: "one" }));
        yield* record(registry, turnDiff({ diff: "two" }), { environmentId: otherEnvironment });
        yield* record(registry, turnDiff({ threadId: otherThread, diff: "three" }));
        expect(storedTurnDiffs(registry)).toEqual({ 3: "one" });
        expect(storedTurnDiffs(registry, otherEnvironment)).toEqual({ 3: "two" });
        expect(storedTurnDiffs(registry, ENVIRONMENT, otherThread)).toEqual({ 3: "three" });
      }),
    ),
  );
});
