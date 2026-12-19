/**
 * Composer attachment retention: a preview and the draft can hold the same
 * attachment, so its file is deleted only when the last holder releases it.
 * Normalized keys make an iOS container UUID change or a `/private` prefix
 * compare equal, while a `..` segment, a host or an outside URI stays itself.
 */

import { describe, expect, it } from "vite-plus/test";

import {
  isComposerAttachmentFileRetained,
  retainComposerAttachmentFile,
} from "./composerAttachmentFiles";

const APP = "11111111-1111-1111-1111-111111111111";
const OTHER_APP = "33333333-3333-3333-3333-333333333333";
const FILE_ID = "22222222-2222-2222-2222-222222222222";
const DOCS = `file:///var/mobile/Containers/Data/Application/${APP}/Documents`;
const OWNED = `${DOCS}/t3-composer-attachments`;

// The counter map is module-level, so every row gets its own file.
let nextFile = 0;
const ownedFile = () => `${OWNED}/retention-${nextFile++}.png`;

type RetentionStep = { retain: string } | { release: string };

describe("retainComposerAttachmentFile", () => {
  it.each<{
    name: string;
    steps: ReadonlyArray<RetentionStep>;
    retained: boolean;
    released: string[];
  }>([
    {
      name: "a retained file stays retained",
      steps: [{ retain: "owner" }],
      retained: true,
      released: [],
    },
    {
      name: "the last release clears the file and calls its callback",
      steps: [{ retain: "owner" }, { release: "owner" }],
      retained: false,
      released: ["owner"],
    },
    {
      name: "one of two holders releasing keeps the file",
      steps: [{ retain: "draft" }, { retain: "preview" }, { release: "draft" }],
      retained: true,
      released: [],
    },
    {
      name: "the second holder releasing clears the file once",
      steps: [
        { retain: "draft" },
        { retain: "preview" },
        { release: "draft" },
        { release: "preview" },
      ],
      retained: false,
      released: ["preview"],
    },
    {
      name: "releasing the same handle twice calls the callback once",
      steps: [{ retain: "owner" }, { release: "owner" }, { release: "owner" }],
      retained: false,
      released: ["owner"],
    },
    {
      name: "the callback belongs to the release that reaches zero",
      steps: [
        { retain: "first" },
        { retain: "second" },
        { release: "first" },
        { release: "second" },
      ],
      retained: false,
      released: ["second"],
    },
  ])("$name", ({ steps, retained, released }) => {
    const uri = ownedFile();
    const handles = new Map<string, () => void>();
    const calls: string[] = [];
    for (const step of steps) {
      if ("retain" in step) {
        handles.set(
          step.retain,
          retainComposerAttachmentFile(uri, () => calls.push(step.retain)),
        );
      } else {
        handles.get(step.release)?.();
      }
    }

    expect(isComposerAttachmentFileRetained(uri)).toBe(retained);
    expect(calls).toEqual(released);
  });
});

describe("composerAttachmentFileReferenceKey", () => {
  it.each<{
    name: string;
    first: string;
    second: string;
    sameKey: boolean;
  }>([
    {
      name: "a /private prefix names the same file",
      first: `${DOCS}/t3-composer-attachments/private.png`,
      second: `${DOCS.replace("file:///var/", "file:///private/var/")}/t3-composer-attachments/private.png`,
      sameKey: true,
    },
    {
      name: "an iOS container UUID change names the same file",
      first: `${DOCS}/t3-composer-attachments/${FILE_ID}-photo.png`,
      second: `${DOCS.replace(APP, OTHER_APP)}/t3-composer-attachments/${FILE_ID}-photo.png`,
      sameKey: true,
    },
    {
      name: "different file names are different keys",
      first: `${OWNED}/a.png`,
      second: `${OWNED}/b.png`,
      sameKey: false,
    },
    {
      name: "an outside URI is keyed as itself",
      first: "content://picker/x",
      second: "file:///tmp/x",
      sameKey: false,
    },
    {
      name: "a .. segment is not owned",
      first: `${OWNED}/../secret.txt`,
      second: `${OWNED}/secret.txt`,
      sameKey: false,
    },
    {
      name: "a file URL with a host is not owned",
      first: "file://host/t3-composer-attachments/a.png",
      second: `${OWNED}/a.png`,
      sameKey: false,
    },
  ])("$name", ({ first, second, sameKey }) => {
    const release = retainComposerAttachmentFile(second, () => {});

    expect(isComposerAttachmentFileRetained(first)).toBe(sameKey);

    release();
    expect(isComposerAttachmentFileRetained(first)).toBe(false);
    expect(isComposerAttachmentFileRetained(second)).toBe(false);
  });
});
