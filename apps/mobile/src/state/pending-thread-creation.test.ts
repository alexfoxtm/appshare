import { describe, expect, it } from "vite-plus/test";
import {
  CommandId,
  EnvironmentId,
  MessageId,
  ProjectId,
  ProviderInstanceId,
  ThreadId,
} from "@t3tools/contracts";
import { threadKey } from "@t3tools/client-runtime/state/entities";
import type { EnvironmentThreadShell } from "@t3tools/client-runtime/state/shell";
import { asLaunchingThread } from "@t3tools/client-runtime/state/thread-inbox";

import { deriveUnsentThreadTitle } from "../lib/projectThreadStartTurn";
import {
  pendingThreadCreationShell,
  resolvePendingThreadCreation,
  selectThreadCreationDetail,
  withLaunchingThreads,
  type PendingThreadCreation,
  type PendingThreadCreationOutcome,
} from "./pending-thread-creation";
import type { QueuedThreadMessage } from "./thread-outbox-model";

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
  creation: {
    projectId: ProjectId.make("project-1"),
    workspaceMode: "local",
    branch: null,
    worktreePath: null,
  },
  modelSelection: { instanceId: ProviderInstanceId.make("codex"), model: "gpt-5" },
  ...overrides,
});

const creation = (queuedMessage: QueuedThreadMessage = message()): PendingThreadCreation => ({
  message: queuedMessage,
  outcome: null,
});
const delivered: PendingThreadCreationOutcome = {
  kind: "delivered",
  message: message(),
} as const;
const failed: PendingThreadCreationOutcome = {
  kind: "failed",
  message: message(),
  reason: "no",
} as const;

const detail = (
  messageIds: ReadonlyArray<string> = [],
  runStatuses: ReadonlyArray<string> = [],
) => ({
  messages: messageIds.map((id) => ({ id })),
  runs: runStatuses.map((status) => ({ status })),
});

const shell = (queuedMessage: QueuedThreadMessage = message()): EnvironmentThreadShell => {
  const result = pendingThreadCreationShell(queuedMessage);
  if (result === null) throw new Error("expected a thread shell");
  return result;
};

describe("selectThreadCreationDetail", () => {
  const ref = { environmentId: ENV, threadId: THREAD };
  const queued = message();

  const cases: ReadonlyArray<{
    name: string;
    threadKey: string | null;
    queuedMessagesByThreadKey: Readonly<
      Record<string, ReadonlyArray<QueuedThreadMessage> | undefined>
    >;
    outcomes: Readonly<Record<string, PendingThreadCreationOutcome | undefined>>;
    expected: { pendingCreation: PendingThreadCreation | null; detailRef: typeof ref | null };
  }> = [
    {
      name: "no selected key keeps the ref with no pending creation",
      threadKey: null,
      queuedMessagesByThreadKey: { "env-1:thread-1": [queued] },
      outcomes: {},
      expected: { pendingCreation: null, detailRef: ref },
    },
    {
      name: "a queued creation hides the detail ref until delivered",
      threadKey: "env-1:thread-1",
      queuedMessagesByThreadKey: { "env-1:thread-1": [queued] },
      outcomes: {},
      expected: { pendingCreation: creation(queued), detailRef: null },
    },
    {
      name: "a delivered queued creation exposes the detail ref",
      threadKey: "env-1:thread-1",
      queuedMessagesByThreadKey: { "env-1:thread-1": [queued] },
      outcomes: { "env-1:thread-1": delivered },
      expected: {
        pendingCreation: { message: queued, outcome: delivered },
        detailRef: ref,
      },
    },
    {
      name: "a failed outcome still shows the preparing row and hides the detail ref",
      threadKey: "env-1:thread-1",
      queuedMessagesByThreadKey: { "env-1:thread-1": [] },
      outcomes: { "env-1:thread-1": failed },
      expected: {
        pendingCreation: { message: failed.message, outcome: failed },
        detailRef: null,
      },
    },
    {
      name: "a queued message without creation is not a pending creation",
      threadKey: "env-1:thread-1",
      queuedMessagesByThreadKey: {
        "env-1:thread-1": [message({ creation: undefined })],
      },
      outcomes: {},
      expected: { pendingCreation: null, detailRef: ref },
    },
    {
      name: "a creation later in the queue is used when an earlier message has none",
      threadKey: "env-1:thread-1",
      queuedMessagesByThreadKey: {
        "env-1:thread-1": [message({ creation: undefined }), queued],
      },
      outcomes: {},
      expected: { pendingCreation: creation(queued), detailRef: null },
    },
  ];

  it.each(cases)("$name", (input) => {
    expect(
      selectThreadCreationDetail({
        threadRef: ref,
        threadKey: input.threadKey,
        queuedMessagesByThreadKey: input.queuedMessagesByThreadKey,
        outcomes: input.outcomes,
      }),
    ).toEqual(input.expected);
  });
});

