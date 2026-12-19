import { describe, expect, it } from "vite-plus/test";
import {
  CommandId,
  DEFAULT_PROVIDER_INTERACTION_MODE,
  EnvironmentId,
  MessageId,
  ProjectId,
  PROVIDER_SEND_TURN_MAX_FILE_BYTES,
  ProviderInstanceId,
  ThreadId,
  type ModelSelection,
} from "@t3tools/contracts";
import { fileAttachmentTooLargeMessage } from "@t3tools/client-runtime/state/attachments";

import type { DraftComposerAttachment } from "../lib/composerImages";
import {
  decodeQueuedThreadMessage,
  encodeQueuedThreadMessage,
  groupQueuedThreadMessages,
  isQueuedThreadCreationSendable,
  modelSelectionsEqual,
  resolveQueuedThreadSettings,
  resolveThreadOutboxDispatchStep,
  resolveThreadOutboxFailureAction,
  type QueuedThreadCreation,
  type QueuedThreadMessage,
  type ThreadOutboxCommandStage,
  type ThreadOutboxDeliveryAction,
} from "./thread-outbox-model";

const ENV = EnvironmentId.make("env-1");
const THREAD = ThreadId.make("thread-1");

const message = (overrides: Partial<QueuedThreadMessage> = {}): QueuedThreadMessage => ({
  environmentId: ENV,
  threadId: THREAD,
  messageId: MessageId.make("message-1"),
  commandId: CommandId.make("command-1"),
  text: "hello",
  attachments: [],
  createdAt: "2026-12-19T00:00:00.000Z",
  ...overrides,
});

const selection = (instanceId: string, model: string, options?: unknown): ModelSelection =>
  ({
    instanceId: ProviderInstanceId.make(instanceId),
    model,
    ...(options === undefined ? {} : { options }),
  }) as unknown as ModelSelection;

const selectionWithOptions = (options: unknown): ModelSelection =>
  ({ ...selection("codex", "gpt-5"), options }) as unknown as ModelSelection;

const creation = (overrides: Partial<QueuedThreadCreation> = {}): QueuedThreadCreation => ({
  projectId: ProjectId.make("project-1"),
  workspaceMode: "local",
  branch: null,
  worktreePath: null,
  ...overrides,
});

const file: DraftComposerAttachment = {
  id: "f",
  type: "file",
  name: "a.txt",
  mimeType: "text/plain",
  sizeBytes: 1,
  fileUri: "file:///a.txt",
};

describe("groupQueuedThreadMessages", () => {
  it.each([
    { name: "empty input", messages: [], expected: {} },
    {
      name: "single message",
      messages: [message()],
      expected: { "env-1:thread-1": [message()] },
    },
    {
      name: "duplicate messageId keeps the later message only",
      messages: [
        message({ createdAt: "2026-12-19T00:00:00.000Z" }),
        message({ createdAt: "2026-12-19T00:01:00.000Z", text: "second" }),
      ],
      expected: {
        "env-1:thread-1": [message({ createdAt: "2026-12-19T00:01:00.000Z", text: "second" })],
      },
    },
    {
      name: "sorts a thread's queue by createdAt",
      messages: [
        message({ messageId: MessageId.make("later"), createdAt: "2026-12-19T00:01:00.000Z" }),
        message({ messageId: MessageId.make("earlier"), createdAt: "2026-12-19T00:00:00.000Z" }),
      ],
      expected: {
        "env-1:thread-1": [
          message({ messageId: MessageId.make("earlier"), createdAt: "2026-12-19T00:00:00.000Z" }),
          message({ messageId: MessageId.make("later"), createdAt: "2026-12-19T00:01:00.000Z" }),
        ],
      },
    },
    {
      name: "keeps environments apart for the same thread id",
      messages: [
        message(),
        message({
          environmentId: EnvironmentId.make("env-2"),
          messageId: MessageId.make("message-2"),
        }),
      ],
      expected: {
        "env-1:thread-1": [message()],
        "env-2:thread-1": [
          message({
            environmentId: EnvironmentId.make("env-2"),
            messageId: MessageId.make("message-2"),
          }),
        ],
      },
    },
  ])("$name", ({ messages, expected }) => {
    expect(groupQueuedThreadMessages(messages)).toEqual(expected);
  });
});

