import { beforeEach, expect, it, vi } from "vite-plus/test";

import type { ConfirmDialogRequest } from "../../components/ui/Dialog";
import type { Removal } from "../../connection/homePairing";

const dialog = vi.hoisted(() => ({
  confirm: vi.fn<(request: ConfirmDialogRequest) => void>(),
}));

vi.mock("../../components/ui/Dialog", () => ({ confirm: dialog.confirm }));

import { confirmForgetSavedMac, forgetSavedMacResultText } from "./forgetSavedMac";

const macLabel = "Studio Mac";
const revokeHint = "To revoke access on your Mac, remove this device in Settings → Devices.";

beforeEach(() => {
  dialog.confirm.mockReset();
});

function confirmRequest(): ConfirmDialogRequest {
  const request = dialog.confirm.mock.lastCall?.[0];
  if (!request) throw new Error("confirm was not called");
  return request;
}

it("gives every removal status its own non-empty sentence", () => {
  const statuses = [
    "forgotten",
    "stale",
    "managed-elsewhere",
    "storage-failure",
  ] as const satisfies ReadonlyArray<Removal["status"]>;
  const texts = statuses.map((status) => forgetSavedMacResultText(status));
  for (const text of texts) expect(text.trim()).not.toBe("");
  expect(new Set(texts).size).toBe(statuses.length);
});

it("never says the Mac was forgotten when storage failed", () => {
  expect(forgetSavedMacResultText("storage-failure")).not.toMatch(/forgotten/i);
});

it("asks destructively before forgetting, naming the Mac and how to revoke it", () => {
  const onConfirm = vi.fn();
  confirmForgetSavedMac({ label: macLabel, onConfirm });

  const request = confirmRequest();
  expect(request.title).toBe("Forget on this device?");
  expect(request.message).toBe(`${macLabel}\n${revokeHint}`);
  expect(request.confirmText).toBe("Forget");
  expect(request.destructive).toBe(true);

  request.onConfirm();
  expect(onConfirm).toHaveBeenCalledTimes(1);
});

it("backs out on Cancel without forgetting", () => {
  const onConfirm = vi.fn();
  const onCancel = vi.fn();
  confirmForgetSavedMac({ label: macLabel, onConfirm, onCancel });

  confirmRequest().onCancel?.();
  expect(onCancel).toHaveBeenCalledTimes(1);
  expect(onConfirm).not.toHaveBeenCalled();
});
