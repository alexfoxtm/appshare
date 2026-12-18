import { describe, expect, it, vi } from "vite-plus/test";

vi.mock("../../components/ui/Dialog", () => ({ alert: vi.fn() }));

const files = new Map<string, string>();

vi.mock("expo-file-system", () => {
  const key = (parent: string, name: string) => `${parent}/${name}`;
  class Directory {
    readonly path: string;
    constructor(parent: string | Directory, name: string) {
      this.path = key(typeof parent === "string" ? parent : parent.path, name);
    }
    create() {}
    list() {
      return [...files.keys()]
        .filter((path) => path.startsWith(`${this.path}/`))
        .map((path) => new File(this, path.slice(this.path.length + 1)));
    }
  }
  class File {
    readonly path: string;
    readonly name: string;
    readonly parentDirectory: Directory;
    constructor(parent: string | Directory, name: string) {
      const dir = typeof parent === "string" ? parent : parent.path;
      this.path = key(dir, name);
      this.name = name;
      this.parentDirectory = parent as Directory;
    }
    get exists() {
      return files.has(this.path);
    }
    async text() {
      return files.get(this.path) ?? "";
    }
    async write(content: string) {
      files.set(this.path, content);
    }
    create() {
      files.set(this.path, "");
    }
    copySync(to: File) {
      files.set(to.path, files.get(this.path) ?? "");
    }
    moveSync(to: File) {
      files.set(to.path, files.get(this.path) ?? "");
      files.delete(this.path);
    }
    delete() {
      files.delete(this.path);
    }
  }
  return { Directory, File, Paths: { document: "doc" } };
});

import {
  buildIncomingShareDraft,
  classifyIncomingShare,
  type IncomingShareDraft,
} from "./incoming-share-model";
import { receiveIncomingShare } from "./incoming-share-intake";
import { loadIncomingShareDrafts, saveIncomingShare } from "./incoming-share-storage";

const draft = (over: Partial<IncomingShareDraft>): IncomingShareDraft => ({
  schemaVersion: 1,
  id: "share",
  createdAt: "2026-01-01T00:00:00.000Z",
  text: "",
  attachments: [],
  warnings: [],
  ...over,
});

describe("refused incoming share", () => {
  it("shows why an unreadable file was refused", async () => {
    const built = await buildIncomingShareDraft({
      payloads: [{ shareType: "file", value: "file:///tmp/a.bin", mimeType: "application/zip" }],
      resolvedPayloads: [],
      fileReader: {
        readBase64: async () => "",
        removeOwnedFile: async () => {},
        readSize: async () => 0,
      },
      id: "refused",
      createdAt: "2026-01-02T00:00:00.000Z",
    } as never);
    const outcome = classifyIncomingShare(built);
    expect(outcome.status).toBe("refused");
    if (outcome.status === "refused") {
      expect(outcome.reason).toContain("is empty or could not be read");
    }
  });

  it("falls back to a plain reason when nothing explains the refusal", () => {
    const outcome = classifyIncomingShare(draft({}));
    expect(outcome.status).toBe("refused");
    if (outcome.status === "refused") expect(outcome.reason.length).toBeGreaterThan(0);
  });

  it("accepts a share that has text", () => {
    expect(classifyIncomingShare(draft({ text: "hello" })).status).toBe("accepted");
  });

  it("leaves the previously stored share alone when a later share is refused", async () => {
    files.clear();
    const previous = draft({ id: "previous", text: "keep me" });
    expect((await saveIncomingShare(previous)).status).toBe("accepted");
    const snapshot = new Map(files);

    const refused = await saveIncomingShare(
      draft({ id: "later", warnings: ["'a.bin' is empty or could not be read."] }),
    );

    expect(refused.status).toBe("refused");
    if (refused.status === "refused") expect(refused.reason).toContain("a.bin");
    expect(files).toEqual(snapshot);
    expect((await loadIncomingShareDrafts()).map((saved) => saved.id)).toEqual(["previous"]);
  });

  const fileShare = (): Parameters<typeof receiveIncomingShare>[0] =>
    ({
      payloads: [{ shareType: "file", value: "file:///tmp/big.zip", mimeType: "application/zip" }],
      resolvedPayloads: [],
      fileReader: {
        readBase64: async () => "",
        removeOwnedFile: async () => {},
        readSize: async () => 1024,
        persistFile: async (uri: string) => uri,
      },
      id: "filtered",
      createdAt: "2026-01-03T00:00:00.000Z",
      serverConfig: { environment: { capabilities: {} } },
    }) as never;

  it("shows the reason when every file is filtered out for the server", async () => {
    files.clear();
    const showRefusal = vi.fn();
    const result = await receiveIncomingShare({ ...fileShare(), showRefusal });
    expect(result.status).toBe("refused");
    expect(showRefusal).toHaveBeenCalledTimes(1);
    expect(showRefusal.mock.calls[0]![0]).toContain("does not support files");
    expect(files.size).toBe(0);
  });

  it("waits instead of refusing while the server config is unknown", async () => {
    const showRefusal = vi.fn();
    const result = await receiveIncomingShare({ ...fileShare(), serverConfig: null, showRefusal });
    expect(result.status).toBe("pending");
    expect(showRefusal).not.toHaveBeenCalled();
  });

  it("puts the refusal on screen through the dialog by default", async () => {
    const Dialog = await import("../../components/ui/Dialog");
    await receiveIncomingShare(fileShare());
    expect(Dialog.alert).toHaveBeenCalledWith(expect.any(String), expect.stringContaining("files"));
  });
});
