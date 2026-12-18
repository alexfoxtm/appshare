import { msg } from "gt-react-native";

import * as Dialog from "../../components/ui/Dialog";
import { m } from "../../i18n/messages";
import {
  buildIncomingShareDraft,
  classifyIncomingShareForServer,
  type IncomingShareFileReader,
  type IncomingShareOutcome,
} from "./incoming-share-model";
import { saveIncomingShare } from "./incoming-share-storage";

type BuildInput = Parameters<typeof buildIncomingShareDraft>[0];

export type IncomingShareIntakeResult = IncomingShareOutcome | { readonly status: "pending" };

/** Puts the refusal reason on screen as an alert. */
export function showIncomingShareRefusal(reason: string): void {
  Dialog.alert(m(msg("Share not added")), reason);
}

/**
 * Builds, filters and stores one incoming share. A refused share (nothing usable, or everything
 * filtered out by the server's limits) shows its reason and stores nothing, so earlier shares and
 * sessions stay as they were.
 */
export async function receiveIncomingShare(input: {
  readonly payloads: BuildInput["payloads"];
  readonly resolvedPayloads: BuildInput["resolvedPayloads"];
  readonly fileReader: IncomingShareFileReader;
  readonly id: string;
  readonly createdAt: string;
  readonly serverConfig: Parameters<typeof classifyIncomingShareForServer>[1];
  readonly showRefusal?: (reason: string) => void;
}): Promise<IncomingShareIntakeResult> {
  const built = await buildIncomingShareDraft(input);
  const classified = classifyIncomingShareForServer(built, input.serverConfig);
  if (classified.status === "pending") {
    return classified;
  }
  // Storing re-checks the draft and writes only an accepted one.
  const outcome = await saveIncomingShare(classified.draft);
  if (outcome.status === "refused") {
    (input.showRefusal ?? showIncomingShareRefusal)(outcome.reason);
  }
  return outcome;
}
