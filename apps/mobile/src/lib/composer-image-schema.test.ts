/**
 * Draft attachment decode gate: an image must carry a file or inline bytes and
 * a file must carry a non-empty fileUri, or a restored draft comes back broken.
 */

import { Option } from "effect";
import * as Schema from "effect/Schema";
import { describe, expect, it } from "vite-plus/test";

import { DraftComposerAttachmentSchema } from "./composer-image-schema";

const decode = Schema.decodeUnknownOption(DraftComposerAttachmentSchema);

const outcome = (input: unknown) => (Option.isSome(decode(input)) ? "Some" : "None");

const image = (fields: Record<string, unknown>) => ({
  id: "image-1",
  previewUri: "file:///preview.png",
  type: "image",
  name: "photo.png",
  mimeType: "image/png",
  sizeBytes: 10,
  ...fields,
});

const file = (fields: Record<string, unknown> = {}) => ({
  id: "file-1",
  type: "file",
  name: "notes.txt",
  mimeType: "text/plain",
  sizeBytes: 10,
  fileUri: "file:///notes.txt",
  ...fields,
});

const { fileUri: _fileUri, ...fileWithoutUri } = file();

const rows: readonly {
  readonly name: string;
  readonly input: unknown;
  readonly expected: string;
}[] = [
  { name: "image with fileUri", input: image({ fileUri: "file:///photo.png" }), expected: "Some" },
  {
    name: "image with dataUrl",
    input: image({ dataUrl: "data:image/png;base64,AA==" }),
    expected: "Some",
  },
  {
    name: "image with both",
    input: image({ fileUri: "file:///photo.png", dataUrl: "data:image/png;base64,AA==" }),
    expected: "Some",
  },
  { name: "image with neither", input: image({}), expected: "None" },
  { name: "image with empty fileUri", input: image({ fileUri: "" }), expected: "None" },
  { name: "image with empty dataUrl", input: image({ dataUrl: "" }), expected: "None" },
  { name: "file with fileUri", input: file(), expected: "Some" },
  { name: "file without fileUri", input: fileWithoutUri, expected: "None" },
  { name: "file with empty fileUri", input: file({ fileUri: "" }), expected: "None" },
  {
    name: "file with a pasted-text source",
    input: file({ source: { _tag: "pasted-text" } }),
    expected: "Some",
  },
  { name: "object with type video", input: { type: "video" }, expected: "None" },
];

describe("DraftComposerAttachmentSchema", () => {
  it.each(rows)("$name decodes to $expected", ({ input, expected }) => {
    expect(outcome(input)).toBe(expected);
  });
});
