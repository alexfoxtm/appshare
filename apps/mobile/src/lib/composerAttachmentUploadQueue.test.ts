/**
 * The composer's attachment upload decisions: the longest environment prefix
 * wins, an image needs no file capability while a file stays under the clamped
 * max, only a failed uploadable attachment blocks a send, and an attachment
 * without a verdict yet still counts as uploading.
 */

import { EnvironmentId, PROVIDER_SEND_TURN_MAX_FILE_BYTES } from "@t3tools/contracts";
import { describe, expect, it } from "vite-plus/test";

import type { DraftComposerAttachment } from "./composerImages";
import {
  canUploadComposerAttachment,
  composerAttachmentUploadBlockReason,
  composerAttachmentUploadKey,
  composerAttachmentsStillUploading,
  composerDraftEnvironmentId,
  type ComposerAttachmentUploadState,
} from "./composerAttachmentUploadQueue";

const environment = (id: string) => EnvironmentId.make(id);

const image = (id = "image-1", sizeBytes = 1024): DraftComposerAttachment => ({
  id,
  type: "image",
  name: "photo.png",
  mimeType: "image/png",
  sizeBytes,
  previewUri: "file:///photo.png",
});

const file = (sizeBytes: number, id = "file-1"): DraftComposerAttachment => ({
  id,
  type: "file",
  name: "notes.pdf",
  mimeType: "application/pdf",
  sizeBytes,
  fileUri: "file:///notes.pdf",
});

type UploadConfig = NonNullable<Parameters<typeof canUploadComposerAttachment>[1]>;

const config = (maxUploadBytes?: number): UploadConfig => ({
  environment: {
    capabilities: maxUploadBytes === undefined ? {} : { fileAttachments: { maxUploadBytes } },
  },
});

const uploading: ComposerAttachmentUploadState = { status: "uploading", progress: 0.5 };
const ready: ComposerAttachmentUploadState = { status: "ready" };
const failed: ComposerAttachmentUploadState = { status: "failed", reason: "network" };

const composerEnvironment = environment("env-a");
const imageKey = composerAttachmentUploadKey(composerEnvironment, "image-1");
const fileKey = composerAttachmentUploadKey(composerEnvironment, "file-1");
const retryLine = "Retry or remove the failed attachment";

describe("composerDraftEnvironmentId", () => {
  it.each<{
    name: string;
    draftKey: string;
    environmentIds: EnvironmentId[];
    queuedMessages?: ReadonlyArray<{ messageId: string; environmentId: EnvironmentId }>;
    draft?: { project?: { environmentId: EnvironmentId } };
    expected: string | null;
  }>([
    {
      name: "a pending task resolves through its queued message",
      draftKey: "pending-task:message-1",
      environmentIds: [],
      queuedMessages: [{ messageId: "message-1", environmentId: environment("env-a") }],
      expected: "env-a",
    },
    {
      name: "an unknown pending task is null",
      draftKey: "pending-task:message-2",
      environmentIds: [],
      queuedMessages: [{ messageId: "message-1", environmentId: environment("env-a") }],
      expected: null,
    },
    {
      name: "a new task uses its draft's project environment",
      draftKey: "new-task:draft-1",
      environmentIds: [],
      draft: { project: { environmentId: environment("env-project") } },
      expected: "env-project",
    },
    {
      name: "a legacy new task key parses its environment",
      draftKey: "new-task:env-legacy:project-1",
      environmentIds: [],
      expected: "env-legacy",
    },
    {
      name: "a legacy key keeps colons inside the environment",
      draftKey: "new-task:env:x:project-1",
      environmentIds: [],
      expected: "env:x",
    },
    {
      name: "a legacy key without a separator is null",
      draftKey: "new-task:nocolon",
      environmentIds: [],
      expected: null,
    },
    {
      name: "a legacy key with an empty project is null",
      draftKey: "new-task:env:",
      environmentIds: [],
      expected: null,
    },
    {
      name: "the longest matching environment wins",
      draftKey: "a:b:thread",
      environmentIds: [environment("a"), environment("a:b")],
      expected: "a:b",
    },
    {
      name: "the environment order does not matter",
      draftKey: "a:b:thread",
      environmentIds: [environment("a:b"), environment("a")],
      expected: "a:b",
    },
    {
      name: "a shorter environment still matches its own key",
      draftKey: "a:thread",
      environmentIds: [environment("a"), environment("a:b")],
      expected: "a",
    },
    {
      name: "a key that starts with no environment is null",
      draftKey: "c:thread",
      environmentIds: [environment("a"), environment("a:b")],
      expected: null,
    },
    {
      name: "an environment name with no colon after it is null",
      draftKey: "a:b",
      environmentIds: [environment("a:b")],
      expected: null,
    },
  ])("$name", ({ draftKey, environmentIds, queuedMessages, draft, expected }) => {
    expect(composerDraftEnvironmentId(draftKey, environmentIds, queuedMessages ?? [], draft)).toBe(
      expected,
    );
  });
});

