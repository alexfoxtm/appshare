/**
 * The composer's attachment predicates: which drafts reach the strip, which
 * legacy documents are promoted to images, which attachments are file-backed,
 * and which inline uri a chip may load. Each row is a whole decision, so a
 * wrong one hides a failed upload, promotes an oversized document, or makes a
 * legacy chip load nothing.
 */

import { PROVIDER_SEND_TURN_MAX_IMAGE_BYTES } from "@t3tools/contracts";
import type { AttachmentUploadStatus } from "@t3tools/client-runtime/state/attachment-uploads";
import { describe, expect, it, vi } from "vite-plus/test";

import {
  composerAttachmentInlineUri,
  composerStripAttachments,
  isComposerImageAttachment,
  isFileBackedComposerAttachment,
  type DraftComposerAttachment,
  type DraftComposerFileAttachment,
  type DraftComposerImageAttachment,
} from "./composerImages";

// composerImages reaches expo-crypto through uuid at module load; the predicates under test never call it.
vi.mock("expo-crypto", () => ({ randomUUID: () => "uuid" }));

const image = (
  overrides: Partial<DraftComposerImageAttachment> = {},
): DraftComposerImageAttachment => ({
  id: "image-1",
  type: "image",
  name: "photo.png",
  mimeType: "image/png",
  sizeBytes: 1024,
  previewUri: "file:///photo.png",
  ...overrides,
});

const file = (name: string, mimeType: string, sizeBytes = 1024): DraftComposerFileAttachment => ({
  id: `file-${name}`,
  type: "file",
  name,
  mimeType,
  sizeBytes,
  fileUri: `file:///${name}`,
});

const textFile = file("notes.txt", "text/plain");
const dataUrl = "data:image/png;base64,AAAA";

const stripCases = [
  ["an image attachment with no upload status", image(), undefined, true],
  ["a file whose mime type is an image", file("photo.png", "image/png"), undefined, true],
  ["a file whose mime type is a video", file("clip.mp4", "video/mp4"), undefined, true],
  ["a text file with no upload status", textFile, undefined, false],
  ["a text file whose upload failed", textFile, { status: "failed", reason: "network" }, true],
  [
    "a text file retrying its upload",
    textFile,
    { status: "uploading", progress: 0.5, retrying: true },
    true,
  ],
  [
    "a text file uploading for the first time",
    textFile,
    { status: "uploading", progress: 0.5 },
    false,
  ],
  ["a text file whose upload finished", textFile, { status: "ready" }, false],
] satisfies ReadonlyArray<
  readonly [string, DraftComposerAttachment, AttachmentUploadStatus | undefined, boolean]
>;

const imageAttachmentCases = [
  ["an image attachment", image(), true],
  [
    "a file with an image mime type at exactly the image cap",
    file("photo.png", "image/png", PROVIDER_SEND_TURN_MAX_IMAGE_BYTES),
    true,
  ],
  [
    "a file with an image mime type one byte over the image cap",
    file("photo.png", "image/png", PROVIDER_SEND_TURN_MAX_IMAGE_BYTES + 1),
    false,
  ],
  ["a text file", textFile, false],
] satisfies ReadonlyArray<readonly [string, DraftComposerAttachment, boolean]>;

const fileBackedCases = [
  ["a file-backed image", image({ fileUri: "file:///photo.png" }), true],
  ["a legacy image with only a preview uri", image(), false],
] satisfies ReadonlyArray<readonly [string, DraftComposerAttachment, boolean]>;

const inlineUriCases = [
  ["no attachment", undefined, undefined],
  [
    "a file-backed image that also carries a data url",
    image({ fileUri: "file:///photo.png", dataUrl }),
    undefined,
  ],
  ["a legacy image with a data url", image({ dataUrl }), dataUrl],
  ["a legacy image with only a preview uri", image(), "file:///photo.png"],
  ["a file attachment", textFile, undefined],
] satisfies ReadonlyArray<
  readonly [string, DraftComposerAttachment | undefined, string | undefined]
>;

describe("composerStripAttachments", () => {
  it.each(stripCases)("%s", (_label, attachment, status, kept) => {
    expect(composerStripAttachments([attachment], () => status)).toEqual(kept ? [attachment] : []);
  });
});

describe("isComposerImageAttachment", () => {
  it.each(imageAttachmentCases)("%s", (_label, attachment, expected) => {
    expect(isComposerImageAttachment(attachment)).toBe(expected);
  });
});

describe("isFileBackedComposerAttachment", () => {
  it.each(fileBackedCases)("%s", (_label, attachment, expected) => {
    expect(isFileBackedComposerAttachment(attachment)).toBe(expected);
  });
});

describe("composerAttachmentInlineUri", () => {
  it.each(inlineUriCases)("%s", (_label, attachment, expected) => {
    expect(composerAttachmentInlineUri(attachment)).toBe(expected);
  });
});
