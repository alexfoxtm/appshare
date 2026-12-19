import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

import type { IncomingShareDraft } from "./incoming-share-model";

const mocks = vi.hoisted(() => ({
  buildIncomingShareDraft: vi.fn(),
  classifyIncomingShareForServer: vi.fn(),
  saveIncomingShare: vi.fn(),
  alert: vi.fn(),
}));

vi.mock("./incoming-share-model", () => ({
  buildIncomingShareDraft: mocks.buildIncomingShareDraft,
  classifyIncomingShareForServer: mocks.classifyIncomingShareForServer,
}));
vi.mock("./incoming-share-storage", () => ({ saveIncomingShare: mocks.saveIncomingShare }));
vi.mock("../../components/ui/Dialog", () => ({ alert: mocks.alert }));
vi.mock("../../i18n/messages", async () => {
  const { mFallback } = await import("gt-react-native");
  return { m: mFallback };
});

import { receiveIncomingShare } from "./incoming-share-intake";

const draft = (over: Partial<IncomingShareDraft> = {}): IncomingShareDraft => ({
  schemaVersion: 1,
  id: "share",
  createdAt: "2026-01-01T00:00:00.000Z",
  text: "",
  attachments: [],
  warnings: [],
  ...over,
});

const attachment = (id: string) =>
  ({
    id,
    type: "file",
    name: `${id}.bin`,
    mimeType: "application/octet-stream",
    sizeBytes: 1,
    fileUri: `file:///tmp/${id}.bin`,
  }) as never;

const input = (
  over: Partial<Parameters<typeof receiveIncomingShare>[0]> = {},
): Parameters<typeof receiveIncomingShare>[0] =>
  ({
    payloads: [],
    resolvedPayloads: [],
    fileReader: { readBase64: async () => "", removeOwnedFile: async () => {} },
    id: "share",
    createdAt: "2026-01-01T00:00:00.000Z",
    serverConfig: null,
    ...over,
  }) as never;

describe("receiveIncomingShare", () => {
  beforeEach(() => {
    vi.resetAllMocks();
  });

  it("returns pending without storing or showing a refusal", async () => {
    const showRefusal = vi.fn();
    mocks.buildIncomingShareDraft.mockResolvedValue(draft({ text: "hello" }));
    mocks.classifyIncomingShareForServer.mockReturnValue({ status: "pending" });

    const result = await receiveIncomingShare(input({ showRefusal }));

    expect(result).toEqual({ status: "pending" });
    expect(mocks.saveIncomingShare).not.toHaveBeenCalled();
    expect(showRefusal).not.toHaveBeenCalled();
    expect(mocks.alert).not.toHaveBeenCalled();
  });

  it("stores an accepted share and returns it without a refusal", async () => {
    const accepted = { status: "accepted", draft: draft({ text: "hello" }) } as const;
    const showRefusal = vi.fn();
    mocks.buildIncomingShareDraft.mockResolvedValue(draft({ text: "hello" }));
    mocks.classifyIncomingShareForServer.mockReturnValue(accepted);
    mocks.saveIncomingShare.mockResolvedValue(accepted);

    const result = await receiveIncomingShare(input({ showRefusal }));

    expect(mocks.saveIncomingShare).toHaveBeenCalledTimes(1);
    expect(result).toEqual(accepted);
    expect(showRefusal).not.toHaveBeenCalled();
    expect(mocks.alert).not.toHaveBeenCalled();
  });

  it("shows a storage refusal through the provided showRefusal", async () => {
    const draftValue = draft({ text: "hello" });
    const refused = { status: "refused", draft: draftValue, reason: "storage said no" } as const;
    const showRefusal = vi.fn();
    mocks.buildIncomingShareDraft.mockResolvedValue(draftValue);
    mocks.classifyIncomingShareForServer.mockReturnValue({
      status: "accepted",
      draft: draftValue,
    });
    mocks.saveIncomingShare.mockResolvedValue(refused);

    const result = await receiveIncomingShare(input({ showRefusal }));

    expect(result).toEqual(refused);
    expect(showRefusal).toHaveBeenCalledWith("storage said no");
    expect(mocks.alert).not.toHaveBeenCalled();
  });

  it("alerts with the refusal title and reason when no showRefusal is provided", async () => {
    const draftValue = draft({ text: "hello" });
    const refused = { status: "refused", draft: draftValue, reason: "storage said no" } as const;
    mocks.buildIncomingShareDraft.mockResolvedValue(draftValue);
    mocks.classifyIncomingShareForServer.mockReturnValue({
      status: "accepted",
      draft: draftValue,
    });
    mocks.saveIncomingShare.mockResolvedValue(refused);

    await receiveIncomingShare(input());

    expect(mocks.alert).toHaveBeenCalledWith("Share not added", "storage said no");
  });

  it("stores the classified draft, with filtered attachments and merged warnings", async () => {
    const built = draft({
      attachments: [attachment("kept"), attachment("dropped")],
      warnings: ["built warning"],
    });
    const classifiedDraft = draft({
      attachments: [attachment("kept")],
      warnings: ["built warning", "filtered warning"],
    });
    const serverConfig = { environment: { capabilities: {} } };
    mocks.buildIncomingShareDraft.mockResolvedValue(built);
    mocks.classifyIncomingShareForServer.mockReturnValue({
      status: "accepted",
      draft: classifiedDraft,
    });
    mocks.saveIncomingShare.mockResolvedValue({ status: "accepted", draft: classifiedDraft });

    await receiveIncomingShare(input({ serverConfig }));

    expect(mocks.classifyIncomingShareForServer).toHaveBeenCalledWith(built, serverConfig);
    expect(mocks.saveIncomingShare).toHaveBeenCalledWith(classifiedDraft);
  });
});
