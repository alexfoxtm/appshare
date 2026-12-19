/**
 * Composer attachment retention: a preview and the draft can hold the same
 * attachment, so its file is deleted only when the last holder releases it.
 * Normalized keys make an iOS container UUID change or a `/private` prefix
 * compare equal, while a `..` segment, a host or an outside URI stays itself.
 */

import { describe, expect, it } from "vite-plus/test";

import {
  composerAttachmentFileReferenceKey,
  isComposerAttachmentFileRetained,
  retainComposerAttachmentFile,
} from "./composerAttachmentFiles";

const APP = "11111111-1111-1111-1111-111111111111";
const OTHER_APP = "33333333-3333-3333-3333-333333333333";
const FILE_ID = "22222222-2222-2222-2222-222222222222";
const DOCS = `file:///var/mobile/Containers/Data/Application/${APP}/Documents`;
const OTHER_DOCS = `file:///var/mobile/Containers/Data/Application/${OTHER_APP}/Documents`;
const OWNED = `${DOCS}/t3-composer-attachments`;

// The counter map is module-level, so every row gets its own file.
let nextFile = 0;
const ownedFile = () => `${OWNED}/retention-${nextFile++}.png`;

function callbackCounter() {
  let calls = 0;
  return {
    callback: () => {
      calls += 1;
    },
    calls: () => calls,
  };
}

type RetentionOutcome = {
  readonly retained: boolean;
  readonly callbacks: readonly number[];
};

type RetentionRow = {
  readonly name: string;
  readonly run: (uri: string) => RetentionOutcome;
  readonly expected: RetentionOutcome;
};

const retentionRows: readonly RetentionRow[] = [
  {
    name: "a retained file stays retained",
    run: (uri) => {
      retainComposerAttachmentFile(uri, () => {});
      return { retained: isComposerAttachmentFileRetained(uri), callbacks: [] };
    },
    expected: { retained: true, callbacks: [] },
  },
  {
    name: "the last release clears the file and calls its callback once",
    run: (uri) => {
      const counter = callbackCounter();
      retainComposerAttachmentFile(uri, counter.callback)();
      return { retained: isComposerAttachmentFileRetained(uri), callbacks: [counter.calls()] };
    },
    expected: { retained: false, callbacks: [1] },
  },
  {
    name: "one holder releasing keeps the file for the other",
    run: (uri) => {
      const counter = callbackCounter();
      const release = retainComposerAttachmentFile(uri, counter.callback);
      retainComposerAttachmentFile(uri, counter.callback);
      release();
      return { retained: isComposerAttachmentFileRetained(uri), callbacks: [counter.calls()] };
    },
    expected: { retained: true, callbacks: [0] },
  },
  {
    name: "the second release clears the file and calls the callback once",
    run: (uri) => {
      const counter = callbackCounter();
      const first = retainComposerAttachmentFile(uri, counter.callback);
      const second = retainComposerAttachmentFile(uri, counter.callback);
      first();
      second();
      return { retained: isComposerAttachmentFileRetained(uri), callbacks: [counter.calls()] };
    },
    expected: { retained: false, callbacks: [1] },
  },
  {
    name: "releasing the same handle twice clears once",
    run: (uri) => {
      const counter = callbackCounter();
      const release = retainComposerAttachmentFile(uri, counter.callback);
      release();
      release();
      return { retained: isComposerAttachmentFileRetained(uri), callbacks: [counter.calls()] };
    },
    expected: { retained: false, callbacks: [1] },
  },
  {
    name: "the callback belongs to the release that reaches zero",
    run: (uri) => {
      const first = callbackCounter();
      const second = callbackCounter();
      const releaseFirst = retainComposerAttachmentFile(uri, first.callback);
      const releaseSecond = retainComposerAttachmentFile(uri, second.callback);
      releaseFirst();
      releaseSecond();
      return {
        retained: isComposerAttachmentFileRetained(uri),
        callbacks: [first.calls(), second.calls()],
      };
    },
    expected: { retained: false, callbacks: [0, 1] },
  },
];

describe("retainComposerAttachmentFile", () => {
  for (const row of retentionRows) {
    it(row.name, () => {
      expect(row.run(ownedFile())).toEqual(row.expected);
    });
  }
});

type NormalizationRow = {
  readonly name: string;
  readonly first: string;
  readonly second: string;
  readonly sameKey: boolean;
};

const normalizationRows: readonly NormalizationRow[] = [
  {
    name: "a /private prefix is the same file",
    first: `file:///var/mobile/Containers/Data/Application/${APP}/Documents/t3-composer-attachments/private-prefix.png`,
    second: `file:///private/var/mobile/Containers/Data/Application/${APP}/Documents/t3-composer-attachments/private-prefix.png`,
    sameKey: true,
  },
  {
    name: "an iOS app-container UUID change is the same file",
    first: `${DOCS}/t3-composer-attachments/${FILE_ID}-photo.png`,
    second: `${OTHER_DOCS}/t3-composer-attachments/${FILE_ID}-photo.png`,
    sameKey: true,
  },
  {
    name: "different files under the owned directory are different keys",
    first: `${OWNED}/key-a.png`,
    second: `${OWNED}/key-b.png`,
    sameKey: false,
  },
  {
    name: "a picker URI and a temp file are keyed by their raw URI",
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
    first: "file://host/t3-composer-attachments/hosted.png",
    second: `${OWNED}/hosted.png`,
    sameKey: false,
  },
];

describe("composerAttachmentFileReferenceKey", () => {
  for (const row of normalizationRows) {
    it(row.name, () => {
      expect(
        composerAttachmentFileReferenceKey(row.first) ===
          composerAttachmentFileReferenceKey(row.second),
      ).toBe(row.sameKey);

      const releaseFirst = retainComposerAttachmentFile(row.first, () => {});
      expect(isComposerAttachmentFileRetained(row.second)).toBe(row.sameKey);
      releaseFirst();
      expect(isComposerAttachmentFileRetained(row.first)).toBe(false);
      expect(isComposerAttachmentFileRetained(row.second)).toBe(false);

      const releaseSecond = retainComposerAttachmentFile(row.second, () => {});
      expect(isComposerAttachmentFileRetained(row.first)).toBe(row.sameKey);
      releaseSecond();
      expect(isComposerAttachmentFileRetained(row.first)).toBe(false);
    });
  }
});
