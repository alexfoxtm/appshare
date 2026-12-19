import { EnvironmentId } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import { expect, it } from "@effect/vitest";
import { beforeEach, test, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  scope: false,
  connection: { _tag: "None" } as unknown,
  createUploadUrlRun: vi.fn(),
  removeRun: vi.fn(),
  checkHttpOriginRun: vi.fn(),
  runAtomCommand: vi.fn(),
  squashAtomCommandFailure: vi.fn(),
  uploadResponse: { status: 200 },
  uploadError: null as unknown,
  uploads: [] as Array<{ url: string; headers: Record<string, string> }>,
}));

vi.mock("react-native", () => ({ Platform: { OS: "ios" } }));
vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeModule: () => ({}),
}));
vi.mock("expo-crypto", () => ({ randomUUID: () => "uuid" }));
vi.mock("expo-file-system", () => {
  class File {
    readonly uri: string;
    exists = false;
    constructor(parent: string | { readonly uri: string }, name?: string) {
      const base = typeof parent === "string" ? parent : parent.uri;
      this.uri = name === undefined ? base : `${base}/${name}`;
    }
    create() {
      this.exists = true;
    }
    async write() {}
    async base64() {
      return "base64";
    }
    async upload(url: string, options: { readonly headers?: Record<string, string> }) {
      harness.uploads.push({ url, headers: options.headers ?? {} });
      if (harness.uploadError !== null) throw harness.uploadError;
      return harness.uploadResponse;
    }
    delete() {
      this.exists = false;
    }
  }
  return {
    File,
    Paths: { document: { uri: "file:///documents" }, cache: "file:///cache" },
    UploadType: { BINARY_CONTENT: "binary" },
  };
});
vi.mock("../state/assets", () => ({ assetEnvironment: {} }));
vi.mock("../state/atom-registry", () => ({
  appAtomRegistry: { get: () => harness.connection },
}));
vi.mock("../state/attachments", () => ({
  attachmentEnvironment: {
    createUploadUrl: {
      label: "test:create-upload-url",
      run: (...args: unknown[]) => harness.createUploadUrlRun(...args),
    },
    remove: {
      label: "test:remove",
      run: (...args: unknown[]) => harness.removeRun(...args),
    },
    checkHttpOrigin: {
      label: "test:check-http-origin",
      run: (...args: unknown[]) => harness.checkHttpOriginRun(...args),
    },
  },
}));
vi.mock("../state/session", () => ({
  environmentSession: { preparedConnectionValueAtom: () => ({}) },
  readEnvironmentScope: () => harness.scope,
}));
vi.mock("@t3tools/client-runtime/state/runtime", () => ({
  runAtomCommand: (...args: unknown[]) => harness.runAtomCommand(...args),
  squashAtomCommandFailure: (result: unknown) => harness.squashAtomCommandFailure(result),
}));
vi.mock("../i18n/messages", async () => {
  const { mFallback } = await import("gt-react-native");
  return {
    m: (message: Parameters<typeof mFallback>[0], values: Parameters<typeof mFallback>[1]) =>
      `localized:${mFallback(message, values)}`,
  };
});

import {
  prepareTurnAttachments,
  releasePendingAttachmentUploads,
  uploadComposerAttachment,
  withUploadedMobileAttachmentReferences,
} from "./attachmentUpload";
import type { DraftComposerAttachment } from "./composerImages";

const environmentId = EnvironmentId.make("environment-1");
const imageDraft: DraftComposerAttachment = {
  id: "draft-image",
  type: "image",
  name: "Photo.png",
  mimeType: "image/png",
  sizeBytes: 512,
  previewUri: "file:///preview/photo.png",
  fileUri: "file:///attachments/photo.png",
};
const fileDraft: DraftComposerAttachment = {
  id: "draft-file",
  type: "file",
  name: "Notes.txt",
  mimeType: "text/plain",
  sizeBytes: 128,
  fileUri: "file:///attachments/notes.txt",
};
const uploadedImage = {
  type: "image" as const,
  id: "uploaded-image",
  name: "Photo.png",
  mimeType: "image/png" as const,
  sizeBytes: 512,
};
const uploadedFile = {
  type: "file" as const,
  id: "uploaded-file",
  name: "Notes.txt",
  mimeType: "text/plain",
  sizeBytes: 128,
};
const connected = Option.some({ httpBaseUrl: "https://environment.test" });

