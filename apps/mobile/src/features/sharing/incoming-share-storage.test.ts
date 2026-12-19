import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => {
  type Method = "create" | "write" | "copySync" | "moveSync" | "delete";

  const files = new Map<string, string>();
  const calls: Array<string> = [];
  const errors = new Map<string, Error>();
  const behavior = {
    createError: null as unknown,
    listError: null as unknown,
  };

  const key = (parent: string | FakeDirectory, name: string) =>
    `${typeof parent === "string" ? parent : parent.path}/${name}`;
  const failIf = (method: Method, path: string) => {
    const error = errors.get(`${method}:${path}`);
    if (error) throw error;
  };

  class FakeDirectory {
    readonly path: string;

    constructor(parent: string | FakeDirectory, name: string) {
      this.path = key(parent, name);
    }

    create() {
      if (behavior.createError !== null) throw behavior.createError;
    }

    list() {
      if (behavior.listError !== null) throw behavior.listError;
      const prefix = `${this.path}/`;
      return [...files.keys()]
        .filter((path) => path.startsWith(prefix) && !path.slice(prefix.length).includes("/"))
        .map((path) => new FakeFile(this, path.slice(prefix.length)));
    }
  }

  class FakeFile {
    readonly path: string;
    readonly name: string;
    readonly parentDirectory: FakeDirectory;

    constructor(parent: string | FakeDirectory, name: string) {
      this.parentDirectory = parent as FakeDirectory;
      this.path = key(parent, name);
      this.name = name;
    }

    get exists() {
      return files.has(this.path);
    }

    async text() {
      const contents = files.get(this.path);
      if (contents === undefined) throw new Error(`missing ${this.path}`);
      return contents;
    }

    async write(contents: string) {
      calls.push(`write:${this.path}`);
      failIf("write", this.path);
      files.set(this.path, contents);
    }

    create() {
      calls.push(`create:${this.path}`);
      failIf("create", this.path);
      files.set(this.path, "");
    }

    copySync(destination: FakeFile) {
      calls.push(`copySync:${this.path}->${destination.path}`);
      failIf("copySync", this.path);
      files.set(destination.path, files.get(this.path) ?? "");
    }

    moveSync(destination: FakeFile) {
      calls.push(`moveSync:${this.path}->${destination.path}`);
      failIf("moveSync", this.path);
      files.set(destination.path, files.get(this.path) ?? "");
      files.delete(this.path);
    }

    delete() {
      calls.push(`delete:${this.path}`);
      failIf("delete", this.path);
      files.delete(this.path);
    }
  }

  const reset = () => {
    files.clear();
    calls.length = 0;
    errors.clear();
    behavior.createError = null;
    behavior.listError = null;
  };
  const fail = (method: Method, path: string, error: Error) =>
    errors.set(`${method}:${path}`, error);

  return { FakeDirectory, FakeFile, behavior, calls, fail, files, reset };
});

vi.mock("expo-file-system", () => ({
  Directory: harness.FakeDirectory,
  File: harness.FakeFile,
  Paths: { document: "doc" },
}));

import * as Schema from "effect/Schema";

import { type IncomingShareDraft } from "./incoming-share-model";
import {
  IncomingShareStorageError,
  loadIncomingShareDrafts,
  removeIncomingShareDraft,
  saveIncomingShare,
  writeIncomingShareDraft,
} from "./incoming-share-storage";

const DIRECTORY = "doc/incoming-shares";

const draft = (over: Partial<IncomingShareDraft> = {}): IncomingShareDraft => ({
  schemaVersion: 1,
  id: "share",
  createdAt: "2026-01-01T00:00:00.000Z",
  text: "",
  attachments: [],
  warnings: [],
  ...over,
});

const seed = (name: string, value: IncomingShareDraft | string) => {
  harness.files.set(
    `${DIRECTORY}/${name}`,
    typeof value === "string" ? value : JSON.stringify(value),
  );
};

const storedPath = (suffix = "") => `${DIRECTORY}/share.json${suffix}`;
const ids = (drafts: ReadonlyArray<IncomingShareDraft>) => drafts.map((saved) => saved.id);

const isStorageError = Schema.is(IncomingShareStorageError);

const storageError = async (promise: Promise<unknown>) => {
  const error: unknown = await promise.then(
    () => undefined,
    (cause: unknown) => cause,
  );
  expect(isStorageError(error)).toBe(true);
  if (!isStorageError(error)) {
    throw new Error("expected IncomingShareStorageError");
  }
  return error;
};

beforeEach(() => {
  harness.reset();
});

describe("persisted share file names", () => {
  it("percent-encodes the share id", async () => {
    await writeIncomingShareDraft(draft({ id: "a/b c", text: "hello" }));

    expect(harness.files.has(`${DIRECTORY}/a%2Fb%20c.json`)).toBe(true);
    expect(harness.files.has(`${DIRECTORY}/a/b c.json`)).toBe(false);
    expect(ids(await loadIncomingShareDrafts())).toEqual(["a/b c"]);
  });
});

