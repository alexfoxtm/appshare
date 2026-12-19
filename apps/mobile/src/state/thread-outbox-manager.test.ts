import { CommandId, EnvironmentId, MessageId, ThreadId } from "@t3tools/contracts";
import { AtomRegistry } from "effect/reactivity";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import { createThreadOutboxManager, ThreadOutboxManagerError } from "./thread-outbox-manager";
import { flattenQueuedThreadMessages, type QueuedThreadMessage } from "./thread-outbox-model";
import {
  ThreadOutboxStorageError,
  type ThreadOutboxLoadResult,
  type ThreadOutboxStorage,
} from "./thread-outbox-storage";

const ENV = EnvironmentId.make("env-1");
const OTHER_ENV = EnvironmentId.make("env-2");
const THREAD = ThreadId.make("thread-1");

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

const storageError = (fileName = "corrupt.json"): ThreadOutboxStorageError =>
  new ThreadOutboxStorageError({
    operation: "read-message",
    environmentId: null,
    threadId: null,
    messageId: null,
    fileName,
    cause: new Error("corrupt"),
  });

interface Deferred<T> {
  readonly promise: Promise<T>;
  readonly resolve: (value: T) => void;
  readonly reject: (error: unknown) => void;
}

function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

interface StorageCall<TArgs, TResult> extends Deferred<TResult> {
  readonly args: TArgs;
}

function storageCall<TArgs, TResult>(args: TArgs): StorageCall<TArgs, TResult> {
  return { args, ...deferred<TResult>() };
}

/** A `ThreadOutboxStorage` whose every call is recorded and settled by the test. */
function createFakeStorage() {
  const loads: Array<StorageCall<undefined, ThreadOutboxLoadResult>> = [];
  const writes: Array<StorageCall<QueuedThreadMessage, void>> = [];
  const removes: Array<StorageCall<QueuedThreadMessage, void>> = [];
  const storage: ThreadOutboxStorage = {
    load: () => {
      const call = storageCall<undefined, ThreadOutboxLoadResult>(undefined);
      loads.push(call);
      return call.promise;
    },
    write: (message) => {
      const call = storageCall<QueuedThreadMessage, void>(message);
      writes.push(call);
      return call.promise;
    },
    remove: (message) => {
      const call = storageCall<QueuedThreadMessage, void>(message);
      removes.push(call);
      return call.promise;
    },
  };
  return { storage, loads, writes, removes };
}

type Manager = ReturnType<typeof createThreadOutboxManager>;
type FakeStorage = ReturnType<typeof createFakeStorage>;

let registry: ReturnType<typeof AtomRegistry.make>;

beforeEach(() => {
  registry = AtomRegistry.make();
});

afterEach(() => {
  registry.dispose();
  vi.restoreAllMocks();
});

const createManager = (storage: ThreadOutboxStorage) => {
  const warn = vi.fn<(message: string, error: unknown) => void>();
  return { manager: createThreadOutboxManager({ registry, storage, warn }), warn };
};

/** Lets the manager's serialized promise chain reach its next storage call. */
const flush = async (ticks = 8): Promise<void> => {
  for (let tick = 0; tick < ticks; tick += 1) {
    await Promise.resolve();
  }
};

/** Keeps a rejection handled while the test settles other work before asserting on it. */
function handled<T>(promise: Promise<T>): Promise<T> {
  promise.catch(() => undefined);
  return promise;
}

const rejection = (promise: Promise<unknown>): Promise<unknown> =>
  promise.then(
    () => {
      throw new Error("expected the promise to reject");
    },
    (error: unknown) => error,
  );

const allMessages = (manager: Manager): ReadonlyArray<QueuedThreadMessage> =>
  flattenQueuedThreadMessages(registry.get(manager.queuedMessagesByThreadKeyAtom));

const enqueueSettled = async (
  manager: Manager,
  fake: FakeStorage,
  message: QueuedThreadMessage,
): Promise<void> => {
  const writeIndex = fake.writes.length;
  const enqueued = manager.enqueue(message);
  await flush();
  fake.writes[writeIndex]!.resolve();
  await enqueued;
};

