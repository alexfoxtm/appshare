/**
 * Rows pin the composer-context helpers' precedence: an upload id rebinds by draft index,
 * a model mention waits for whitespace, a referenced preview annotation keeps its
 * screenshot, and an image-only draft sends the bootstrap prompt.
 */

import type { ComposerModelMentionOccurrence } from "@t3tools/client-runtime/composer-model-mentions";
import {
  ComposerContextId,
  type ComposerContextRecord,
  type FileContextRecord,
  type ImageContextRecord,
  type MentionContextRecord,
  type OrchestrationMessageContext,
  type PreviewAnnotationContextRecord,
} from "@t3tools/contracts";
import {
  ATTACHMENT_ONLY_BOOTSTRAP_PROMPT,
  formatComposerContextReference,
} from "@t3tools/shared/composerContextReferences";
import { describe, expect, it } from "vite-plus/test";

import {
  collectComposerModelTokens,
  composerSkillLabels,
  referencedComposerContext,
  serializeComposerMessageForServer,
  uploadedComposerContext,
} from "./composerContext";

const id = (value: string) => ComposerContextId.make(value);

const imageRecord = (contextId: string, attachmentId: string): ImageContextRecord => ({
  version: 1,
  kind: "image",
  contextId: id(contextId),
  label: "a.png",
  attachmentId,
  name: "a.png",
  mimeType: "image/png",
  sizeBytes: 1,
});

const fileRecord = (contextId: string, attachmentId: string): FileContextRecord => ({
  version: 1,
  kind: "file",
  contextId: id(contextId),
  label: "notes.txt",
  attachmentId,
  name: "notes.txt",
  mimeType: "text/plain",
  sizeBytes: 2,
});

const mentionRecord = (contextId: string, path = "src/index.ts"): MentionContextRecord => ({
  version: 1,
  kind: "mention",
  contextId: id(contextId),
  label: path,
  path,
});

const annotationRecord = (
  contextId: string,
  screenshotContextId: string,
): PreviewAnnotationContextRecord => ({
  version: 1,
  kind: "preview-annotation",
  contextId: id(contextId),
  label: "Checkout",
  annotationId: "ann_1",
  pageUrl: "http://localhost:3000/checkout",
  pageTitle: "Checkout",
  comment: "Make the button bigger",
  targetSummary: "1 selected element",
  styleChanges: [],
  screenshotContextId: id(screenshotContextId),
});

const messageContext = (...records: ComposerContextRecord[]): OrchestrationMessageContext => ({
  version: 1,
  records,
});

type ContextKind = Parameters<typeof formatComposerContextReference>[0]["kind"];

const reference = (kind: ContextKind, contextId: string, label: string) =>
  formatComposerContextReference({ kind, contextId: id(contextId), label });

const uploadedRows = [
  ["no context stays none", undefined, [{ id: "a1" }], [{ id: "b1" }], undefined],
  [
    "an upload id rebinds the record",
    messageContext(imageRecord("ctx_1", "a1")),
    [{ id: "a1" }],
    [{ id: "b1" }],
    messageContext(imageRecord("ctx_1", "b1")),
  ],
  [
    "an upload without an id keeps the draft binding",
    messageContext(imageRecord("ctx_1", "a1")),
    [{ id: "a1" }],
    [{}],
    messageContext(imageRecord("ctx_1", "a1")),
  ],
  [
    "a record without an attachment id is unchanged",
    messageContext(mentionRecord("ctx_1")),
    [{ id: "a1" }],
    [{ id: "b1" }],
    messageContext(mentionRecord("ctx_1")),
  ],
  [
    "two drafts pair with two uploads by index",
    messageContext(fileRecord("ctx_1", "a1"), imageRecord("ctx_2", "a2")),
    [{ id: "a1" }, { id: "a2" }],
    [{ id: "b2" }, { id: "b1" }],
    messageContext(fileRecord("ctx_1", "b2"), imageRecord("ctx_2", "b1")),
  ],
] satisfies ReadonlyArray<
  readonly [
    string,
    OrchestrationMessageContext | undefined,
    readonly { readonly id: string }[],
    readonly { readonly id?: string }[],
    OrchestrationMessageContext | undefined,
  ]
>;

describe("uploadedComposerContext", () => {
  it.each(uploadedRows)("%s", (_name, context, drafts, uploaded, expected) => {
    expect(uploadedComposerContext(context, drafts, uploaded)).toEqual(expected);
  });
});

type SkillInput = Parameters<typeof composerSkillLabels>[0][number];

const skillRows = [
  [
    "an enabled, user-invocable skill keeps its display name",
    { name: "pinchtab", displayName: "Pinch Tab", enabled: true, userInvocable: true },
    [["pinchtab", "Pinch Tab"]],
  ],
  [
    "a blank display name falls back to the skill name",
    { name: "pinchtab", displayName: "  ", enabled: true, userInvocable: true },
    [["pinchtab", "pinchtab"]],
  ],
  [
    "a disabled skill is dropped",
    { name: "pinchtab", displayName: "Pinch Tab", enabled: false, userInvocable: true },
    [],
  ],
  [
    "an agent-only skill is dropped",
    { name: "pinchtab", displayName: "Pinch Tab", enabled: true, userInvocable: false },
    [],
  ],
  [
    "a skill that does not say it is user-invocable is kept",
    { name: "pinchtab", displayName: "Pinch Tab", enabled: true },
    [["pinchtab", "Pinch Tab"]],
  ],
] satisfies ReadonlyArray<readonly [string, SkillInput, ReadonlyArray<readonly [string, string]>]>;

