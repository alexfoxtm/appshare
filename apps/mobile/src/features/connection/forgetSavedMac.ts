import { msg } from "gt-react-native";

import { confirm } from "../../components/ui/Dialog";
import type { Removal } from "../../connection/homePairing";
import { m } from "../../i18n/messages";

/**
 * The one Forget confirmation, shared by Saved Macs and a pairing error that
 * names a stale Mac. Callers own what happens after the confirmation.
 */
export function confirmForgetSavedMac(request: {
  readonly label: string;
  readonly onConfirm: () => void;
  readonly onCancel?: () => void;
}): void {
  confirm({
    title: m(msg("Forget on this device?")),
    message:
      request.label +
      "\n" +
      m(msg("To revoke access on your Mac, remove this device in Settings → Devices.")),
    confirmText: m(msg("Forget")),
    destructive: true,
    onCancel: request.onCancel,
    onConfirm: request.onConfirm,
  });
}

/** The outcome of a Forget, in the same words wherever it is reported. */
export function forgetSavedMacResultText(status: Removal["status"]): string {
  switch (status) {
    case "forgotten":
      return m(msg("Forgotten on this device."));
    case "stale":
      return m(msg("This pairing changed. Check Saved Macs again."));
    case "managed-elsewhere":
      return m(msg("Manage this Mac in AppShare Network."));
    case "storage-failure":
      return m(msg("Removal wasn’t confirmed. Check Saved Macs before trying again."));
  }
}