beforeEach(() => {
  harness.scope = false;
  harness.connection = Option.none();
  harness.uploadResponse = { status: 200 };
  harness.uploadError = null;
  harness.uploads.length = 0;
  harness.createUploadUrlRun.mockReset();
  harness.removeRun.mockReset();
  harness.checkHttpOriginRun.mockReset();
  harness.runAtomCommand.mockReset();
  harness.squashAtomCommandFailure.mockReset();
  harness.createUploadUrlRun.mockImplementation(() =>
    Effect.succeed({
      attachmentId: "pending-1",
      relativeUrl: "/api/attachments/upload/pending-1",
      expiresAt: 1,
    }),
  );
  harness.removeRun.mockImplementation(() => Effect.void);
  harness.checkHttpOriginRun.mockImplementation(() => Effect.void);
  harness.runAtomCommand.mockResolvedValue({ _tag: "Success" });
  harness.squashAtomCommandFailure.mockReturnValue(new Error("delete refused"));
});

test("a matching index and wire type carries the uploaded id and environment", () => {
  const attachments = [imageDraft, fileDraft];
  const uploadedAttachments = [uploadedImage, uploadedFile];

  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments,
    uploadedAttachments,
  });

  expect(result).toEqual([
    { ...imageDraft, uploadedAttachmentId: "uploaded-image", uploadEnvironmentId: environmentId },
    { ...fileDraft, uploadedAttachmentId: "uploaded-file", uploadEnvironmentId: environmentId },
  ]);
});

test("a files-picked image paired with a file upload is left untouched", () => {
  const pickedImage: DraftComposerAttachment = {
    ...fileDraft,
    name: "Scan.png",
    mimeType: "image/png",
  };

  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments: [pickedImage],
    uploadedAttachments: [uploadedFile],
  });

  expect(result[0]).toBe(pickedImage);
  expect(result[0]?.uploadedAttachmentId).toBeUndefined();
});

test("the same uploaded id for another environment is rewritten", () => {
  const otherEnvironmentId = EnvironmentId.make("environment-2");
  const previous: DraftComposerAttachment = {
    ...imageDraft,
    uploadedAttachmentId: "uploaded-image",
    uploadEnvironmentId: otherEnvironmentId,
  };

  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments: [previous],
    uploadedAttachments: [uploadedImage],
  });

  expect(result[0]).toEqual({ ...previous, uploadEnvironmentId: environmentId });
});

test("a missing uploaded entry leaves the draft unchanged", () => {
  const previous: DraftComposerAttachment = {
    ...fileDraft,
    uploadedAttachmentId: "stale-upload",
    uploadEnvironmentId: environmentId,
  };

  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments: [fileDraft, previous],
    uploadedAttachments: [uploadedImage],
  });

  expect(result[0]).toBe(fileDraft);
  expect(result[1]).toBe(previous);
});

test("does not mutate the input attachments", () => {
  const attachments: DraftComposerAttachment[] = [imageDraft];
  const snapshot = [...attachments];
  const uploaded = { ...uploadedImage, id: "uploaded-image" };

  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments,
    uploadedAttachments: [uploaded],
  });

  expect(attachments).toEqual(snapshot);
  expect(attachments[0]).toBe(imageDraft);
  expect(imageDraft.uploadedAttachmentId).toBeUndefined();
  expect(result[0]).not.toBe(imageDraft);
  expect(result[0]?.uploadedAttachmentId).toBe(uploaded.id);
});

test.each([
  {
    name: "an inline image upload without an id leaves the draft untouched",
    attachment: imageDraft,
    uploaded: {
      type: "image" as const,
      name: "Photo.png",
      mimeType: "image/png" as const,
      sizeBytes: 512,
      dataUrl: "data:image/png;base64,AAAA",
    },
    uploadedAttachmentId: undefined,
    sameReference: true,
  },
  {
    name: "the same uploaded id in the same environment leaves the draft untouched",
    attachment: {
      ...imageDraft,
      uploadedAttachmentId: "uploaded-image",
      uploadEnvironmentId: environmentId,
    },
    uploaded: uploadedImage,
    uploadedAttachmentId: "uploaded-image",
    sameReference: true,
  },
  {
    name: "a stale uploaded id in the same environment is replaced",
    attachment: {
      ...imageDraft,
      uploadedAttachmentId: "stale-upload",
      uploadEnvironmentId: environmentId,
    },
    uploaded: uploadedImage,
    uploadedAttachmentId: "uploaded-image",
    sameReference: false,
  },
  {
    name: "a files-picked image paired with an image upload carries the id",
    attachment: { ...fileDraft, name: "Scan.png", mimeType: "image/png" },
    uploaded: uploadedImage,
    uploadedAttachmentId: "uploaded-image",
    sameReference: false,
  },
])("$name", ({ attachment, uploaded, uploadedAttachmentId, sameReference }) => {
  const result = withUploadedMobileAttachmentReferences({
    environmentId,
    attachments: [attachment],
    uploadedAttachments: [uploaded],
  });

  expect(result[0] === attachment).toBe(sameReference);
  expect(result[0]?.uploadedAttachmentId).toBe(uploadedAttachmentId);
  if (!sameReference) {
    expect(result[0]?.uploadEnvironmentId).toBe(environmentId);
  }
});

