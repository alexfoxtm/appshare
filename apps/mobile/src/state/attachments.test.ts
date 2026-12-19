import {
  AuthOrchestrationOperateScope,
  EnvironmentAuthorizationError,
  EnvironmentId,
} from "@t3tools/contracts";
import { expect, it } from "@effect/vitest";
import * as Cause from "effect/Cause";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import { AtomRegistry } from "effect/reactivity";
import { beforeEach, describe, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  readEnvironmentScope: vi.fn(),
  createUploadUrlRun: vi.fn(),
  removeRun: vi.fn(),
  checkHttpOriginRun: vi.fn(),
}));

vi.mock("../connection/runtime", () => ({ connectionAtomRuntime: {} }));
vi.mock("./session", () => ({
  readEnvironmentScope: (...args: unknown[]) => harness.readEnvironmentScope(...args),
}));
vi.mock("@t3tools/client-runtime/state/attachments", () => ({
  createAttachmentEnvironmentAtoms: () => ({
    createUploadUrl: {
      label: "test:attachments:create-upload-url",
      run: (...args: unknown[]) => harness.createUploadUrlRun(...args),
    },
    remove: {
      label: "test:attachments:delete",
      run: (...args: unknown[]) => harness.removeRun(...args),
    },
    checkHttpOrigin: {
      label: "test:attachments:check-http-origin",
      run: (...args: unknown[]) => harness.checkHttpOriginRun(...args),
    },
  }),
}));

import { attachmentEnvironment } from "./attachments";

const environmentId = EnvironmentId.make("environment-1");
const otherEnvironmentId = EnvironmentId.make("environment-2");

const uploadInput = {
  environmentId,
  input: { type: "file" as const, name: "notes.txt", mimeType: "text/plain", sizeBytes: 4 },
};
const uploadResult = { attachmentId: "attachment-1", relativeUrl: "uploads/attachment-1" };
const removeInput = { environmentId, input: { attachmentId: "attachment-1" } };
const removeResult = { removed: true };

const cannotChangeAttachments = "This connection cannot change attachments.";

function expectAuthorizationError(exit: Exit.Exit<unknown, unknown>): void {
  expect(Exit.isFailure(exit)).toBe(true);
  if (Exit.isSuccess(exit)) return;
  const error = Cause.squash(exit.cause);
  expect(error).toBeInstanceOf(EnvironmentAuthorizationError);
  expect((error as EnvironmentAuthorizationError).requiredScope).toBe(
    AuthOrchestrationOperateScope,
  );
  expect((error as EnvironmentAuthorizationError).message).toBe(cannotChangeAttachments);
}

beforeEach(() => {
  harness.readEnvironmentScope.mockReset();
  harness.createUploadUrlRun.mockReset();
  harness.removeRun.mockReset();
  harness.checkHttpOriginRun.mockReset();
});