describe("load", () => {
  it("shares one storage read between concurrent calls and reads nothing new after success", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);

    const first = manager.load();
    const second = manager.load();

    expect(second).toBe(first);
    await flush();
    expect(fake.loads).toHaveLength(1);

    fake.loads[0]!.resolve({ messages: [], errors: [] });
    await expect(first).resolves.toBe(true);

    await expect(manager.load()).resolves.toBe(true);
    expect(fake.loads).toHaveLength(1);
  });

  it("prepends recovered messages before ones already in the registry", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    // Same thread and timestamp: the grouped queue's stable sort keeps the order the load chose.
    const current = queuedMessage({ messageId: MessageId.make("current") });
    registry.set(manager.queuedMessagesByThreadKeyAtom, { "env-1:thread-1": [current] });

    const load = manager.load();
    await flush();
    const recovered = queuedMessage({ messageId: MessageId.make("recovered") });
    fake.loads[0]!.resolve({ messages: [recovered], errors: [] });
    await expect(load).resolves.toBe(true);

    expect(allMessages(manager)).toEqual([recovered, current]);
    expect(allMessages(manager)[0]).toBe(recovered);
    expect(allMessages(manager)[1]).toBe(current);
  });

  it("skips a persisted id that is already in the registry", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const current = queuedMessage({ text: "current" });
    registry.set(manager.queuedMessagesByThreadKeyAtom, { "env-1:thread-1": [current] });

    const load = manager.load();
    await flush();
    fake.loads[0]!.resolve({ messages: [queuedMessage({ text: "persisted" })], errors: [] });
    await expect(load).resolves.toBe(true);

    expect(allMessages(manager)).toEqual([current]);
    expect(allMessages(manager)[0]).toBe(current);
  });

  it("skips a persisted id whose revision moved before the read finished", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const persisted = queuedMessage({ text: "persisted" });

    const load = manager.load();
    await flush();

    const enqueued = queuedMessage({ text: "enqueued" });
    const enqueue = manager.enqueue(enqueued);
    fake.loads[0]!.resolve({ messages: [persisted], errors: [] });
    await expect(load).resolves.toBe(true);

    await flush();
    fake.writes[0]!.resolve();
    await enqueue;

    expect(allMessages(manager)).toEqual([enqueued]);
    expect(allMessages(manager)[0]).toBe(enqueued);
  });

  it("does not resurrect a removed message from a later read", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);

    const removal = manager.remove(message);
    await flush();
    fake.removes[0]!.resolve();
    await expect(removal).resolves.toBe(message);

    const load = manager.load();
    await flush();
    fake.loads[0]!.resolve({ messages: [message], errors: [] });
    await expect(load).resolves.toBe(true);

    expect(allMessages(manager)).toEqual([]);
  });

  it("publishes readable messages, resolves false after warning, and retries the read", async () => {
    const fake = createFakeStorage();
    const { manager, warn } = createManager(fake.storage);
    const recovered = queuedMessage({ messageId: MessageId.make("recovered") });

    const load = manager.load();
    await flush();
    fake.loads[0]!.resolve({ messages: [recovered], errors: [storageError()] });

    await expect(load).resolves.toBe(false);
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn).toHaveBeenCalledWith(
      "[thread-outbox] failed to load persisted messages",
      expect.objectContaining({ operation: "load" }),
    );
    expect(allMessages(manager)).toEqual([recovered]);

    const retry = manager.load();
    await flush();
    expect(fake.loads).toHaveLength(2);
    fake.loads[1]!.resolve({ messages: [], errors: [] });
    await expect(retry).resolves.toBe(true);
  });
});

