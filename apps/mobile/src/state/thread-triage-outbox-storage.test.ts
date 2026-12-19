import type { PendingThreadTriage } from "@t3tools/client-runtime/platform";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const OUTBOX_PATH = "document/thread-triage-outbox.json";

const harness = vi.hoisted(() => ({
  files: new Map<string, string>(),
  reads: [] as Array<string>,
  writes: [] as Array<{ path: string; contents: string }>,
  gate: null as null | ((path: string, contents: string) => Promise<void>),
}));

vi.mock("expo-file-system", () => {
  class File {
    readonly path: string;
    constructor(parent: string, name: string) {
      this.path = `${parent}/${name}`;
    }
    get exists() {
      return harness.files.has(this.path);
    }
    async text() {
      harness.reads.push(this.path);
      return harness.files.get(this.path) ?? "";
    }
  }
  return { File, Paths: { document: "document" } };
});

vi.mock("../lib/atomic-file", () => ({
  writeFileAtomically: async (file: { path: string }, contents: string) => {
    harness.writes.push({ path: file.path, contents });
    await harness.gate?.(file.path, contents);
  },
}));

const storedEntries = (entries: ReadonlyArray<PendingThreadTriage>): string =>
  JSON.stringify({
    entries: entries.map((entry) => ({ ...entry, queuedAt: "2026-12-19T00:00:00.000Z" })),
  });

const ids = (entries: ReadonlyArray<PendingThreadTriage>): Array<string> =>
  entries.map((entry) => entry.commandId);

async function load() {
  const [storage, contracts, DateTime, Effect, Exit] = await Promise.all([
    import("./thread-triage-outbox-storage"),
    import("@t3tools/contracts"),
    import("effect/DateTime"),
    import("effect/Effect"),
    import("effect/Exit"),
  ]);
  const entry = (
    id: string,
    action: PendingThreadTriage["action"] = { type: "settle" },
  ): PendingThreadTriage => ({
    environmentId: contracts.EnvironmentId.make(id),
    threadId: contracts.ThreadId.make(id),
    commandId: contracts.CommandId.make(id),
    action,
    queuedAt: DateTime.makeUnsafe("2026-12-19T00:00:00.000Z"),
    seen: `seen ${id}`,
  });
  return { store: storage.mobileThreadTriageOutboxStore, entry, Effect, Exit };
}

beforeEach(() => {
  vi.resetModules();
  harness.files.clear();
  harness.reads.length = 0;
  harness.writes.length = 0;
  harness.gate = null;
});

describe("mobileThreadTriageOutboxStore", () => {
  it("starts from an empty outbox without reading when the file does not exist", async () => {
    const { store, entry, Effect } = await load();
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];

    const result = await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return [entry("a")];
      }),
    );

    expect(harness.reads).toEqual([]);
    expect(seen.map(ids)).toEqual([[]]);
    expect(ids(result)).toEqual(["a"]);
    expect(harness.writes.map((write) => write.path)).toEqual([OUTBOX_PATH]);
  });

  it("reads the existing file on the first update", async () => {
    const { store, entry, Effect } = await load();
    harness.files.set(OUTBOX_PATH, storedEntries([entry("a")]));
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];

    await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return stored;
      }),
    );

    expect(harness.reads).toEqual([OUTBOX_PATH]);
    expect(seen.map(ids)).toEqual([["a"]]);
  });

  it("reuses the in-memory value instead of reading the disk again", async () => {
    const { store, entry, Effect } = await load();
    harness.files.set(OUTBOX_PATH, storedEntries([entry("a")]));
    await Effect.runPromise(store.update((stored) => [...stored, entry("b")]));
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];

    await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return stored;
      }),
    );

    expect(harness.reads).toEqual([OUTBOX_PATH]);
    expect(seen.map(ids)).toEqual([["a", "b"]]);
  });

  it("writes nothing and keeps the cache when the change returns the stored value", async () => {
    const { store, entry, Effect } = await load();
    harness.files.set(OUTBOX_PATH, storedEntries([entry("a")]));

    await Effect.runPromise(store.update((stored) => stored));

    expect(harness.writes).toEqual([]);
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];
    await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return stored;
      }),
    );
    expect(harness.reads).toEqual([OUTBOX_PATH]);
    expect(seen.map(ids)).toEqual([["a"]]);
  });

  it("writes first and then caches, so the next update sees the new value", async () => {
    const { store, entry, Effect } = await load();

    await Effect.runPromise(store.update(() => [entry("a")]));

    expect(harness.writes).toHaveLength(1);
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];
    await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return stored;
      }),
    );
    expect(harness.reads).toEqual([]);
    expect(seen.map(ids)).toEqual([["a"]]);
  });

  it("wraps a rejected write with its cause and lets the next update succeed", async () => {
    const { store, entry, Effect } = await load();
    const diskError = new Error("disk full");
    harness.gate = async () => {
      throw diskError;
    };

    const failure = await Effect.runPromise(
      Effect.flip(store.update((stored) => [...stored, entry("a")])),
    );

    expect(failure._tag).toBe("ThreadTriageOutboxStorageError");
    expect(failure.cause).toBe(diskError);

    harness.gate = null;
    const result = await Effect.runPromise(store.update(() => [entry("b")]));
    expect(ids(result)).toEqual(["b"]);
    expect(harness.writes).toHaveLength(2);
    const seen: Array<ReadonlyArray<PendingThreadTriage>> = [];
    await Effect.runPromise(
      store.update((stored) => {
        seen.push(stored);
        return stored;
      }),
    );
    expect(seen.map(ids)).toEqual([["b"]]);
  });

  it("runs updates in order even when an earlier write rejects", async () => {
    const { store, entry, Effect, Exit } = await load();
    let rejectFirst!: (error: unknown) => void;
    const firstWrite = new Promise<void>((_, reject) => {
      rejectFirst = reject;
    });
    harness.gate = async (_path, contents) => {
      if (contents.includes("first")) await firstWrite;
    };
    const seenSecond: Array<ReadonlyArray<PendingThreadTriage>> = [];

    const first = Effect.runPromiseExit(store.update(() => [entry("first")]));
    const second = Effect.runPromise(
      store.update((stored) => {
        seenSecond.push(stored);
        return [entry("second")];
      }),
    );

    await vi.waitFor(() => expect(harness.writes).toHaveLength(1));
    expect(seenSecond).toEqual([]);

    rejectFirst(new Error("first write failed"));

    expect(Exit.isFailure(await first)).toBe(true);
    await second;
    expect(harness.writes).toHaveLength(2);
    expect(harness.writes[1]!.contents).toContain("second");
    expect(seenSecond.map(ids)).toEqual([[]]);
  });

  it("keeps the outbox at thread-triage-outbox.json in the documents directory", async () => {
    const { store, entry, Effect } = await load();

    await Effect.runPromise(store.update(() => [entry("a")]));

    expect(harness.writes.map((write) => write.path)).toEqual([OUTBOX_PATH]);
  });
});