it.effect(
  "resolves the missing-attachment copy through m, keeping quotes and non-ASCII names",
  () =>
    Effect.gen(function* () {
      const name = `O'Brien „日本”.png`;
      const error = yield* Effect.flip(
        prepareTurnAttachments({
          environmentId,
          attachments: [{ ...imageDraft, name, fileUri: undefined }],
          uploadAttachment: () => Effect.die("no upload expected"),
        }),
      );

      expect(error.message).toBe(
        `localized:'O'Brien „日本”.png' is no longer available. Attach the image again.`,
      );
    }),
);

test("resolves the pending-attachment delete refusal through m", async () => {
  await expect(releasePendingAttachmentUploads(environmentId, ["upload-1"])).rejects.toThrow(
    "localized:This connection cannot delete pending attachments.",
  );
});

test("reports failed pending-attachment deletes through m with count and ids", async () => {
  harness.scope = true;
  harness.runAtomCommand.mockResolvedValue({ _tag: "Failure", cause: {} });

  await expect(
    releasePendingAttachmentUploads(environmentId, ["upload-1", "upload-2"]),
  ).rejects.toThrow(
    "localized:Could not delete 2 pending attachment upload(s): upload-1, upload-2.",
  );
  expect(harness.runAtomCommand).toHaveBeenCalledTimes(4);
});

test("failed pending-attachment deletes retry once and ignore not-found", async () => {
  harness.scope = true;
  harness.runAtomCommand.mockResolvedValueOnce({ _tag: "Failure", cause: {} });
  harness.squashAtomCommandFailure.mockReturnValueOnce({ _tag: "AssetAttachmentNotFoundError" });

  await expect(
    releasePendingAttachmentUploads(environmentId, ["upload-1"]),
  ).resolves.toBeUndefined();
  expect(harness.runAtomCommand).toHaveBeenCalledTimes(1);

  harness.runAtomCommand.mockReset();
  harness.squashAtomCommandFailure.mockReset().mockReturnValue(new Error("delete refused"));
  harness.runAtomCommand
    .mockResolvedValueOnce({ _tag: "Failure", cause: {} })
    .mockResolvedValueOnce({ _tag: "Success" });

  await expect(
    releasePendingAttachmentUploads(environmentId, ["upload-2"]),
  ).resolves.toBeUndefined();
  expect(harness.runAtomCommand).toHaveBeenCalledTimes(2);
});

it.effect.each([
  {
    name: "a connection without upload access",
    scope: false,
    connection: connected,
    attachment: imageDraft,
    uploadResponse: { status: 200 },
    expected: "localized:This connection cannot upload attachments.",
  },
  {
    name: "a disconnected environment",
    scope: true,
    connection: Option.none(),
    attachment: imageDraft,
    uploadResponse: { status: 200 },
    expected: "localized:The environment is not connected.",
  },
  {
    name: "a missing inline attachment during transfer",
    scope: true,
    connection: connected,
    attachment: { ...imageDraft, fileUri: undefined },
    uploadResponse: { status: 200 },
    expected: "localized:'Photo.png' is no longer available. Attach the image again.",
  },
  {
    name: "a rejected upload response",
    scope: true,
    connection: connected,
    attachment: imageDraft,
    uploadResponse: { status: 503 },
    expected: "localized:Upload failed for 'Photo.png' (503).",
  },
])("$name reads as a localized sentence", (row) =>
  Effect.gen(function* () {
    harness.scope = row.scope;
    harness.connection = row.connection;
    harness.uploadResponse = row.uploadResponse;

    const error = yield* Effect.flip(uploadComposerAttachment(environmentId, row.attachment));

    expect(error.message).toBe(row.expected);
  }),
);

it.effect("a cancelled upload reads as a localized sentence", () =>
  Effect.gen(function* () {
    harness.scope = true;
    harness.connection = connected;
    // Effect.tryPromise hands the upload a signal from a fresh AbortController.
    vi.stubGlobal(
      "AbortController",
      class {
        readonly signal = AbortSignal.abort();
        abort() {}
      },
    );
    try {
      const error = yield* Effect.flip(uploadComposerAttachment(environmentId, imageDraft));
      expect(error.message).toBe("localized:Upload cancelled.");
    } finally {
      vi.unstubAllGlobals();
    }
  }),
);

it.effect("an unknown upload failure uses the localized fallback, not the raw code", () =>
  Effect.gen(function* () {
    harness.scope = true;
    harness.connection = connected;
    harness.createUploadUrlRun.mockReturnValue(Effect.die("E_UPLOAD_FAILED_RAW"));

    const error = yield* Effect.flip(uploadComposerAttachment(environmentId, fileDraft));

    expect(error.message).toBe("localized:Upload failed for 'Notes.txt'.");
    expect(error.message).not.toContain("E_UPLOAD_FAILED_RAW");
  }),
);
