/**
 * The one window-list state every surface names.
 *
 * `pending` is the Mac still preparing a list (or no answer yet); `denied` is
 * its refusal; `empty` is a ready list with nothing in it; `choices` is a
 * ready list with windows. `failed` and `closed` are not offer phases: a
 * caller supplies them from a request that rejected or from an offer that is
 * no longer live, and they outrank a stale offer still held on screen.
 */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";
import type { WindowChoice, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";

export type WindowListState = "pending" | "denied" | "empty" | "choices" | "failed" | "closed";

export function windowListState(
  offer:
    | { readonly phase: WindowOffer["phase"]; readonly choices: readonly WindowChoice[] }
    | undefined,
  facts: { readonly failed?: boolean; readonly closed?: boolean } = {},
): WindowListState {
  if (facts.failed === true) return "failed";
  if (facts.closed === true) return "closed";
  if (offer === undefined) return "pending";
  switch (offer.phase) {
    case "available":
    case "pending":
      return "pending";
    case "denied":
      return "denied";
    case "ready":
      return offer.choices.length === 0 ? "empty" : "choices";
  }
}

/**
 * One line per state for every surface. A terminal state never reads as a
 * spinner, and a pending one never reads as an empty list.
 */
export const windowListCopy = {
  pending: () => m(msg("Loading windows…")),
  choosing: () => m(msg("Opening window…")),
  denied: () => m(msg("The Mac did not allow window sharing.")),
  empty: () =>
    m(
      msg(
        "No windows are available. Open an app on your Mac, and allow AppShare under Screen & System Audio Recording in the Mac’s System Settings.",
      ),
    ),
  choices: () => m(msg("Choose a window")),
  failed: () => m(msg("Couldn’t load the window list.")),
  closed: () => m(msg("The window list closed.")),
} as const;