describe("enqueue", () => {
  it("replaces a same-id entry instead of duplicating it", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const first = queuedMessage({ text: "first" });
    const second = queuedMessage({ text: "second" });

    await enqueueSettled(manager, fake, first);
    await enqueueSettled(manager, fake, second);

    expect(allMessages(manager)).toEqual([second]);
    expect(allMessages(manager)[0]).toBe(second);
    expect(fake.writes.map((call) => call.args)).toEqual([first, second]);
  });

  it("keeps a newer same-id entry when the older write rolls back", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const older = queuedMessage({ text: "older" });
    const newer = queuedMessage({ text: "newer" });

    const olderEnqueue = handled(manager.enqueue(older));
    await flush();
    const newerEnqueue = manager.enqueue(newer);

    fake.writes[0]!.reject(new Error("disk full"));

    await expect(olderEnqueue).rejects.toMatchObject({ operation: "enqueue" });
    expect(allMessages(manager)).toEqual([newer]);
    expect(fake.removes).toHaveLength(0);

    await flush();
    fake.writes[1]!.resolve();
    await newerEnqueue;
    expect(allMessages(manager)).toEqual([newer]);
  });

  it("removes a failed entry and its persisted copy when no same-id entry remains", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();

    const enqueue = handled(manager.enqueue(message));
    await flush();
    fake.writes[0]!.reject(new Error("disk full"));
    await flush();

    expect(allMessages(manager)).toEqual([]);
    expect(fake.removes).toHaveLength(1);
    expect(fake.removes[0]!.args).toBe(message);

    fake.removes[0]!.resolve();
    await expect(enqueue).rejects.toMatchObject({
      operation: "enqueue",
      messageId: message.messageId,
    });
  });

  it("does not let a failed compensating remove mask the enqueue rejection", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    const writeFailure = new Error("disk full");

    const enqueue = handled(manager.enqueue(message));
    await flush();
    fake.writes[0]!.reject(writeFailure);
    await flush();
    fake.removes[0]!.reject(new Error("remove failed"));

    const error = await rejection(enqueue);
    expect(error).toBeInstanceOf(ThreadOutboxManagerError);
    expect(error).toMatchObject({ operation: "enqueue" });
    expect((error as ThreadOutboxManagerError).cause).toBe(writeFailure);
  });
});

describe("confirmQueued", () => {
  it("confirms only the same object reference", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);

    await expect(manager.confirmQueued(message)).resolves.toBe(true);
    await expect(manager.confirmQueued({ ...message })).resolves.toBe(false);

    const removal = manager.remove(message);
    await flush();
    fake.removes[0]!.resolve();
    await expect(removal).resolves.toBe(message);

    await expect(manager.confirmQueued(message)).resolves.toBe(false);
  });
});

describe("update", () => {
  it("returns false without writing for a missing message or a stale revision", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);

    await expect(manager.update(queuedMessage())).resolves.toBe(false);
    expect(fake.writes).toHaveLength(0);

    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);

    await expect(manager.update({ ...message, text: "stale" }, revision - 1)).resolves.toBe(false);
    expect(fake.writes).toHaveLength(1);
  });

  it("rejects with the update operation when the write fails", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);

    const update = handled(manager.update({ ...message, text: "next" }, revision));
    await flush();
    fake.writes[1]!.reject(new Error("disk full"));

    await expect(update).rejects.toMatchObject({ operation: "update" });
  });

  it("rewrites the winning entry and returns false when the revision changes during the write", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);
    const updated = { ...message, text: "updated" };
    const newer = { ...message, text: "newer" };

    const update = manager.update(updated, revision);
    await flush();
    const enqueue = manager.enqueue(newer);

    fake.writes[1]!.resolve();
    await flush();
    expect(fake.writes[2]!.args).toBe(newer);
    fake.writes[2]!.resolve();

    await expect(update).resolves.toBe(false);
    await flush();
    fake.writes[3]!.resolve();
    await enqueue;

    expect(allMessages(manager)).toEqual([newer]);
  });

  it("replaces the entry, bumps its revision and returns true on success", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);
    const updated = { ...message, text: "updated" };

    const update = manager.update(updated, revision);
    await flush();
    fake.writes[1]!.resolve();
    await expect(update).resolves.toBe(true);

    expect(allMessages(manager)).toEqual([updated]);
    expect(allMessages(manager)[0]).toBe(updated);
    expect(manager.revisionOf(message.messageId)).toBe(revision + 1);
  });
});