describe("modelSelectionsEqual", () => {
  it.each([
    {
      name: "equal values on different objects",
      left: selection("codex", "gpt-5"),
      right: selection("codex", "gpt-5"),
      expected: true,
    },
    {
      name: "different model",
      left: selection("codex", "gpt-5"),
      right: selection("codex", "gpt-4"),
      expected: false,
    },
    {
      name: "different instance",
      left: selection("codex", "gpt-5"),
      right: selection("claude", "gpt-5"),
      expected: false,
    },
    {
      name: "same options in the same key order",
      left: selectionWithOptions({ temperature: 1 }),
      right: selectionWithOptions({ temperature: 1 }),
      expected: true,
    },
    {
      name: "different option values",
      left: selectionWithOptions({ temperature: 1 }),
      right: selectionWithOptions({ temperature: 2 }),
      expected: false,
    },
    {
      name: "both options undefined",
      left: selectionWithOptions(undefined),
      right: selectionWithOptions(undefined),
      expected: true,
    },
  ])("$name", ({ left, right, expected }) => {
    expect(modelSelectionsEqual(left, right)).toBe(expected);
  });
});

describe("resolveThreadOutboxDispatchStep", () => {
  const fileAttachment = (sizeBytes: number) => [{ name: "a.txt", sizeBytes }];

  it.each([
    {
      name: "waits without touching the server",
      deliveryAction: "wait" as const,
      fileAttachments: [],
      serverConfig: null,
      expected: { step: "wait" as const },
    },
    {
      name: "removes when the delivery action says so",
      deliveryAction: "remove" as const,
      fileAttachments: [],
      serverConfig: { maxFileUploadBytes: 1000 },
      expected: { step: "remove" as const },
    },
    {
      name: "retries when the delivery action says so",
      deliveryAction: "retry" as const,
      fileAttachments: [],
      serverConfig: null,
      expected: { step: "retry" as const },
    },
    {
      name: "retries a send until the server config is known",
      deliveryAction: "send" as const,
      fileAttachments: [],
      serverConfig: null,
      expected: { step: "retry" as const },
    },
    {
      name: "sends without attachments when uploads are unsupported",
      deliveryAction: "send" as const,
      fileAttachments: [],
      serverConfig: { maxFileUploadBytes: undefined },
      expected: { step: "send" as const },
    },
    {
      name: "restores a file when the server has no upload limit support",
      deliveryAction: "send" as const,
      fileAttachments: fileAttachment(1),
      serverConfig: { maxFileUploadBytes: undefined },
      expected: {
        step: "restore" as const,
        reason: "This server does not support file attachments.",
      },
    },
    {
      name: "sends a file exactly at the advertised limit",
      deliveryAction: "send" as const,
      fileAttachments: fileAttachment(1000),
      serverConfig: { maxFileUploadBytes: 1000 },
      expected: { step: "send" as const },
    },
    {
      name: "restores a file over the advertised limit",
      deliveryAction: "send" as const,
      fileAttachments: fileAttachment(1001),
      serverConfig: { maxFileUploadBytes: 1000 },
      expected: {
        step: "restore" as const,
        reason: fileAttachmentTooLargeMessage("a.txt", 1000),
      },
    },
    {
      name: "clamps the advertised limit to the provider contract",
      deliveryAction: "send" as const,
      fileAttachments: fileAttachment(PROVIDER_SEND_TURN_MAX_FILE_BYTES + 1),
      serverConfig: { maxFileUploadBytes: PROVIDER_SEND_TURN_MAX_FILE_BYTES * 10 },
      expected: {
        step: "restore" as const,
        reason: fileAttachmentTooLargeMessage("a.txt", PROVIDER_SEND_TURN_MAX_FILE_BYTES),
      },
    },
  ])("$name", ({ deliveryAction, fileAttachments, serverConfig, expected }) => {
    expect(
      resolveThreadOutboxDispatchStep({
        // The delivery action union has no "retry"; the dispatch step still pins it.
        deliveryAction: deliveryAction as ThreadOutboxDeliveryAction,
        fileAttachments,
        serverConfig,
      }),
    ).toEqual(expected);
  });
});

