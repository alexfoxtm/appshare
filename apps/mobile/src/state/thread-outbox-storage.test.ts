import { CommandId, EnvironmentId, MessageId, ThreadId } from "@t3tools/contracts";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const fake = vi.hoisted(() => {
  interface FakeFileState {
    readonly name: string;
    exists: boolean;
    text: string;
    textError: unknown;
    deleteError: unknown;
    textCalls: number;
    deleteCalls: number;
  }

  interface FakeDirectoryState {
    readonly path: string;
    readonly entries: Array<File | Directory>;
    listError: unknown;
    createError: unknown;
    readonly createCalls: Array<Record<string, unknown>>;
  }

  const files = new Map<string, FakeFileState>();
  const directories = new Map<string, FakeDirectoryState>();

  const childPath = (parent: string | Directory, name: string): string =>
    `${typeof parent === "string" ? parent : parent.path}/${name}`;

  class File {
    readonly path: string;
    readonly name: string;

    constructor(parent: string | Directory, name: string) {
      this.path = childPath(parent, name);
      this.name = name;
      if (!files.has(this.path)) {
        files.set(this.path, {
          name,
          exists: false,
          text: "",
          textError: null,
          deleteError: null,
          textCalls: 0,
          deleteCalls: 0,
        });
      }
    }

    private state(): FakeFileState {
      return files.get(this.path)!;
    }

    get exists(): boolean {
      return this.state().exists;
    }

    async text(): Promise<string> {
      const state = this.state();
      state.textCalls += 1;
      if (state.textError !== null) throw state.textError;
      return state.text;
    }

    delete(): void {
      const state = this.state();
      state.deleteCalls += 1;
      if (state.deleteError !== null) throw state.deleteError;
      state.exists = false;
    }
  }

  class Directory {
    readonly path: string;

    constructor(parent: string | Directory, name: string) {
      this.path = childPath(parent, name);
      if (!directories.has(this.path)) {
        directories.set(this.path, {
          path: this.path,
          entries: [],
          listError: null,
          createError: null,
          createCalls: [],
        });
      }
    }

    private state(): FakeDirectoryState {
      return directories.get(this.path)!;
    }

    create(options: Record<string, unknown>): void {
      const state = this.state();
      state.createCalls.push(options);
      if (state.createError !== null) throw state.createError;
    }

    list(): Array<File | Directory> {
      const state = this.state();
      if (state.listError !== null) throw state.listError;
      return state.entries;
    }
  }

  const writeFileAtomically = vi.fn(async (_file: File, _contents: string): Promise<void> => {});

  return {
    File,
    Directory,
    Paths: { document: "file:///documents" },
    files,
    directories,
    writeFileAtomically,
    reset: () => {
      files.clear();
      directories.clear();
      writeFileAtomically.mockReset();
      writeFileAtomically.mockImplementation(async () => undefined);
    },
  };
});

vi.mock("expo-file-system", () => ({
  Paths: fake.Paths,
  Directory: fake.Directory,
  File: fake.File,
}));

vi.mock("../lib/atomic-file", () => ({ writeFileAtomically: fake.writeFileAtomically }));

import {
  expoThreadOutboxStorage as storage,
  flushThreadOutboxWrites,
  ThreadOutboxStorageError,
} from "./thread-outbox-storage";
import { encodeQueuedThreadMessage, type QueuedThreadMessage } from "./thread-outbox-model";

const ENV = EnvironmentId.make("env-1");
const THREAD = ThreadId.make("thread-1");
const OUTBOX_PATH = `${fake.Paths.document}/thread-outbox`;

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

const outboxDirectory = () => {
  const existing = fake.directories.get(OUTBOX_PATH);
  if (existing) return existing;
  const created = new fake.Directory(fake.Paths.document, "thread-outbox");
  return fake.directories.get(created.path)!;
};

const fileState = (name: string) => {
  const path = `${OUTBOX_PATH}/${name}`;
  const existing = fake.files.get(path);
  if (existing) return existing;
  const created = new fake.File(OUTBOX_PATH, name);
  return fake.files.get(created.path)!;
};

const addFileEntry = (name: string, contents: string) => {
  const file = new fake.File(OUTBOX_PATH, name);
  const state = fake.files.get(file.path)!;
  state.text = contents;
  outboxDirectory().entries.push(file);
  return state;
};

const storedMessage = (queued: QueuedThreadMessage) =>
  JSON.stringify(encodeQueuedThreadMessage(queued));

const deferred = () => {
  let resolve!: () => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<void>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
};

const captureError = async (operation: Promise<unknown>): Promise<unknown> =>
  operation.catch((caught: unknown) => caught);

beforeEach(() => {
  fake.reset();
});