describe("modify", () => {
  it("does not call change for a missing message", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const change = vi.fn((message: QueuedThreadMessage) => message);

    await expect(manager.modify(MessageId.make("missing"), change)).resolves.toBe(false);
    expect(change).not.toHaveBeenCalled();
    expect(fake.writes).toHaveLength(0);
  });

  it("returns false when change keeps the message", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const change = vi.fn(() => null);

    await expect(manager.modify(message.messageId, change)).resolves.toBe(false);
    expect(change).toHaveBeenCalledTimes(1);
    expect(fake.writes).toHaveLength(1);
  });

  it("rewrites the winner and returns false when the entry is replaced during the write", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const next = { ...message, text: "modified" };
    const newer = { ...message, text: "newer" };

    const modify = manager.modify(message.messageId, () => next);
    await flush();
    const enqueue = manager.enqueue(newer);

    fake.writes[1]!.resolve();
    await flush();
    expect(fake.writes[2]!.args).toBe(newer);
    fake.writes[2]!.resolve();

    await expect(modify).resolves.toBe(false);
    await flush();
    fake.writes[3]!.resolve();
    await enqueue;

    expect(allMessages(manager)).toEqual([newer]);
  });

  it("maps the entry in place and bumps its revision on success", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);
    const next = { ...message, text: "edited" };
    const change = vi.fn(() => next);

    const modify = manager.modify(message.messageId, change);
    await flush();
    fake.writes[1]!.resolve();
    await expect(modify).resolves.toBe(true);

    expect(change).toHaveBeenCalledWith(message);
    expect(allMessages(manager)).toEqual([next]);
    expect(allMessages(manager)[0]).toBe(next);
    expect(manager.revisionOf(message.messageId)).toBe(revision + 1);
  });
});

describe("remove", () => {
  it("returns null without touching storage for a stale revision or a refused removal", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);

    await expect(manager.remove(message, revision - 1)).resolves.toBeNull();
    await expect(manager.remove(message, revision, () => false)).resolves.toBeNull();
    expect(fake.removes).toHaveLength(0);
  });

  it("rejects with the remove operation when storage fails", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);

    const removal = handled(manager.remove(message, manager.revisionOf(message.messageId)));
    await flush();
    fake.removes[0]!.reject(new Error("disk full"));

    await expect(removal).rejects.toMatchObject({ operation: "remove" });
  });

  it("rewrites the live winner and returns null when the removal is canceled during the write", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);
    const newer = { ...message, text: "newer" };

    const removal = manager.remove(message, revision);
    await flush();
    const enqueue = manager.enqueue(newer);

    fake.removes[0]!.resolve();
    await flush();
    expect(fake.writes[1]!.args).toBe(newer);
    fake.writes[1]!.resolve();

    await expect(removal).resolves.toBeNull();
    await flush();
    fake.writes[2]!.resolve();
    await enqueue;

    expect(allMessages(manager)).toEqual([newer]);
  });

  it("rejects with the remove operation when the winner rewrite fails", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const revision = manager.revisionOf(message.messageId);
    const newer = { ...message, text: "newer" };

    const removal = handled(manager.remove(message, revision));
    await flush();
    const enqueue = manager.enqueue(newer);

    fake.removes[0]!.resolve();
    await flush();
    fake.writes[1]!.reject(new Error("disk full"));

    await expect(removal).rejects.toMatchObject({ operation: "remove" });
    await flush();
    fake.writes[2]!.resolve();
    await enqueue;
  });

  it("returns the live entry, drops it and bumps its revision", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const message = queuedMessage();
    await enqueueSettled(manager, fake, message);
    const updated = { ...message, text: "updated" };
    const update = manager.update(updated, manager.revisionOf(message.messageId));
    await flush();
    fake.writes[1]!.resolve();
    await expect(update).resolves.toBe(true);
    const stale = { ...message, text: "stale" };

    const removal = manager.remove(stale, 2);
    await flush();
    fake.removes[0]!.resolve();

    await expect(removal).resolves.toBe(updated);
    expect(fake.removes[0]!.args).toBe(stale);
    expect(allMessages(manager)).toEqual([]);
    expect(manager.revisionOf(message.messageId)).toBe(3);

    await expect(manager.update(updated, 2)).resolves.toBe(false);
  });
});

