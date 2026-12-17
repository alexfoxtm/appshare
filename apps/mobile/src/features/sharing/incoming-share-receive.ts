import { msg } from "gt-react-native";

import { alert } from "../../components/ui/Dialog";
import { m } from "../../i18n/messages";

import {
  receiveIncomingShare,
  type IncomingShareDraft,
  type IncomingShareReceipt,
  type IncomingShareSession,
} from "./incoming-share-model";
import { loadIncomingShareDrafts } from "./incoming-share-storage";

// A stored share stays until it is imported or removed, so tell the person once per launch.
const presentedShareIds = new Set<string>();

/** The sentence a refusal shows, even when the share's own warning is blank. */
function incomingShareRefusalText(reason: string | null): string {
  const text = reason?.trim() ?? "";
  return text.length > 0 ? text : m(msg("The shared content is not supported by the composer."));
}

function presentIncomingShareRefusal(shareId: string, reason: string | null): void {
  if (presentedShareIds.has(shareId)) {
    return;
  }
  presentedShareIds.add(shareId);
  alert(m(msg("Shared content was not added")), incomingShareRefusalText(reason));
}

/** Receives one share and shows a refusal, keeping the session the receipt returns. */
function receiveIncomingShareForPerson(
  session: IncomingShareSession,
  share: IncomingShareDraft,
): IncomingShareReceipt {
  const receipt = receiveIncomingShare(session, share);
  if (receipt.refusalReason !== null) {
    presentIncomingShareRefusal(share.id, receipt.refusalReason);
  }
  return receipt;
}

/**
 * Folds the stored shares through the session. Receiving is the only place a
 * refused share is dropped, so it reports each refusal instead of losing it.
 */
export async function receiveStoredIncomingShares(): Promise<IncomingShareSession> {
  let session: IncomingShareSession = { shares: [] };
  for (const share of await loadIncomingShareDrafts()) {
    session = receiveIncomingShareForPerson(session, share).session;
  }
  return session;
}
