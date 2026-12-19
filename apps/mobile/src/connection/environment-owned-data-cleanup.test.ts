import { Persistence } from "@t3tools/client-runtime/platform";
import { EnvironmentId } from "@t3tools/contracts";
import { beforeEach, describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Fiber from "effect/Fiber";
import * as Logger from "effect/Logger";
import { vi } from "vite-plus/test";

const mocks = vi.hoisted(() => ({
  clearThreadOutboxEnvironment: vi.fn(),
  clearComposerDraftsEnvironment: vi.fn(),
  clearIssueCommentDraftsEnvironment: vi.fn(),
  clearThreadComposerErrorsForEnvironment: vi.fn(),
  clearTriageOutboxEnvironment: vi.fn(),
}));

vi.mock("../state/thread-outbox-removal", () => ({
  clearThreadOutboxEnvironment: mocks.clearThreadOutboxEnvironment,
}));
vi.mock("../state/use-composer-drafts", () => ({
  clearComposerDraftsEnvironment: mocks.clearComposerDraftsEnvironment,
}));
vi.mock("@t3tools/client-runtime/state/issues", () => ({
  clearIssueCommentDraftsEnvironment: mocks.clearIssueCommentDraftsEnvironment,
}));
vi.mock("../state/thread-composer-error", () => ({
  clearThreadComposerErrorsForEnvironment: mocks.clearThreadComposerErrorsForEnvironment,
}));
vi.mock("../state/thread-triage-outbox-storage", () => ({
  mobileThreadTriageOutboxStore: { clearEnvironment: mocks.clearTriageOutboxEnvironment },
}));

import { appAtomRegistry } from "../state/atom-registry";
import { layer } from "./environment-owned-data-cleanup";

const ENVIRONMENT_ID = EnvironmentId.make("environment-under-test");

interface CapturedLog {
  readonly level: string;
  readonly message: unknown;
}

function collectLogs() {
  const logs: Array<CapturedLog> = [];
  const logger = Logger.make(({ logLevel, message }) => {
    logs.push({ level: logLevel, message });
  });
  return { layer: Logger.layer([logger], { mergeWithExisting: false }), logs };
}

function warningAnnotations(logs: ReadonlyArray<CapturedLog>) {
  return logs
    .filter((log) => log.level === "Warn")
    .map((log) => (log.message as ReadonlyArray<unknown>)[1] as Record<string, unknown>);
}

function deferred<T>() {
  let resolve!: (value: T | PromiseLike<T>) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}

const clearEnvironment = Effect.gen(function* () {
  const cleanup = yield* Persistence.EnvironmentOwnedDataCleanup;
  yield* cleanup.clear(ENVIRONMENT_ID);
}).pipe(Effect.provide(layer));

beforeEach(() => {
  vi.resetAllMocks();
  mocks.clearThreadOutboxEnvironment.mockResolvedValue(undefined);
  mocks.clearComposerDraftsEnvironment.mockResolvedValue(undefined);
  mocks.clearIssueCommentDraftsEnvironment.mockReturnValue(undefined);
  mocks.clearThreadComposerErrorsForEnvironment.mockReturnValue(undefined);
  mocks.clearTriageOutboxEnvironment.mockReturnValue(Effect.void);
});

describe("environment-owned data cleanup", () => {
  it.effect("runs all five clears for one environment", () =>
    Effect.gen(function* () {
      yield* clearEnvironment;

      expect(mocks.clearThreadOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearComposerDraftsEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearIssueCommentDraftsEnvironment).toHaveBeenCalledWith(
        appAtomRegistry,
        ENVIRONMENT_ID,
      );
      expect(mocks.clearThreadComposerErrorsForEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearTriageOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
    }),
  );

  it.effect("calls each clear exactly once with the same environment id", () =>
    Effect.gen(function* () {
      yield* clearEnvironment;

      expect(mocks.clearThreadOutboxEnvironment).toHaveBeenCalledTimes(1);
      expect(mocks.clearThreadOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearComposerDraftsEnvironment).toHaveBeenCalledTimes(1);
      expect(mocks.clearComposerDraftsEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearIssueCommentDraftsEnvironment).toHaveBeenCalledTimes(1);
      expect(mocks.clearIssueCommentDraftsEnvironment).toHaveBeenCalledWith(
        appAtomRegistry,
        ENVIRONMENT_ID,
      );
      expect(mocks.clearThreadComposerErrorsForEnvironment).toHaveBeenCalledTimes(1);
      expect(mocks.clearThreadComposerErrorsForEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearTriageOutboxEnvironment).toHaveBeenCalledTimes(1);
      expect(mocks.clearTriageOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
    }),
  );

  it.effect("catches a rejected outbox clear, logs it, and still clears drafts", () => {
    const logs = collectLogs();
    mocks.clearThreadOutboxEnvironment.mockRejectedValue(new Error("outbox unavailable"));

    return Effect.gen(function* () {
      yield* clearEnvironment.pipe(Effect.provide(logs.layer));

      expect(mocks.clearComposerDraftsEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      const warnings = warningAnnotations(logs.logs);
      expect(warnings).toHaveLength(1);
      expect(warnings[0]).toMatchObject({
        environmentId: ENVIRONMENT_ID,
        operation: "outbox",
      });
    });
  });

  it.effect("catches a rejected drafts clear, logs it, and still runs the other clears", () => {
    const logs = collectLogs();
    mocks.clearComposerDraftsEnvironment.mockRejectedValue(new Error("drafts unavailable"));

    return Effect.gen(function* () {
      yield* clearEnvironment.pipe(Effect.provide(logs.layer));

      expect(mocks.clearIssueCommentDraftsEnvironment).toHaveBeenCalledWith(
        appAtomRegistry,
        ENVIRONMENT_ID,
      );
      expect(mocks.clearThreadComposerErrorsForEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(mocks.clearTriageOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      const warnings = warningAnnotations(logs.logs);
      expect(warnings).toHaveLength(1);
      expect(warnings[0]).toMatchObject({
        environmentId: ENVIRONMENT_ID,
        operation: "drafts",
      });
    });
  });

  it.effect("succeeds when both promise clears reject, logging only the failures", () => {
    const logs = collectLogs();
    mocks.clearThreadOutboxEnvironment.mockRejectedValue(new Error("outbox unavailable"));
    mocks.clearComposerDraftsEnvironment.mockRejectedValue(new Error("drafts unavailable"));

    return Effect.gen(function* () {
      const exit = yield* Effect.exit(clearEnvironment.pipe(Effect.provide(logs.layer)));

      expect(Exit.isSuccess(exit)).toBe(true);
      expect(
        warningAnnotations(logs.logs)
          .map((annotations) => annotations.operation)
          .sort(),
      ).toEqual(["drafts", "outbox"]);
    });
  });

  it.effect("logs the wrapped safe attributes instead of the raw rejection", () => {
    const logs = collectLogs();
    const rejection = Object.assign(new Error("outbox unavailable"), {
      _tag: "OutboxClearFailure",
      traceId: "trace-outbox",
      secret: "raw-rejection-secret",
    });
    rejection.stack = [
      "OutboxClearFailure: outbox unavailable",
      "    at clearOutbox (https://user:password@example.com/outbox.ts?token=secret:12:5)",
    ].join("\n");
    mocks.clearThreadOutboxEnvironment.mockRejectedValue(rejection);

    return Effect.gen(function* () {
      yield* clearEnvironment.pipe(Effect.provide(logs.layer));

      expect(warningAnnotations(logs.logs)).toEqual([
        {
          environmentId: ENVIRONMENT_ID,
          operation: "outbox",
          errorType: "error",
          errorName: "Error",
          errorTag: "OutboxClearFailure",
          traceId: "trace-outbox",
          stack: "    at clearOutbox (https://example.com/outbox.ts:12:5)",
        },
      ]);
    });
  });

  it.effect("ignores a failing triage clear without a warning, unlike the settled clears", () => {
    const logs = collectLogs();
    mocks.clearTriageOutboxEnvironment.mockReturnValue(
      Effect.fail({ _tag: "ThreadTriageOutboxStorageError" }),
    );
    mocks.clearThreadOutboxEnvironment.mockRejectedValue(new Error("outbox unavailable"));
    mocks.clearComposerDraftsEnvironment.mockRejectedValue(new Error("drafts unavailable"));

    return Effect.gen(function* () {
      yield* clearEnvironment.pipe(Effect.provide(logs.layer));

      expect(mocks.clearTriageOutboxEnvironment).toHaveBeenCalledWith(ENVIRONMENT_ID);
      expect(
        warningAnnotations(logs.logs)
          .map((annotations) => annotations.operation)
          .sort(),
      ).toEqual(["drafts", "outbox"]);
    });
  });

  it.effect("resolves only after every clear has settled", () => {
    const outbox = deferred<void>();
    const drafts = deferred<void>();
    mocks.clearThreadOutboxEnvironment.mockReturnValue(outbox.promise);
    mocks.clearComposerDraftsEnvironment.mockReturnValue(drafts.promise);

    return Effect.gen(function* () {
      const fiber = yield* Effect.forkScoped(clearEnvironment, { startImmediately: true });

      expect(fiber.pollUnsafe()).toBeUndefined();

      outbox.resolve();
      yield* Effect.yieldNow;
      expect(fiber.pollUnsafe()).toBeUndefined();

      drafts.resolve();
      yield* Fiber.join(fiber);
    });
  });
});