describe("clearEnvironment", () => {
  it("rejects with the clear-environment-load operation and removes nothing when the read fails", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);

    const clear = handled(manager.clearEnvironment(ENV));
    await flush();
    fake.loads[0]!.reject(new Error("offline"));
    await expect(clear).rejects.toMatchObject({ operation: "clear-environment-load" });
    expect(fake.removes).toHaveLength(0);

    const partial = handled(manager.clearEnvironment(ENV));
    await flush();
    fake.loads[1]!.resolve({ messages: [], errors: [storageError()] });
    await expect(partial).rejects.toMatchObject({ operation: "clear-environment-load" });
    expect(fake.removes).toHaveLength(0);
  });

  it("removes only that environment's messages whose revision still matches the request", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const target = queuedMessage({ messageId: MessageId.make("target") });
    const other = queuedMessage({ environmentId: OTHER_ENV, messageId: MessageId.make("other") });

    const clear = manager.clearEnvironment(ENV);
    await flush();
    fake.loads[0]!.resolve({ messages: [target, other], errors: [] });
    await flush();
    expect(fake.removes.map((call) => call.args)).toEqual([target]);
    fake.removes[0]!.resolve();

    const removed = await clear;
    expect(removed).toEqual([target]);
    expect(removed[0]).toBe(target);
    expect(allMessages(manager)).toEqual([other]);
  });

  it("keeps a message whose revision moved during the removal and rewrites it", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const persisted = queuedMessage({ text: "persisted" });

    const clear = manager.clearEnvironment(ENV);
    await flush();
    fake.loads[0]!.resolve({ messages: [persisted], errors: [] });
    await flush();
    expect(fake.removes).toHaveLength(1);

    const newer = { ...persisted, text: "newer" };
    const enqueue = manager.enqueue(newer);
    fake.removes[0]!.resolve();
    await flush();

    expect(fake.writes[0]!.args).toBe(newer);
    fake.writes[0]!.resolve();
    await expect(clear).resolves.toEqual([]);

    await flush();
    fake.writes[1]!.resolve();
    await enqueue;
    expect(allMessages(manager)).toEqual([newer]);
  });

  it("warns and keeps a message whose remove fails", async () => {
    const fake = createFakeStorage();
    const { manager, warn } = createManager(fake.storage);
    const persisted = queuedMessage();

    const clear = manager.clearEnvironment(ENV);
    await flush();
    fake.loads[0]!.resolve({ messages: [persisted], errors: [] });
    await flush();
    fake.removes[0]!.reject(new Error("disk full"));

    await expect(clear).resolves.toEqual([]);
    expect(warn).toHaveBeenCalledWith(
      "[thread-outbox] failed to clear persisted message",
      expect.objectContaining({ operation: "clear-environment-remove" }),
    );
    expect(allMessages(manager)).toEqual([persisted]);
  });

  it("returns only the removed messages and keeps other environments and later revisions", async () => {
    const fake = createFakeStorage();
    const { manager } = createManager(fake.storage);
    const first = queuedMessage({ messageId: MessageId.make("a-1") });
    const second = queuedMessage({ messageId: MessageId.make("a-2") });
    const other = queuedMessage({ environmentId: OTHER_ENV, messageId: MessageId.make("b-1") });

    const clear = manager.clearEnvironment(ENV);
    await flush();
    fake.loads[0]!.resolve({ messages: [first, second, other], errors: [] });
    await flush();
    expect(fake.removes.map((call) => call.args)).toEqual([first, second]);

    fake.removes[0]!.resolve();
    const newer = { ...second, text: "newer" };
    const enqueue = manager.enqueue(newer);
    fake.removes[1]!.resolve();
    await flush();

    expect(fake.writes[0]!.args).toBe(newer);
    fake.writes[0]!.resolve();
    const removed = await clear;
    expect(removed).toEqual([first]);
    expect(removed[0]).toBe(first);

    await flush();
    fake.writes[1]!.resolve();
    await enqueue;

    expect(allMessages(manager)).toEqual([newer, other]);
  });
});