describe("isQueuedThreadCreationSendable", () => {
  it.each([
    {
      name: "rejects a message without a creation",
      creation: undefined,
      text: "hello",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: false,
    },
    {
      name: "rejects a local creation with blank text",
      creation: creation(),
      text: "   ",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: false,
    },
    {
      name: "rejects a local creation without a model selection",
      creation: creation(),
      text: "hello",
      attachments: [],
      modelSelection: undefined,
      expected: false,
    },
    {
      name: "accepts a local creation with only an attachment",
      creation: creation(),
      text: "",
      attachments: [file],
      modelSelection: selection("codex", "gpt-5"),
      expected: true,
    },
    {
      name: "accepts a local creation with text",
      creation: creation(),
      text: "hello",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: true,
    },
    {
      name: "rejects a worktree creation with no branch or repository defaults",
      creation: creation({ workspaceMode: "worktree" }),
      text: "hello",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: false,
    },
    {
      name: "accepts a worktree creation with a branch",
      creation: creation({ workspaceMode: "worktree", branch: "main" }),
      text: "hello",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: true,
    },
    {
      name: "accepts a worktree creation starting from repository defaults",
      creation: creation({ workspaceMode: "worktree", startsFromRepositoryDefaults: true }),
      text: "hello",
      attachments: [],
      modelSelection: selection("codex", "gpt-5"),
      expected: true,
    },
  ])("$name", ({ creation: queuedCreation, text, attachments, modelSelection, expected }) => {
    const queued = message({ text, attachments, modelSelection, creation: queuedCreation });
    expect(isQueuedThreadCreationSendable(queued)).toBe(expected);
  });
});

describe("resolveThreadOutboxFailureAction", () => {
  it.each([
    {
      name: "interrupted delivery retries",
      stage: "start-turn" as ThreadOutboxCommandStage,
      error: new Error("x"),
      interrupted: true,
      expected: "retry" as const,
    },
    {
      name: "transient connection failure retries",
      stage: "settings-sync" as ThreadOutboxCommandStage,
      error: { _tag: "ConnectionTransientError" },
      interrupted: false,
      expected: "retry" as const,
    },
    {
      name: "authorization failure restores",
      stage: "start-turn" as ThreadOutboxCommandStage,
      error: { _tag: "EnvironmentAuthorizationError" },
      interrupted: false,
      expected: "restore" as const,
    },
    {
      name: "rejected dispatch command restores",
      stage: "start-turn" as ThreadOutboxCommandStage,
      error: { _tag: "OrchestrationDispatchCommandError" },
      interrupted: false,
      expected: "restore" as const,
    },
  ])("$name", ({ stage, error, interrupted, expected }) => {
    expect(resolveThreadOutboxFailureAction({ stage, error, interrupted })).toBe(expected);
  });
});