describe("canUploadComposerAttachment", () => {
  it.each<{
    name: string;
    attachment: DraftComposerAttachment;
    serverConfig: UploadConfig | null | undefined;
    expected: boolean;
  }>([
    {
      name: "an image needs no file capability",
      attachment: image(),
      serverConfig: config(),
      expected: true,
    },
    {
      name: "an image still needs a server config",
      attachment: image(),
      serverConfig: null,
      expected: false,
    },
    {
      name: "a missing config cannot upload a file",
      attachment: file(1),
      serverConfig: undefined,
      expected: false,
    },
    {
      name: "a file needs the file capability",
      attachment: file(1024),
      serverConfig: config(),
      expected: false,
    },
    {
      name: "a file at the advertised max uploads",
      attachment: file(1000),
      serverConfig: config(1000),
      expected: true,
    },
    {
      name: "a file over the advertised max does not",
      attachment: file(1001),
      serverConfig: config(1000),
      expected: false,
    },
    {
      name: "a file at the hard cap uploads even when the server offers more",
      attachment: file(PROVIDER_SEND_TURN_MAX_FILE_BYTES),
      serverConfig: config(PROVIDER_SEND_TURN_MAX_FILE_BYTES * 2),
      expected: true,
    },
    {
      name: "the advertised max is clamped to the hard cap",
      attachment: file(PROVIDER_SEND_TURN_MAX_FILE_BYTES + 1),
      serverConfig: config(PROVIDER_SEND_TURN_MAX_FILE_BYTES * 2),
      expected: false,
    },
  ])("$name", ({ attachment, serverConfig, expected }) => {
    expect(canUploadComposerAttachment(attachment, serverConfig)).toBe(expected);
  });
});

describe("composerAttachmentUploadBlockReason", () => {
  it.each<{
    name: string;
    connected: boolean;
    attachments: DraftComposerAttachment[];
    serverConfig: UploadConfig | null;
    states: Record<string, ComposerAttachmentUploadState>;
    expected: string | null;
  }>([
    {
      name: "a disconnected composer shows no block even for a failed upload",
      connected: false,
      attachments: [image()],
      serverConfig: config(1024),
      states: { [imageKey]: failed },
      expected: null,
    },
    {
      name: "a failed uploadable attachment asks to retry or remove",
      connected: true,
      attachments: [image()],
      serverConfig: config(1024),
      states: { [imageKey]: failed },
      expected: retryLine,
    },
    {
      name: "a failed attachment the composer cannot upload is not a block",
      connected: true,
      attachments: [file(2048)],
      serverConfig: config(),
      states: { [fileKey]: failed },
      expected: null,
    },
    {
      name: "another environment's failure does not block this composer",
      connected: true,
      attachments: [image()],
      serverConfig: config(1024),
      states: { [composerAttachmentUploadKey(environment("env-b"), "image-1")]: failed },
      expected: null,
    },
  ])("$name", ({ connected, attachments, serverConfig, states, expected }) => {
    expect(
      composerAttachmentUploadBlockReason({
        environmentId: composerEnvironment,
        attachments,
        connected,
        serverConfig,
        states,
      }),
    ).toBe(expected);
  });
});

describe("composerAttachmentsStillUploading", () => {
  it.each<{
    name: string;
    attachments: DraftComposerAttachment[];
    serverConfig: UploadConfig | null;
    states: Record<string, ComposerAttachmentUploadState>;
    expected: boolean;
  }>([
    {
      name: "an attachment with no state yet is still queued",
      attachments: [image()],
      serverConfig: config(1024),
      states: {},
      expected: true,
    },
    {
      name: "an uploading attachment is still busy",
      attachments: [image()],
      serverConfig: config(1024),
      states: { [imageKey]: uploading },
      expected: true,
    },
    {
      name: "a ready attachment is done",
      attachments: [image()],
      serverConfig: config(1024),
      states: { [imageKey]: ready },
      expected: false,
    },
    {
      name: "a failed attachment is not uploading",
      attachments: [image()],
      serverConfig: config(1024),
      states: { [imageKey]: failed },
      expected: false,
    },
    {
      name: "an attachment the composer cannot upload is ignored",
      attachments: [file(2048)],
      serverConfig: config(),
      states: { [fileKey]: uploading },
      expected: false,
    },
    {
      name: "an empty list is not uploading",
      attachments: [],
      serverConfig: config(1024),
      states: {},
      expected: false,
    },
  ])("$name", ({ attachments, serverConfig, states, expected }) => {
    expect(
      composerAttachmentsStillUploading({
        environmentId: composerEnvironment,
        attachments,
        serverConfig,
        states,
      }),
    ).toBe(expected);
  });
});
