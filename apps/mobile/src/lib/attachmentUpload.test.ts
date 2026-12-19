import { EnvironmentId } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import { expect, it } from "@effect/vitest";
import { test, vi } from "vite-plus/test";

vi.mock("react-native", () => ({ Platform: { OS: "ios" } }));
vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeModule: () => ({}),
}));
vi.mock("expo-crypto", () => ({ randomUUID: () => "uuid" }));
vi.mock("../state/assets", () => ({ assetEnvironment: {} }));
vi.mock("../state/attachments", () => ({ attachmentEnvironment: {} }));
vi.mock("../state/session", () => ({
  environmentSession: {},
  readEnvironmentScope: () => false,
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