describe("resolvePendingThreadCreation", () => {
  const current = creation();
  const failedCreation: PendingThreadCreation = { message: failed.message, outcome: failed };
  const messageId = current.message.messageId;

  const cases: ReadonlyArray<{
    name: string;
    threadKey: string | null;
    pending: PendingThreadCreation | null;
    previous: PendingThreadCreation | null;
    detail: ReturnType<typeof detail> | null;
    expected: PendingThreadCreation | null;
  }> = [
    {
      name: "no selected key resolves to nothing",
      threadKey: null,
      pending: current,
      previous: null,
      detail: null,
      expected: null,
    },
    {
      name: "no pending or previous creation resolves to nothing",
      threadKey: "env-1:thread-1",
      pending: null,
      previous: null,
      detail: detail([], ["running"]),
      expected: null,
    },
    {
      name: "a creation for another thread does not resolve for this key",
      threadKey: "env-1:thread-2",
      pending: current,
      previous: null,
      detail: null,
      expected: null,
    },
    {
      name: "a pending creation resolves itself before any detail arrives",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: null,
      expected: current,
    },
    {
      name: "previous fills in when pending is gone",
      threadKey: "env-1:thread-1",
      pending: null,
      previous: current,
      detail: null,
      expected: current,
    },
    {
      name: "a failed creation stays even when its run failed",
      threadKey: "env-1:thread-1",
      pending: failedCreation,
      previous: null,
      detail: detail([], ["failed"]),
      expected: failedCreation,
    },
    {
      name: "a failed run hides the creation",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], ["failed"]),
      expected: null,
    },
    {
      name: "a cancelled run hides the creation",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], ["cancelled"]),
      expected: null,
    },
    {
      name: "an interrupted run hides the creation",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], ["interrupted"]),
      expected: null,
    },
    {
      name: "a running run keeps the creation until the message is loaded",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], ["running"]),
      expected: current,
    },
    {
      name: "a loaded message hides the creation while the run is running",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([messageId], ["running"]),
      expected: null,
    },
    {
      name: "a completed run keeps the creation while the message is loaded elsewhere",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], ["completed"]),
      expected: current,
    },
    {
      name: "no run yet keeps the creation",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([], []),
      expected: current,
    },
    {
      name: "a loaded message hides the creation once the run completed",
      threadKey: "env-1:thread-1",
      pending: current,
      previous: null,
      detail: detail([messageId], ["completed"]),
      expected: null,
    },
  ];

  it.each(cases)("$name", (input) => {
    expect(
      resolvePendingThreadCreation({
        threadKey: input.threadKey,
        pending: input.pending,
        previous: input.previous,
        detail: input.detail,
      }),
    ).toEqual(input.expected);
  });
});

describe("withLaunchingThreads", () => {
  const baseShell = shell();
  const launchForShell = message();
  const launchForNewThread = message({
    threadId: ThreadId.make("thread-2"),
    messageId: MessageId.make("message-2"),
    commandId: CommandId.make("command-2"),
  });
  const firstLaunchForNewThread = message({
    threadId: ThreadId.make("thread-3"),
    messageId: MessageId.make("message-3"),
    commandId: CommandId.make("command-3"),
    text: "first",
  });
  const lastLaunchForNewThread = message({
    threadId: ThreadId.make("thread-3"),
    messageId: MessageId.make("message-4"),
    commandId: CommandId.make("command-4"),
    text: "second",
  });

  const cases: ReadonlyArray<{
    name: string;
    threads: ReadonlyArray<EnvironmentThreadShell>;
    launches: ReadonlyArray<QueuedThreadMessage>;
    hiddenThreadKeys: ReadonlySet<string>;
    expected: ReadonlyArray<EnvironmentThreadShell>;
    sameArray?: boolean;
  }> = [
    {
      name: "no threads and no launches stay empty",
      threads: [],
      launches: [],
      hiddenThreadKeys: new Set(),
      expected: [],
    },
    {
      name: "threads without launches keep the same array",
      threads: [baseShell],
      launches: [],
      hiddenThreadKeys: new Set(),
      expected: [baseShell],
      sameArray: true,
    },
    {
      name: "a launch for an existing thread marks that shell as launching",
      threads: [baseShell],
      launches: [launchForShell],
      hiddenThreadKeys: new Set(),
      expected: [asLaunchingThread(baseShell)],
    },
    {
      name: "a launch for a new thread joins the list as a preparing shell",
      threads: [baseShell],
      launches: [launchForNewThread],
      hiddenThreadKeys: new Set(),
      expected: [baseShell, asLaunchingThread(shell(launchForNewThread))],
    },
    {
      name: "a hidden launch keeps the same array",
      threads: [baseShell],
      launches: [launchForShell],
      hiddenThreadKeys: new Set([threadKey(launchForShell)]),
      expected: [baseShell],
      sameArray: true,
    },
    {
      name: "a launch without a model selection cannot build a shell",
      threads: [],
      launches: [message({ modelSelection: undefined })],
      hiddenThreadKeys: new Set(),
      expected: [],
    },
    {
      name: "two launches for one new thread produce one row and the last launch wins",
      threads: [],
      launches: [firstLaunchForNewThread, lastLaunchForNewThread],
      hiddenThreadKeys: new Set(),
      expected: [asLaunchingThread(shell(lastLaunchForNewThread))],
    },
  ];

  it.each(cases)("$name", (input) => {
    const result = withLaunchingThreads({
      threads: input.threads,
      launches: input.launches,
      hiddenThreadKeys: input.hiddenThreadKeys,
    });
    if (input.sameArray) {
      expect(result).toBe(input.threads);
    }
    expect(result).toEqual(input.expected);
  });
});

describe("pendingThreadCreationShell", () => {
  it("returns null without a creation", () => {
    expect(pendingThreadCreationShell(message({ creation: undefined }))).toBeNull();
  });

  it("returns null without a model selection", () => {
    expect(pendingThreadCreationShell(message({ modelSelection: undefined }))).toBeNull();
  });

  it("builds a shell from the creation and model selection with the derived title", () => {
    const queued = message();
    const result = pendingThreadCreationShell(queued);

    expect(result).not.toBeNull();
    expect(result?.id).toBe(queued.threadId);
    expect(result?.projectId).toBe(ProjectId.make("project-1"));
    expect(result?.title).toBe(deriveUnsentThreadTitle(queued));
  });
});
