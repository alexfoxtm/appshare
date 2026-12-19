/**
 * The one window-list state every surface names. `pending` is the Mac still preparing a list
 * (or no answer yet); `denied` its refusal; `empty` a ready list with nothing in it; `choices`
 * a ready list with windows. `failed` and `closed` are not offer phases: a caller supplies
 * them from a rejected request or a dead offer, and they outrank a stale offer on screen.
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
 * How long a window list may take before the chooser stops calling it a wait.
 * The Mac sends nothing when it lacks screen-recording permission, so a wait
 * without a bound would spin for ever.
 */
export const WINDOW_LIST_TIMEOUT_MS = 9_000;

/**
 * What a window-list state offers after a wait: the plain wait, the bounded
 * timeout's recovery, an empty list's own actions, or a terminal retry.
 */
export type WindowListRecovery = "waiting" | "retry" | "empty" | "none";

export function windowListRecovery(state: WindowListState, waitedMs: number): WindowListRecovery {
  switch (state) {
    case "pending":
      return waitedMs >= WINDOW_LIST_TIMEOUT_MS ? "retry" : "waiting";
    case "empty":
      return "empty";
    case "denied":
    case "failed":
    case "closed":
      return "retry";
    case "choices":
      return "none";
  }
}

/**
 * One line per state for every surface. A terminal state never reads as a
 * spinner, and a pending one never reads as an empty list.
 */
export const windowListCopy = {
  pending: () => m(msg("Looking for open Mac windows…")),
  choosing: () => m(msg("Opening window…")),
  denied: () => m(msg("The Mac did not allow window sharing.")),
  empty: () => m(msg("No open windows on your Mac")),
  choices: () => m(msg("Choose a window")),
  failed: () => m(msg("Couldn’t load the window list.")),
  closed: () => m(msg("The window list closed.")),
} as const;