describe("loadIncomingShareDrafts", () => {
  it("skips a backup whose main JSON exists", async () => {
    seed("a.json", draft({ id: "a" }));
    seed("a.json.bak", draft({ id: "a-backup" }));

    expect(ids(await loadIncomingShareDrafts())).toEqual(["a"]);
  });

  it("reads an orphan backup", async () => {
    seed("orphan.json.bak", draft({ id: "orphan" }));

    expect(ids(await loadIncomingShareDrafts())).toEqual(["orphan"]);
  });

  it("skips entries that are neither JSON nor a JSON backup", async () => {
    seed("note.txt", draft({ id: "note" }));
    seed("b.json", draft({ id: "b" }));

    expect(ids(await loadIncomingShareDrafts())).toEqual(["b"]);
  });

  it("sorts drafts newest createdAt first", async () => {
    seed("old.json", draft({ id: "old", createdAt: "2026-01-01T00:00:00.000Z" }));
    seed("new.json", draft({ id: "new", createdAt: "2026-03-01T00:00:00.000Z" }));
    seed("mid.json", draft({ id: "mid", createdAt: "2026-02-01T00:00:00.000Z" }));

    expect(ids(await loadIncomingShareDrafts())).toEqual(["new", "mid", "old"]);
  });

  it("returns the backup draft when the main JSON is corrupt", async () => {
    seed("broken.json", "{not json");
    seed("broken.json.bak", draft({ id: "recovered" }));
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    expect(ids(await loadIncomingShareDrafts())).toEqual(["recovered"]);
    expect(warn).not.toHaveBeenCalled();
    warn.mockRestore();
  });

  it("warns and skips a corrupt JSON with no backup", async () => {
    seed("broken.json", "{not json");
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    expect(await loadIncomingShareDrafts()).toEqual([]);
    expect(warn).toHaveBeenCalledWith(
      "[incoming-share] ignored invalid persisted share",
      expect.any(IncomingShareStorageError),
    );
    warn.mockRestore();
  });

  it("throws a corrupt JSON with no backup in strict mode", async () => {
    seed("broken.json", "{not json");

    const error = await storageError(loadIncomingShareDrafts({ strict: true }));

    expect(error.operation).toBe("load");
    expect(error.shareId).toBeNull();
  });

  it("wraps a directory failure in a load error", async () => {
    const failure = new Error("list failed");
    harness.behavior.listError = failure;

    const error = await storageError(loadIncomingShareDrafts());

    expect(error.operation).toBe("load");
    expect(error.cause).toBe(failure);
  });
});

describe("writeIncomingShareDraft", () => {
  it("stages, backs up the readable main, moves the temp over it, then deletes the backup", async () => {
    seed("share.json", draft({ id: "share", text: "old" }));
    const next = draft({ id: "share", text: "new" });

    await writeIncomingShareDraft(next);

    expect(harness.calls).toEqual([
      `create:${storedPath(".tmp")}`,
      `write:${storedPath(".tmp")}`,
      `copySync:${storedPath()}->${storedPath(".bak")}`,
      `moveSync:${storedPath(".tmp")}->${storedPath()}`,
      `delete:${storedPath(".bak")}`,
    ]);
    expect(JSON.parse(harness.files.get(storedPath())!)).toMatchObject({
      id: "share",
      text: "new",
    });
    expect(harness.files.has(storedPath(".tmp"))).toBe(false);
    expect(harness.files.has(storedPath(".bak"))).toBe(false);
  });

  it("ignores a backup cleanup failure", async () => {
    seed("share.json", draft({ id: "share", text: "old" }));
    harness.fail("delete", storedPath(".bak"), new Error("cleanup failed"));

    await expect(writeIncomingShareDraft(draft({ text: "new" }))).resolves.toBeUndefined();

    expect(JSON.parse(harness.files.get(storedPath())!)).toMatchObject({ text: "new" });
    expect(harness.files.has(storedPath(".bak"))).toBe(true);
  });

  it("wraps a write failure with the operation and share id", async () => {
    const failure = new Error("write failed");
    harness.fail("write", storedPath(".tmp"), failure);

    const error = await storageError(writeIncomingShareDraft(draft({ id: "share" })));

    expect(error.operation).toBe("write");
    expect(error.shareId).toBe("share");
    expect(error.cause).toBe(failure);
  });
});

describe("removeIncomingShareDraft", () => {
  it("deletes the temp, then the backup, then the main JSON", async () => {
    seed("share.json.tmp", draft({ id: "share" }));
    seed("share.json.bak", draft({ id: "share" }));
    seed("share.json", draft({ id: "share" }));

    await removeIncomingShareDraft("share");

    expect(harness.calls).toEqual([
      `delete:${storedPath(".tmp")}`,
      `delete:${storedPath(".bak")}`,
      `delete:${storedPath()}`,
    ]);
    expect(harness.files.size).toBe(0);
  });

  it("stops before the main JSON when the backup delete fails", async () => {
    seed("share.json.bak", draft({ id: "share" }));
    seed("share.json", draft({ id: "share" }));
    const failure = new Error("delete failed");
    harness.fail("delete", storedPath(".bak"), failure);

    const error = await storageError(removeIncomingShareDraft("share"));

    expect(error.operation).toBe("remove");
    expect(error.shareId).toBe("share");
    expect(error.cause).toBe(failure);
    expect(harness.calls).toEqual([`delete:${storedPath(".bak")}`]);
    expect(harness.files.has(storedPath())).toBe(true);
  });
});

describe("saveIncomingShare", () => {
  it("writes an accepted share", async () => {
    const outcome = await saveIncomingShare(draft({ id: "accepted", text: "hello" }));

    expect(outcome.status).toBe("accepted");
    expect(harness.files.has(`${DIRECTORY}/accepted.json`)).toBe(true);
  });

  it("returns a refusal and writes or removes nothing", async () => {
    seed("share.json", draft({ id: "share", text: "keep me" }));
    const snapshot = new Map(harness.files);
    harness.calls.length = 0;

    const outcome = await saveIncomingShare(
      draft({ id: "share", warnings: ["'a.bin' is empty or could not be read."] }),
    );

    expect(outcome.status).toBe("refused");
    if (outcome.status === "refused") expect(outcome.reason).toContain("a.bin");
    expect(harness.files).toEqual(snapshot);
    expect(harness.calls).toEqual([]);
  });
});
