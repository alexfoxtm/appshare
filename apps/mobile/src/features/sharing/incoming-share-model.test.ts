import { describe, expect, it } from "vite-plus/test";
import type { SharePayload } from "expo-sharing";

import {
  buildIncomingShareDraft,
  receiveIncomingShare,
  type IncomingShareDraft,
} from "./incoming-share-model";

const NOW = "2026-12-17T12:00:00.000Z";

function draft(overrides: Partial<IncomingShareDraft> = {}): IncomingShareDraft {
  return {
    schemaVersion: 1,
    id: "share-1",
    createdAt: NOW,
    text: "",
    attachments: [],
    warnings: [],
    ...overrides,
  };
}

const noFiles = {
  readBase64: async () => "",
  removeOwnedFile: () => {},
};

function build(payloads: ReadonlyArray<SharePayload>, id = "share-new") {
  return buildIncomingShareDraft({
    payloads,
    resolvedPayloads: [],
    fileReader: noFiles,
    id,
    createdAt: NOW,
  });
}

describe("receiving an incoming share", () => {
  it("joins an accepted share in front of the session", () => {
    const previous = draft({ id: "share-previous", text: "Still here" });
    const next = draft({ id: "share-next", text: "Look at this" });

    const receipt = receiveIncomingShare({ shares: [previous] }, next);

    expect(receipt.refusalReason).toBeNull();
    expect(receipt.session.shares).toEqual([next, previous]);
  });

  it("replaces an earlier copy of a retried share instead of doubling it", () => {
    const earlier = draft({ id: "share-retried", text: "First read" });
    const other = draft({ id: "share-other", text: "Unrelated" });
    const retried = draft({ id: "share-retried", text: "Second read" });

    const receipt = receiveIncomingShare({ shares: [earlier, other] }, retried);

    expect(receipt.session.shares).toEqual([retried, other]);
  });

  it("shows the reason a share was refused and leaves the previous session alone", async () => {
    const previous = draft({ id: "share-previous", text: "Still here" });
    const session = { shares: [previous] };

    const refused = await build([
      { shareType: "image", value: "file:///share/scan.tiff", mimeType: "image/tiff" },
    ]);
    const receipt = receiveIncomingShare(session, refused);

    expect(receipt.refusalReason).toBe("'scan.tiff' is not a supported image type.");
    // The refusal keeps the very same session: nothing joined, nothing was displaced.
    expect(receipt.session).toBe(session);
    expect(receipt.session.shares).toEqual([previous]);
  });

  it("still names a reason when the share carries no warning of its own", () => {
    const session = { shares: [draft({ id: "share-previous", text: "Still here" })] };

    const receipt = receiveIncomingShare(session, draft({ text: "   " }));

    expect(receipt.refusalReason).toBe("The shared content is not supported by the composer.");
    expect(receipt.session).toBe(session);
  });

  it("does not show a blank warning as the reason", () => {
    const session = { shares: [draft({ id: "share-previous", text: "Still here" })] };

    const receipt = receiveIncomingShare(session, draft({ warnings: ["  "] }));

    expect(receipt.refusalReason).toBe("The shared content is not supported by the composer.");
    expect(receipt.session).toBe(session);
  });

  it("uses the first warning that has words", () => {
    const session = { shares: [] };

    const receipt = receiveIncomingShare(session, draft({ warnings: ["", "The file is empty."] }));

    expect(receipt.refusalReason).toBe("The file is empty.");
  });

  it("accepts a share that kept usable text even when one attachment was skipped", async () => {
    const share = await build([
      { shareType: "text", value: "Read this" },
      { shareType: "image", value: "file:///share/scan.tiff", mimeType: "image/tiff" },
    ]);

    expect(share.warnings).toHaveLength(1);
    const receipt = receiveIncomingShare({ shares: [] }, share);
    expect(receipt.refusalReason).toBeNull();
    expect(receipt.session.shares).toEqual([share]);
  });
});
