import { CommandId, EnvironmentId, MessageId, ProjectId, ThreadId } from "@t3tools/contracts";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import type { DraftComposerAttachment } from "../lib/composerImages";
import { appAtomRegistry } from "./atom-registry";
import { threadOutboxManager } from "./thread-outbox";
import type { QueuedThreadCreation, QueuedThreadMessage } from "./thread-outbox-model";
import { clearThreadOutboxEnvironment, removeThreadOutboxMessage } from "./thread-outbox-removal";
import type { ComposerDraft } from "./use-composer-drafts";
import {
  clearComposerDraft,
  composerDraftsAtom,
  flushComposerDrafts,
  scheduleUnusedComposerAttachmentCleanup,
  waitForComposerDraftsLoaded,
} from "./use-composer-drafts";

vi.mock("./thread-outbox", async () => {
  const { Atom } = await import("effect/reactivity");
  return {
    threadOutboxManager: {
      remove: vi.fn(),
      clearEnvironment: vi.fn(),
      queuedMessagesByThreadKeyAtom: Atom.make<Record<string, ReadonlyArray<QueuedThreadMessage>>>(
        {},
      ).pipe(Atom.keepAlive),
    },
  };
});

vi.mock("./use-composer-drafts", async () => {
  const { Atom } = await import("effect/reactivity");
  return {
    composerDraftsAtom: Atom.make<Record<string, ComposerDraft>>({}).pipe(Atom.keepAlive),
    clearComposerDraft: vi.fn(),
    flushComposerDrafts: vi.fn(),
    scheduleUnusedComposerAttachmentCleanup: vi.fn(),
    waitForComposerDraftsLoaded: vi.fn(),
  };
});

const ENV = EnvironmentId.make("env-1");
const THREAD = ThreadId.make("thread-1");

const fileAttachment = (id: string): DraftComposerAttachment => ({
  id,
  type: "file",
  name: `${id}.txt`,
  mimeType: "text/plain",
  sizeBytes: 1,
  fileUri: `file:///${id}.txt`,
});

const creation = (): QueuedThreadCreation => ({
  projectId: ProjectId.make("project-1"),
  workspaceMode: "local",
  branch: null,
  worktreePath: null,
});

const queuedMessage = (overrides: Partial<QueuedThreadMessage> = {}): QueuedThreadMessage => ({
  environmentId: ENV,
  threadId: THREAD,
  messageId: MessageId.make("message-1"),
  commandId: CommandId.make("command-1"),
  text: "hello",
  attachments: [],
  createdAt: "2026-12-19T00:00:00.000Z",
  ...overrides,
});

const pendingDraft = (attachments: ReadonlyArray<DraftComposerAttachment> = []): ComposerDraft => ({
  text: "",
  attachments,
});