describe("composerSkillLabels", () => {
  it.each(skillRows)("%s", (_name, skill, expected) => {
    expect([...composerSkillLabels([skill])]).toEqual(expected);
  });
});

const gpt6Chip: ComposerModelMentionOccurrence = {
  instanceId: "openai",
  model: "gpt-6",
  source: "model:openai/gpt-6",
  start: 0,
  end: "model:openai/gpt-6".length,
};

const modelRows = [
  [
    "a mention followed by whitespace is a token",
    "model:openai/gpt-6 ",
    new Set(["model:openai/gpt-6"]),
    [],
    ["model:openai/gpt-6"],
  ],
  [
    "a mention still being typed is not a token",
    "model:openai/gpt-6",
    new Set(["model:openai/gpt-6"]),
    [],
    [],
  ],
  [
    "an already-chipped mention survives the space being deleted",
    "model:openai/gpt-6",
    new Set(["model:openai/gpt-6"]),
    [gpt6Chip],
    ["model:openai/gpt-6"],
  ],
  [
    "a longer model is not chipped through its prefix",
    "model:openai/gpt-6.1 ",
    new Set(["model:openai/gpt-6"]),
    [],
    [],
  ],
  [
    "an unknown model is not a token",
    "model:openai/gpt-7 ",
    new Set(["model:openai/gpt-6"]),
    [],
    [],
  ],
  [
    "two mentions come back in text order",
    "model:anthropic/opus-4 model:openai/gpt-6 ",
    new Set(["model:openai/gpt-6", "model:anthropic/opus-4"]),
    [],
    ["model:anthropic/opus-4", "model:openai/gpt-6"],
  ],
] satisfies ReadonlyArray<
  readonly [
    string,
    string,
    ReadonlySet<string>,
    ReadonlyArray<ComposerModelMentionOccurrence>,
    ReadonlyArray<string>,
  ]
>;

describe("collectComposerModelTokens", () => {
  it.each(modelRows)("%s", (_name, text, knownModels, preserveTrailingFrom, expected) => {
    expect(
      collectComposerModelTokens(text, knownModels, preserveTrailingFrom).map(
        (token) => token.source,
      ),
    ).toEqual(expected);
  });
});

const firstMention = mentionRecord("ctx_1", "src/a.ts");
const secondMention = mentionRecord("ctx_2", "src/b.ts");
const twoRecords = messageContext(firstMention, secondMention);
const annotation = annotationRecord("ctx_annotation", "ctx_screenshot");
const screenshot = imageRecord("ctx_screenshot", "att_1");

const referencedRows: ReadonlyArray<{
  readonly name: string;
  readonly text: string;
  readonly context: OrchestrationMessageContext | undefined;
  readonly expected: OrchestrationMessageContext | undefined;
  readonly keepsIdentity?: boolean;
}> = [
  {
    name: "no context stays none",
    text: reference("mention", "ctx_1", "src/a.ts"),
    context: undefined,
    expected: undefined,
  },
  {
    name: "only the referenced record is kept",
    text: reference("mention", "ctx_1", "src/a.ts"),
    context: twoRecords,
    expected: messageContext(firstMention),
  },
  {
    name: "referencing every record keeps the same context object",
    text: `${reference("mention", "ctx_1", "src/a.ts")} ${reference("mention", "ctx_2", "src/b.ts")}`,
    context: twoRecords,
    expected: twoRecords,
    keepsIdentity: true,
  },
  {
    name: "no references keeps nothing",
    text: "plain text",
    context: twoRecords,
    expected: undefined,
  },
  {
    name: "a referenced preview annotation keeps its screenshot record too",
    text: reference("preview-annotation", "ctx_annotation", "Checkout"),
    context: messageContext(annotation, screenshot),
    expected: messageContext(annotation, screenshot),
  },
];

describe("referencedComposerContext", () => {
  it.each(referencedRows)("$name", (row) => {
    const result = referencedComposerContext(row.text, row.context);
    expect(result).toEqual(row.expected);
    if (row.keepsIdentity) expect(result).toBe(row.context);
  });
});

const serializeRows = [
  ["plain text without context", "hello", undefined, { text: "hello" }],
  ["text keeps its context", "hello", twoRecords, { text: "hello", context: twoRecords }],
  [
    "an image-only draft sends the bootstrap prompt",
    reference("image", "ctx_screenshot", "a.png"),
    messageContext(screenshot),
    { text: ATTACHMENT_ONLY_BOOTSTRAP_PROMPT, context: messageContext(screenshot) },
  ],
] satisfies ReadonlyArray<
  readonly [
    string,
    string,
    OrchestrationMessageContext | undefined,
    { readonly text: string; readonly context?: OrchestrationMessageContext },
  ]
>;

describe("serializeComposerMessageForServer", () => {
  it.each(serializeRows)("%s", (_name, text, context, expected) => {
    expect(serializeComposerMessageForServer(text, context)).toEqual(expected);
  });
});