describe("resolveQueuedThreadSettings", () => {
  const modelA = selection("codex", "gpt-5");
  const modelB = selection("claude", "claude-sonnet");
  const thread = {
    modelSelection: modelA,
    runtimeMode: "full-access",
    interactionMode: "default",
  } as const;

  it.each([
    {
      name: "keeps the thread's settings by default",
      overrides: {},
      providers: [],
      expected: {
        modelSelection: modelA,
        runtimeMode: "full-access",
        interactionMode: "default",
      },
      expectedModel: modelA,
    },
    {
      name: "uses the queued model selection",
      overrides: { modelSelection: modelB },
      providers: [],
      expected: {
        modelSelection: modelB,
        runtimeMode: "full-access",
        interactionMode: "default",
      },
      expectedModel: modelB,
    },
    {
      name: "uses the queued runtime mode",
      overrides: { runtimeMode: "approval-required" as const },
      providers: [],
      expected: {
        modelSelection: modelA,
        runtimeMode: "approval-required",
        interactionMode: "default",
      },
      expectedModel: modelA,
    },
    {
      name: "uses the queued interaction mode",
      overrides: { interactionMode: "plan" as const },
      providers: [],
      expected: {
        modelSelection: modelA,
        runtimeMode: "full-access",
        interactionMode: "plan",
      },
      expectedModel: modelA,
    },
    {
      name: "forces default interaction mode for providers without the toggle",
      overrides: { interactionMode: "plan" as const },
      providers: [
        {
          instanceId: modelA.instanceId,
          showInteractionModeToggle: false,
          models: [],
        },
      ],
      expected: {
        modelSelection: modelA,
        runtimeMode: "full-access",
        interactionMode: DEFAULT_PROVIDER_INTERACTION_MODE,
      },
      expectedModel: modelA,
    },
    {
      name: "keeps plan interaction mode for providers with the toggle",
      overrides: { interactionMode: "plan" as const },
      providers: [
        {
          instanceId: modelA.instanceId,
          showInteractionModeToggle: true,
          models: [],
        },
      ],
      expected: {
        modelSelection: modelA,
        runtimeMode: "full-access",
        interactionMode: "plan",
      },
      expectedModel: modelA,
    },
  ])("$name", ({ overrides, providers, expected, expectedModel }) => {
    const resolved = resolveQueuedThreadSettings(message(overrides), thread, providers);
    expect(resolved).toEqual(expected);
    expect(resolved.modelSelection).toBe(expectedModel);
  });
});

describe("queued thread message serialization", () => {
  const full: QueuedThreadMessage = {
    environmentId: ENV,
    threadId: THREAD,
    messageId: MessageId.make("message-full"),
    commandId: CommandId.make("command-full"),
    text: "hello",
    restoreToDraft: true,
    attachments: [],
    modelSelection: selection("codex", "gpt-5", [{ id: "reasoningEffort", value: "high" }]),
    dispatchMode: "queue",
    compactBeforeSend: true,
    freshContext: true,
    runtimeMode: "full-access",
    interactionMode: "plan",
    creation: {
      projectId: ProjectId.make("project-1"),
      projectTitle: "Project",
      projectCwd: "/repo",
      workspaceMode: "worktree",
      branch: "main",
      worktreePath: "/repo/.worktrees/x",
      startFromOrigin: true,
      pullRequestReference: "owner/repo#1",
      repositories: ["/repo"],
      startsFromRepositoryDefaults: true,
    },
    createdAt: "2026-12-19T00:00:00.000Z",
  };

  it("round trips a complete message", () => {
    expect(decodeQueuedThreadMessage(encodeQueuedThreadMessage(full))).toEqual(full);
  });

  it("decodes schemaVersion 1 without newer fields and encodes it as version 4", () => {
    const decoded = decodeQueuedThreadMessage({
      schemaVersion: 1,
      environmentId: ENV,
      threadId: THREAD,
      messageId: MessageId.make("message-1"),
      commandId: CommandId.make("command-1"),
      text: "hello",
      attachments: [],
      createdAt: "2026-12-19T00:00:00.000Z",
    });

    expect(decoded).toEqual(message());
    expect(decoded).not.toHaveProperty("restoreToDraft");
    expect(decoded).not.toHaveProperty("modelSelection");
    expect(decoded).not.toHaveProperty("creation");

    const encoded = encodeQueuedThreadMessage(decoded) as Record<string, unknown>;
    expect(encoded.schemaVersion).toBe(4);
  });

  it("rejects an empty payload", () => {
    expect(() => decodeQueuedThreadMessage({})).toThrow();
  });
});