describe("expoThreadOutboxStorage.load", () => {
  it("creates the outbox directory idempotently and reads only .json file entries", async () => {
    const directory = outboxDirectory();
    const queued = message();
    addFileEntry("message-1.json", storedMessage(queued));
    addFileEntry("notes.txt", "not a message");
    directory.entries.push(new fake.Directory(OUTBOX_PATH, "nested"));

    const result = await storage.load();

    expect(result.messages).toEqual([queued]);
    expect(result.errors).toEqual([]);
    expect(directory.createCalls).toEqual([{ idempotent: true, intermediates: true }]);
    expect(fileState("notes.txt").textCalls).toBe(0);
  });

  it("returns readable messages in directory order", async () => {
    const first = message({ messageId: MessageId.make("message-z") });
    const second = message({ messageId: MessageId.make("message-a") });
    addFileEntry("z.json", storedMessage(first));
    addFileEntry("a.json", storedMessage(second));

    const result = await storage.load();

    expect(result.messages.map((queued) => queued.messageId)).toEqual([
      first.messageId,
      second.messageId,
    ]);
  });

  it("keeps going after a file fails to parse or decode", async () => {
    const readable = message({ messageId: MessageId.make("message-ok") });
    addFileEntry("parse.json", "{ not json");
    addFileEntry("ok.json", storedMessage(readable));
    addFileEntry("decode.json", "{}");

    const result = await storage.load();

    expect(result.messages).toEqual([readable]);
    expect(result.errors.map((error) => [error.operation, error.fileName])).toEqual([
      ["read-message", "parse.json"],
      ["read-message", "decode.json"],
    ]);
    expect(result.errors[0]).toBeInstanceOf(ThreadOutboxStorageError);
    expect(result.errors[0]?.cause).toBeInstanceOf(SyntaxError);
  });

  it("throws a load error when the directory cannot be listed", async () => {
    const failure = new Error("list failed");
    outboxDirectory().listError = failure;

    const error = await captureError(storage.load());

    expect(error).toBeInstanceOf(ThreadOutboxStorageError);
    expect(error).toMatchObject({
      _tag: "ThreadOutboxStorageError",
      operation: "load",
      fileName: null,
      cause: failure,
    });
  });

  it("throws a load error when the directory cannot be created", async () => {
    const failure = new Error("create failed");
    outboxDirectory().createError = failure;

    const error = await captureError(storage.load());

    expect(error).toBeInstanceOf(ThreadOutboxStorageError);
    expect(error).toMatchObject({
      _tag: "ThreadOutboxStorageError",
      operation: "load",
      fileName: null,
      cause: failure,
    });
  });
});

describe("expoThreadOutboxStorage.write", () => {
  it("writes the encoded message under the encoded message id", async () => {
    const queued = message({ messageId: MessageId.make("message/1") });

    await storage.write(queued);

    expect(fake.writeFileAtomically).toHaveBeenCalledWith(
      expect.objectContaining({ name: "message%2F1.json" }),
      storedMessage(queued),
    );
  });

  it("wraps a failure with the message identity and file name", async () => {
    const queued = message({ messageId: MessageId.make("message/1") });
    const failure = new Error("disk full");
    fake.writeFileAtomically.mockRejectedValueOnce(failure);

    const error = await captureError(storage.write(queued));

    expect(error).toBeInstanceOf(ThreadOutboxStorageError);
    expect(error).toMatchObject({
      _tag: "ThreadOutboxStorageError",
      operation: "write",
      environmentId: queued.environmentId,
      threadId: queued.threadId,
      messageId: queued.messageId,
      fileName: "message%2F1.json",
      cause: failure,
    });
  });
});

describe("expoThreadOutboxStorage.remove", () => {
  it("deletes an existing file", async () => {
    fileState("message-1.json").exists = true;

    await storage.remove(message());

    expect(fileState("message-1.json").deleteCalls).toBe(1);
    expect(fileState("message-1.json").exists).toBe(false);
  });

  it("does nothing for a missing file", async () => {
    await storage.remove(message());

    expect(fileState("message-1.json").deleteCalls).toBe(0);
  });

  it("wraps a failure with the message identity and file name", async () => {
    const queued = message();
    const failure = new Error("locked");
    const state = fileState("message-1.json");
    state.exists = true;
    state.deleteError = failure;

    const error = await captureError(storage.remove(queued));

    expect(error).toBeInstanceOf(ThreadOutboxStorageError);
    expect(error).toMatchObject({
      _tag: "ThreadOutboxStorageError",
      operation: "remove",
      environmentId: queued.environmentId,
      threadId: queued.threadId,
      messageId: queued.messageId,
      fileName: "message-1.json",
      cause: failure,
    });
  });
});

describe("flushThreadOutboxWrites", () => {
  it("waits for an in-flight write", async () => {
    const gate = deferred();
    fake.writeFileAtomically.mockReturnValueOnce(gate.promise);

    const write = storage.write(message());
    let flushed = false;
    const flush = flushThreadOutboxWrites().then(() => {
      flushed = true;
    });

    await Promise.resolve();
    await Promise.resolve();
    expect(flushed).toBe(false);

    gate.resolve();
    await write;
    await flush;
    expect(flushed).toBe(true);
  });

  it("resolves after a rejected write and leaves nothing behind for a later flush", async () => {
    const gate = deferred();
    fake.writeFileAtomically.mockReturnValueOnce(gate.promise);

    const write = storage.write(message());
    const writeRejected = expect(write).rejects.toMatchObject({ operation: "write" });
    const flush = flushThreadOutboxWrites();

    gate.reject(new Error("write failed"));

    await writeRejected;
    await expect(flush).resolves.toBeUndefined();
    await expect(flushThreadOutboxWrites()).resolves.toBeUndefined();
  });
});
