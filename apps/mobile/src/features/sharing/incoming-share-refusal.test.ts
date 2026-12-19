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
  classifyIncomingShareForServer,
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

type DraftAttachment = IncomingShareDraft["attachments"][number];
type ServerConfigInput = Parameters<typeof classifyIncomingShareForServer>[1];

const fileAttachment: DraftAttachment = {
  id: "file-1",
  type: "file",
  name: "a.txt",
  mimeType: "text/plain",
  sizeBytes: 16,
  fileUri: "file:///tmp/a.txt",
};

const imageAttachment: DraftAttachment = {
  id: "image-1",
  type: "image",
  name: "a.png",
  mimeType: "image/png",
  sizeBytes: 16,
  previewUri: "file:///tmp/a.png",
  dataUrl: "data:image/png;base64,AAAA",
};

const serverWithoutFiles: ServerConfigInput = { environment: { capabilities: {} } };
const serverWithFiles = (maxUploadBytes: number): ServerConfigInput => ({
  environment: { capabilities: { fileAttachments: { maxUploadBytes } } },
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

  it("stores an accepted share without showing a refusal", async () => {
    files.clear();
    const showRefusal = vi.fn();
    const result = await receiveIncomingShare({
      payloads: [{ shareType: "text", value: "hello" }],
      resolvedPayloads: [],
      fileReader: {
        readBase64: async () => "",
        removeOwnedFile: async () => {},
      },
      id: "accepted",
      createdAt: "2026-01-04T00:00:00.000Z",
      serverConfig: null,
      showRefusal,
    } as never);
    expect(result.status).toBe("accepted");
    expect(showRefusal).not.toHaveBeenCalled();
    expect(
      (await loadIncomingShareDrafts()).map((saved) => ({ id: saved.id, text: saved.text })),
    ).toEqual([{ id: "accepted", text: "hello" }]);
  });

  it("puts the refusal on screen through the dialog by default", async () => {
    const Dialog = await import("../../components/ui/Dialog");
    await receiveIncomingShare(fileShare());
    expect(Dialog.alert).toHaveBeenCalledWith("Share not added", expect.stringContaining("files"));
  });
});

describe("classifyIncomingShare branches", () => {
  it.each([
    ["text", draft({ text: "hello" }), "accepted"],
    ["padded text", draft({ text: "  hello  " }), "accepted"],
    ["an attachment without text", draft({ attachments: [imageAttachment] }), "accepted"],
    ["whitespace-only text", draft({ text: " \n\t " }), "refused"],
    ["an empty share", draft({}), "refused"],
  ] as const)("%s", (_name, input, status) => {
    expect(classifyIncomingShare(input).status).toBe(status);
  });

  it.each([
    [
      "joins multiple warnings with newlines",
      draft({ warnings: ["'a' is empty or could not be read.", "'b' was skipped."] }),
      "'a' is empty or could not be read.\n'b' was skipped.",
    ],
    [
      "falls back to the plain refusal when there are no warnings",
      draft({}),
      "This share had nothing that can be added to a message.",
    ],
    [
      "falls back for whitespace-only text too",
      draft({ text: "   " }),
      "This share had nothing that can be added to a message.",
    ],
  ] as const)("%s", (_name, input, reason) => {
    const outcome = classifyIncomingShare(input);
    expect(outcome.status).toBe("refused");
    if (outcome.status === "refused") expect(outcome.reason).toBe(reason);
  });
});

describe("classifyIncomingShareForServer branches", () => {
  it.each([
    [
      "waits for an unknown server limit for a shared file",
      draft({ attachments: [fileAttachment] }),
      null,
      "pending",
      0,
      null,
    ],
    [
      "accepts an image with no server config",
      draft({ attachments: [imageAttachment] }),
      null,
      "accepted",
      1,
      null,
    ],
    [
      "accepts text when the server skips its file",
      draft({ text: "hello", attachments: [fileAttachment] }),
      serverWithoutFiles,
      "accepted",
      0,
      "does not support files",
    ],
    [
      "accepts a file within the server limit",
      draft({ attachments: [fileAttachment] }),
      serverWithFiles(1024),
      "accepted",
      1,
      null,
    ],
    [
      "refuses a file over the server limit",
      draft({ attachments: [{ ...fileAttachment, sizeBytes: 2048 }] }),
      serverWithFiles(1024),
      "refused",
      0,
      "exceeds the 1 KB attachment limit",
    ],
  ] as const)("%s", (_name, input, config, status, attachmentCount, text) => {
    const outcome = classifyIncomingShareForServer(input, config);
    expect(outcome.status).toBe(status);
    if (outcome.status === "pending") return;
    expect(outcome.draft.attachments).toHaveLength(attachmentCount);
    if (outcome.status === "accepted") {
      if (text === null) {
        expect(outcome.draft.warnings).toEqual([]);
      } else {
        expect(outcome.draft.warnings.join("\n")).toContain(text);
      }
    } else if (text !== null) {
      expect(outcome.reason).toContain(text);
    }
  });

  it("does not repeat a server-filter warning already on the draft", () => {
    const input = draft({ attachments: [fileAttachment] });
    const first = classifyIncomingShareForServer(input, serverWithoutFiles);
    expect(first.status).toBe("refused");
    if (first.status !== "refused") return;
    const repeated = classifyIncomingShareForServer(
      { ...input, warnings: [first.reason] },
      serverWithoutFiles,
    );
    expect(repeated.status).toBe("refused");
    if (repeated.status === "refused") {
      expect(repeated.reason).toBe(first.reason);
      expect(repeated.draft.warnings).toEqual([first.reason]);
    }
  });

  it("keeps draft warnings ahead of server filter warnings that survive", () => {
    const outcome = classifyIncomingShareForServer(
      draft({ text: "hello", attachments: [fileAttachment], warnings: ["earlier warning"] }),
      serverWithoutFiles,
    );
    expect(outcome.status).toBe("accepted");
    if (outcome.status === "accepted") {
      expect(outcome.draft.warnings).toEqual([
        "earlier warning",
        "'a.txt' was skipped because this server does not support files.",
      ]);
    }
  });
});
