/**
 * Composer preview retention bridges preview holds to state's cleanup handler,
 * and that handler is module state: unset until a draft owner registers one,
 * and replaced by the newest registration. These rows pin those rules so a
 * preview never leaks its file or loses it while another preview holds it.
 */

import { describe, expect, it, vi } from "vite-plus/test";

import type { FileBackedComposerAttachment } from "./composerImages";
import {
  registerComposerAttachmentUnusedHandler,
  retainComposerAttachmentFileForPreview,
} from "./composerAttachmentPreviewRetention";

const APP = "11111111-1111-1111-1111-111111111111";
const OWNED = `file:///var/mobile/Containers/Data/Application/${APP}/Documents/t3-composer-attachments`;

// The retained-file counts are module state, so every row gets its own file.
let nextFile = 0;
function attachment(): FileBackedComposerAttachment {
  const index = nextFile++;
  return {
    id: `attachment-${index}`,
    type: "file",
    name: `retention-${index}.txt`,
    mimeType: "text/plain",
    sizeBytes: 1,
    fileUri: `${OWNED}/retention-${index}.txt`,
  };
}

describe("composerAttachmentPreviewRetention", () => {
  it("retains and releases without a registered handler", async () => {
    // The handler has no unregister, so a fresh module stands in for
    // "before any handler is registered".
    vi.resetModules();
    const fresh = await import("./composerAttachmentPreviewRetention");
    expect(() => {
      const release = fresh.retainComposerAttachmentFileForPreview(attachment());
      release();
    }).not.toThrow();
  });

  it("calls the handler once with the attachment on the last release", () => {
    const file = attachment();
    const handler = vi.fn();
    registerComposerAttachmentUnusedHandler(handler);
    const release = retainComposerAttachmentFileForPreview(file);
    expect(handler).not.toHaveBeenCalled();
    release();
    expect(handler).toHaveBeenCalledTimes(1);
    expect(handler).toHaveBeenCalledWith(file);
  });

  it("keeps the handler until the second hold releases", () => {
    const file = attachment();
    const handler = vi.fn();
    registerComposerAttachmentUnusedHandler(handler);
    const first = retainComposerAttachmentFileForPreview(file);
    const second = retainComposerAttachmentFileForPreview(file);
    first();
    expect(handler).not.toHaveBeenCalled();
    second();
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it("uses only the newest registered handler", () => {
    const file = attachment();
    const first = vi.fn();
    const newest = vi.fn();
    registerComposerAttachmentUnusedHandler(first);
    registerComposerAttachmentUnusedHandler(newest);
    retainComposerAttachmentFileForPreview(file)();
    expect(first).not.toHaveBeenCalled();
    expect(newest).toHaveBeenCalledTimes(1);
    expect(newest).toHaveBeenCalledWith(file);
  });

  it("calls the handler once when a hold releases twice", () => {
    const file = attachment();
    const handler = vi.fn();
    registerComposerAttachmentUnusedHandler(handler);
    const release = retainComposerAttachmentFileForPreview(file);
    release();
    release();
    expect(handler).toHaveBeenCalledTimes(1);
  });
});