describe("attachment write-scope gate", () => {
  it.effect(
    "createUploadUrl runs the wrapped command with the same input and returns its value",
    () =>
      Effect.gen(function* () {
        const registry = AtomRegistry.make();
        harness.readEnvironmentScope.mockReturnValue(true);
        harness.createUploadUrlRun.mockReturnValue(Effect.succeed(uploadResult));

        const value = yield* attachmentEnvironment.createUploadUrl.run(registry, uploadInput);

        expect(value).toBe(uploadResult);
        expect(harness.createUploadUrlRun).toHaveBeenCalledTimes(1);
        expect(harness.createUploadUrlRun).toHaveBeenCalledWith(registry, uploadInput);
      }),
  );

  it.effect("remove runs the wrapped command with the same input and returns its value", () =>
    Effect.gen(function* () {
      const registry = AtomRegistry.make();
      harness.readEnvironmentScope.mockReturnValue(true);
      harness.removeRun.mockReturnValue(Effect.succeed(removeResult));

      const value = yield* attachmentEnvironment.remove.run(registry, removeInput);

      expect(value).toBe(removeResult);
      expect(harness.removeRun).toHaveBeenCalledTimes(1);
      expect(harness.removeRun).toHaveBeenCalledWith(registry, removeInput);
    }),
  );

  it.effect("createUploadUrl fails with the operate scope and never runs the command", () =>
    Effect.gen(function* () {
      harness.readEnvironmentScope.mockReturnValue(false);
      harness.createUploadUrlRun.mockReturnValue(Effect.succeed(uploadResult));

      const exit = yield* Effect.exit(
        attachmentEnvironment.createUploadUrl.run(AtomRegistry.make(), uploadInput),
      );

      expectAuthorizationError(exit);
      expect(harness.createUploadUrlRun).not.toHaveBeenCalled();
    }),
  );

  it.effect("remove fails with the operate scope and never runs the command", () =>
    Effect.gen(function* () {
      harness.readEnvironmentScope.mockReturnValue(false);
      harness.removeRun.mockReturnValue(Effect.succeed(removeResult));

      const exit = yield* Effect.exit(
        attachmentEnvironment.remove.run(AtomRegistry.make(), removeInput),
      );

      expectAuthorizationError(exit);
      expect(harness.removeRun).not.toHaveBeenCalled();
    }),
  );

  it.effect("reads the scope per run from the input's environmentId", () =>
    Effect.gen(function* () {
      const registry = AtomRegistry.make();
      harness.readEnvironmentScope.mockReturnValueOnce(true).mockReturnValueOnce(false);
      harness.createUploadUrlRun.mockReturnValue(Effect.succeed(uploadResult));

      const allowed = yield* attachmentEnvironment.createUploadUrl.run(registry, uploadInput);
      const denied = yield* Effect.exit(
        attachmentEnvironment.createUploadUrl.run(registry, {
          ...uploadInput,
          environmentId: otherEnvironmentId,
        }),
      );

      expect(allowed).toBe(uploadResult);
      expectAuthorizationError(denied);
      expect(harness.readEnvironmentScope.mock.calls).toEqual([
        [environmentId, AuthOrchestrationOperateScope],
        [otherEnvironmentId, AuthOrchestrationOperateScope],
      ]);
    }),
  );

  it.effect("checkHttpOrigin is not gated and runs without consulting the scope", () =>
    Effect.gen(function* () {
      const registry = AtomRegistry.make();
      harness.readEnvironmentScope.mockReturnValue(false);
      harness.checkHttpOriginRun.mockReturnValue(Effect.succeed(true));

      const value = yield* attachmentEnvironment.checkHttpOrigin.run(registry, environmentId);

      expect(value).toBe(true);
      expect(harness.checkHttpOriginRun).toHaveBeenCalledWith(registry, environmentId);
      expect(harness.readEnvironmentScope).not.toHaveBeenCalled();
    }),
  );

  it.effect("passes a wrapped failure through unchanged", () =>
    Effect.gen(function* () {
      const failure = new Error("upload failed");
      harness.readEnvironmentScope.mockReturnValue(true);
      harness.createUploadUrlRun.mockReturnValue(Effect.fail(failure));

      const exit = yield* Effect.exit(
        attachmentEnvironment.createUploadUrl.run(AtomRegistry.make(), uploadInput),
      );

      expect(Exit.isFailure(exit)).toBe(true);
      if (Exit.isSuccess(exit)) return;
      expect(Cause.squash(exit.cause)).toBe(failure);
    }),
  );

  it.effect("passes a wrapped defect through unchanged", () =>
    Effect.gen(function* () {
      const defect = new Error("unexpected defect");
      harness.readEnvironmentScope.mockReturnValue(true);
      harness.removeRun.mockReturnValue(Effect.die(defect));

      const exit = yield* Effect.exit(
        attachmentEnvironment.remove.run(AtomRegistry.make(), removeInput),
      );

      expect(Exit.isFailure(exit)).toBe(true);
      if (Exit.isSuccess(exit)) return;
      expect(Cause.squash(exit.cause)).toBe(defect);
    }),
  );
});
