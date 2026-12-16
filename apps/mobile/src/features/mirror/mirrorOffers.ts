/**
 * Offer-scoped window rows (round 2/3).
 *
 * `WindowChoice.id` is valid inside its offer only (contract §4.3): pages
 * appended by the chooser pager must keep their own `offerId` instead of
 * inheriting the first page's. Rows act only on `ready` offers.
 */

import type {
  WindowChoice,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";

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