beforeEach(() => {
  vi.resetAllMocks();
  appAtomRegistry.set(threadOutboxManager.queuedMessagesByThreadKeyAtom, {});
  appAtomRegistry.set(composerDraftsAtom, {});
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("removeThreadOutboxMessage", () => {
  it("returns false and releases nothing when the manager cancels the removal", async () => {
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(null);
    const message = queuedMessage({ attachments: [fileAttachment("caller")] });
    const canRemove = () => false;

    await expect(removeThreadOutboxMessage(message, 4, canRemove)).resolves.toBe(false);

    expect(threadOutboxManager.remove).toHaveBeenCalledWith(message, 4, canRemove);
    expect(waitForComposerDraftsLoaded).not.toHaveBeenCalled();
    expect(clearComposerDraft).not.toHaveBeenCalled();
    expect(flushComposerDrafts).not.toHaveBeenCalled();
    expect(scheduleUnusedComposerAttachmentCleanup).not.toHaveBeenCalled();
  });

  it("releases the payload the manager removed, not the caller snapshot", async () => {
    const snapshot = queuedMessage({ attachments: [fileAttachment("snapshot")] });
    const removed = queuedMessage({ attachments: [fileAttachment("accepted")] });
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);

    await expect(removeThreadOutboxMessage(snapshot)).resolves.toBe(true);

    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledTimes(1);
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith(removed.attachments);
  });

  it("schedules a removed message without creation at once and never waits for drafts", async () => {
    const removed = queuedMessage({ attachments: [fileAttachment("a"), fileAttachment("b")] });
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(waitForComposerDraftsLoaded).not.toHaveBeenCalled();
    expect(flushComposerDrafts).not.toHaveBeenCalled();
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith(removed.attachments);
  });

  it("keeps the pending-task draft of a creation still live in the queue", async () => {
    const removed = queuedMessage({
      creation: creation(),
      attachments: [fileAttachment("queued")],
    });
    appAtomRegistry.set(threadOutboxManager.queuedMessagesByThreadKeyAtom, {
      "env-1:thread-1": [queuedMessage({ messageId: removed.messageId })],
    });
    appAtomRegistry.set(composerDraftsAtom, {
      [`pending-task:${removed.messageId}`]: pendingDraft([fileAttachment("draft")]),
    });
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(waitForComposerDraftsLoaded).toHaveBeenCalledTimes(1);
    expect(clearComposerDraft).not.toHaveBeenCalled();
    expect(flushComposerDrafts).not.toHaveBeenCalled();
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith(removed.attachments);
  });

  it("clears an orphaned pending-task draft, releases its files and flushes before cleanup", async () => {
    const removed = queuedMessage({
      creation: creation(),
      attachments: [fileAttachment("queued")],
    });
    const draftAttachment = fileAttachment("draft");
    appAtomRegistry.set(threadOutboxManager.queuedMessagesByThreadKeyAtom, {
      "env-1:thread-1": [queuedMessage({ messageId: MessageId.make("other") })],
    });
    appAtomRegistry.set(composerDraftsAtom, {
      [`pending-task:${removed.messageId}`]: pendingDraft([draftAttachment]),
    });
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);
    const order: string[] = [];
    vi.mocked(flushComposerDrafts).mockImplementation(async () => {
      order.push("flush");
    });
    vi.mocked(scheduleUnusedComposerAttachmentCleanup).mockImplementation(() => {
      order.push("schedule");
    });

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(clearComposerDraft).toHaveBeenCalledWith(`pending-task:${removed.messageId}`, {
      deferAttachmentCleanup: true,
    });
    expect(order).toEqual(["flush", "schedule"]);
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith([
      ...removed.attachments,
      draftAttachment,
    ]);
  });

  it("clears nothing and does not flush when the removed creation has no draft", async () => {
    const removed = queuedMessage({ creation: creation() });
    appAtomRegistry.set(composerDraftsAtom, {
      "pending-task:someone-else": pendingDraft([fileAttachment("unrelated")]),
    });
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(clearComposerDraft).not.toHaveBeenCalled();
    expect(flushComposerDrafts).not.toHaveBeenCalled();
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith(removed.attachments);
  });

  it("warns and schedules no cleanup when drafts fail to load, but still reports removal", async () => {
    const removed = queuedMessage({
      creation: creation(),
      attachments: [fileAttachment("queued")],
    });
    const failure = new Error("drafts unavailable");
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);
    vi.mocked(waitForComposerDraftsLoaded).mockRejectedValue(failure);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(warn).toHaveBeenCalledWith(
      "[thread-outbox] failed to clean up removed pending task drafts",
      failure,
    );
    expect(scheduleUnusedComposerAttachmentCleanup).not.toHaveBeenCalled();
  });

  it("warns and schedules no cleanup when flushing drafts fails, but still reports removal", async () => {
    const removed = queuedMessage({ creation: creation() });
    appAtomRegistry.set(composerDraftsAtom, {
      [`pending-task:${removed.messageId}`]: pendingDraft([fileAttachment("draft")]),
    });
    const failure = new Error("flush failed");
    vi.mocked(threadOutboxManager.remove).mockResolvedValue(removed);
    vi.mocked(flushComposerDrafts).mockRejectedValue(failure);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    await expect(removeThreadOutboxMessage(removed)).resolves.toBe(true);

    expect(clearComposerDraft).toHaveBeenCalled();
    expect(warn).toHaveBeenCalledWith(
      "[thread-outbox] failed to clean up removed pending task drafts",
      failure,
    );
    expect(scheduleUnusedComposerAttachmentCleanup).not.toHaveBeenCalled();
  });
});

describe("clearThreadOutboxEnvironment", () => {
  it("cleans exactly the messages the manager cleared", async () => {
    const first = queuedMessage({
      messageId: MessageId.make("message-1"),
      attachments: [fileAttachment("a")],
    });
    const second = queuedMessage({
      messageId: MessageId.make("message-2"),
      attachments: [fileAttachment("b"), fileAttachment("c")],
    });
    vi.mocked(threadOutboxManager.clearEnvironment).mockResolvedValue([first, second]);

    await clearThreadOutboxEnvironment(ENV);

    expect(threadOutboxManager.clearEnvironment).toHaveBeenCalledWith(ENV);
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledTimes(1);
    expect(scheduleUnusedComposerAttachmentCleanup).toHaveBeenCalledWith([
      ...first.attachments,
      ...second.attachments,
    ]);
  });
});
