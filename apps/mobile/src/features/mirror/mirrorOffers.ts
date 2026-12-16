/**
 * Offer-scoped window rows (round 2/3) and the one window-list state every
 * surface names.
 *
 * `WindowChoice.id` is valid inside its offer only (contract §4.3): pages
 * appended by the chooser pager must keep their own `offerId` instead of
 * inheriting the first page's. Rows act only on `ready` offers.
 */

import { msg } from "gt-react-native";

import { m, type MessageResolver } from "../../i18n/messages";
import type { WindowChoice, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";

export type WindowOfferPhase = WindowOffer["phase"];

export type WindowOfferPage = {
  readonly offerId: string;
  readonly phase: WindowOfferPhase;
  readonly choices: readonly WindowChoice[];
};

export type WindowOfferRow = {
  readonly offerId: string;
  readonly phase: WindowOfferPhase;
  readonly choice: WindowChoice;
};

/** Flatten pager pages into rows that each carry their own offer. */
export function flattenOfferPages(pages: readonly WindowOfferPage[]): WindowOfferRow[] {
  return pages.flatMap((page) =>
    page.choices.map((choice) => ({ offerId: page.offerId, phase: page.phase, choice })),
  );
}

/** Act only on ready/current choices; later offer updates re-gate the rows. */
export function isOfferActionable(phase: WindowOfferPhase): boolean {
  return phase === "ready";
}

/**
 * One window list's presentation, shared by the stage's full-screen chooser,
 * the paginated sheet and the guided diagnosis so no surface groups two
 * states as one.
 *
 * `pending` is the Mac still preparing a list (or no answer yet); `denied` is
 * its refusal; `empty` is a ready list with nothing in it; `choices` is a
 * ready list with windows. `failed` and `closed` are not offer phases: a
 * caller supplies them from a request that rejected or from an offer that is
 * no longer live, and they outrank a stale offer still held on screen.
 */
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

/** No terminal answer is still being prepared: no spinner belongs on it. */
export function isWindowListTerminal(state: WindowListState): boolean {
  return state !== "pending" && state !== "choices";
}

/**
 * One line per state for every surface. A terminal state never reads as a
 * spinner, and a pending one never reads as an empty list.
 */
export const windowListCopy = {
  pending: (resolve: MessageResolver = m) => resolve(msg("Loading windows…")),
  choosing: (resolve: MessageResolver = m) => resolve(msg("Opening window…")),
  denied: (resolve: MessageResolver = m) => resolve(msg("The Mac did not allow window sharing.")),
  empty: (resolve: MessageResolver = m) =>
    resolve(
      msg(
        "No windows are available. Open an app on your Mac, and allow AppShare under Screen & System Audio Recording in the Mac’s System Settings.",
      ),
    ),
  choices: (resolve: MessageResolver = m) => resolve(msg("Choose a window")),
  failed: (resolve: MessageResolver = m) => resolve(msg("Couldn’t load the window list.")),
  closed: (resolve: MessageResolver = m) => resolve(msg("The window list closed.")),
} as const;
