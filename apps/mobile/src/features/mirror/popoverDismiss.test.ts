/**
 * The display popover's close driver: one opening is dismissed once, and a
 * delayed focus restore lands only while that opening, its owner and the
 * originating button are still live. The failure case is the lifecycle
 * guard: a dismissal that lands after a route change, an ownership change or
 * a reopen must not pull focus, and a picked, offscreen or zero-area chooser
 * row must not take it back.
 *
 * Held-callback regressions: a handler captured under opening A must act for
 * A only. Once A is closed, its toggle closes nothing and opens nothing, its
 * pick is refused, and its failure notice still lands (same id) while a newer
 * opening gets neither the notice nor a close. A chooser restore held across a
 * blur and refocus, an owner change or a newer opening must refuse focus even
 * when the route reads active again.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  beginOpening,
  canRestoreChooserFocus,
  canRestoreFocus,
  isLiveOpening,
  isSameOpening,
  makeDispatchGate,
  makeOpeningLive,
  makeToggle,
  mayBeginOpening,
  requestDismissal,
  retire,
  retireHeldOpening,
  sameToken,
  type PopoverOpening,
} from "./popoverDismiss.ts";

const token = { macId: "mac-a", gen: 3, owner: "attempt-1" };

describe("display popover dismissal", () => {
  test("one opening consumes one dismissal and restores focus only to its live origin", () => {
    const opening = beginOpening(token, 42);
    const first = requestDismissal(opening);

    expect(first.dismissal).toBe(first.opening);
    expect(first.opening.token).toEqual(token);
    expect(first.opening.originTag).toBe(42);
    expect(sameToken(first.opening.token, token)).toBe(true);

    // Escape and Android back in the same tick: the second is a no-op.
    const second = requestDismissal(first.opening);
    expect(second.dismissal).toBeNull();
    expect(second.opening).toBe(first.opening);

    // The delayed restore runs after the overlay host removed the card.
    expect(
      canRestoreFocus({
        requested: first.opening,
        current: first.opening,
        routeActive: true,
        tokenCurrent: true,
        originTag: 42,
      }),
    ).toBe(true);

    // A reopened picker is a new record: the old restore must not steal it.
    const reopened = beginOpening(token, 42);
    expect(reopened.id).toBeGreaterThan(opening.id);
    expect(reopened).not.toBe(opening);
    expect(
      canRestoreFocus({
        requested: first.opening,
        current: reopened,
        routeActive: true,
        tokenCurrent: true,
        originTag: 42,
      }),
    ).toBe(false);
  });

  test("a stale dismissal never restores focus or chooser focus", () => {
    const opening = requestDismissal(beginOpening(token, 42)).opening;
    const live = {
      requested: opening,
      current: opening,
      routeActive: true,
      tokenCurrent: true,
      originTag: 42,
    };
    // Left the route, lost the generation/owner, origin unmounted or replaced.
    expect(canRestoreFocus({ ...live, routeActive: false })).toBe(false);
    expect(canRestoreFocus({ ...live, tokenCurrent: false })).toBe(false);
    expect(canRestoreFocus({ ...live, originTag: null })).toBe(false);
    expect(canRestoreFocus({ ...live, originTag: 43 })).toBe(false);
    expect(canRestoreFocus({ ...live, current: null })).toBe(false);

    const chooser = {
      requestedChooser: 4,
      currentChooser: 4,
      mounted: true,
      picked: false,
      openingLive: true,
      rowVisible: true,
      rowTag: 7,
    };
    expect(canRestoreChooserFocus(chooser)).toBe(true);
    // Picked a row, an older chooser, a closed route, an offscreen or
    // zero-area row, an unmounted popover or a row with no native tag.
    expect(canRestoreChooserFocus({ ...chooser, picked: true })).toBe(false);
    expect(canRestoreChooserFocus({ ...chooser, currentChooser: 5 })).toBe(false);
    expect(canRestoreChooserFocus({ ...chooser, openingLive: false })).toBe(false);
    expect(canRestoreChooserFocus({ ...chooser, rowVisible: false })).toBe(false);
    expect(canRestoreChooserFocus({ ...chooser, mounted: false })).toBe(false);
    expect(canRestoreChooserFocus({ ...chooser, rowTag: null })).toBe(false);
  });

  test("a held callback acts for its own opening and keeps its failure feedback", () => {
    let current: PopoverOpening | null = beginOpening(token, 7);
    const a = current;
    // H1: the live holder closes its own opening and may dispatch.
    const toggleA = makeToggle(() => current, a);
    const pickA = makeDispatchGate(() => current, a);
    expect(toggleA()).toEqual({ close: a, open: false });
    expect(pickA()).toBe(true);

    // H2: without retirement the chooser predicate is live.
    let routeActive = true;
    let tokenNow = token;
    const liveA = makeOpeningLive({
      getCurrent: () => current,
      held: a,
      isRouteActive: () => routeActive,
      captureToken: () => tokenNow,
    });
    expect(liveA()).toBe(true);

    // H3: the person closes A; its failure completion still reports to A,
    // but it may no longer close or restore focus.
    current = requestDismissal(a).opening;
    expect(isSameOpening(current, a)).toBe(true);
    expect(isLiveOpening(current, a)).toBe(false);
    expect(
      canRestoreChooserFocus({
        requestedChooser: 1,
        currentChooser: 1,
        mounted: true,
        picked: false,
        openingLive: liveA(),
        rowVisible: true,
        rowTag: 7,
      }),
    ).toBe(false);
  });

  test("a held callback never acts on a newer opening", () => {
    let current: PopoverOpening | null = null;
    let routeActive = true;
    let tokenNow = token;
    const getCurrent = () => current;
    const captureToken = () => tokenNow;

    // H1: A is dismissed and B begins. A's held toggle neither closes nor
    // opens, its pick is refused, and no new opening may begin over B.
    const a = beginOpening(token, 7);
    current = a;
    const toggleA = makeToggle(getCurrent, a);
    const pickA = makeDispatchGate(getCurrent, a);
    current = requestDismissal(a).opening;
    const b = beginOpening(token, 7);
    current = b;
    expect(toggleA()).toEqual({ close: null, open: false });
    expect(pickA()).toBe(false);
    expect(mayBeginOpening(b)).toBe(false);
    // The held "closed" toggle (made while no card was open) cannot begin C.
    expect(makeToggle(getCurrent, null)()).toEqual({ close: null, open: false });

    // H2: a blur retires the opening and bumps the generation; refocus makes
    // the route true again, but the held predicate stays false.
    current = beginOpening(token, 7);
    const c = current;
    const liveC = makeOpeningLive({
      getCurrent,
      held: c,
      isRouteActive: () => routeActive,
      captureToken,
    });
    expect(liveC()).toBe(true);
    current = retire(c);
    tokenNow = { ...token, gen: token.gen + 1 };
    expect(routeActive).toBe(true);
    expect(liveC()).toBe(false);
    expect(
      canRestoreChooserFocus({
        requestedChooser: 1,
        currentChooser: 1,
        mounted: true,
        picked: false,
        openingLive: liveC(),
        rowVisible: true,
        rowTag: 7,
      }),
    ).toBe(false);

    // An owner change keeps the record but breaks the captured token.
    tokenNow = token;
    current = beginOpening(token, 7);
    const d = current;
    const liveD = makeOpeningLive({
      getCurrent,
      held: d,
      isRouteActive: () => routeActive,
      captureToken,
    });
    expect(liveD()).toBe(true);
    tokenNow = { ...token, owner: "attempt-2" };
    expect(liveD()).toBe(false);

    // A newer opening replaces the record.
    tokenNow = token;
    current = beginOpening(token, 7);
    const e = current;
    const liveE = makeOpeningLive({
      getCurrent,
      held: e,
      isRouteActive: () => routeActive,
      captureToken,
    });
    expect(liveE()).toBe(true);
    current = beginOpening(token, 7);
    expect(liveE()).toBe(false);

    // H3: once B begins, A's held failure is neither shown nor closed.
    current = beginOpening(token, 7);
    const f = current;
    current = requestDismissal(f).opening;
    expect(isSameOpening(current, f)).toBe(true);
    current = beginOpening(token, 7);
    expect(isSameOpening(current, f)).toBe(false);
    expect(isLiveOpening(current, f)).toBe(false);
  });

  test("R1-R6: only the exact live held opening is retired", () => {
    const a = beginOpening(token, 7);
    const b = beginOpening(token, 7);

    // R1: the held record itself is retired in place, keeping its identity
    // for feedback while losing authority to act or focus.
    const retiredA = retireHeldOpening(a, a);
    expect(retiredA).not.toBeNull();
    expect(retiredA).not.toBe(a);
    expect(retiredA?.id).toBe(a.id);
    expect(retiredA?.dismissed).toBe(true);
    expect(retiredA?.token).toEqual(a.token);
    expect(retiredA?.originTag).toBe(a.originTag);
    if (retiredA === null) return;
    expect(isSameOpening(retiredA, a)).toBe(true);
    expect(isLiveOpening(retiredA, a)).toBe(false);
    expect(mayBeginOpening(retiredA)).toBe(true);

    // R2: a newer opening is current; the older held record is untouched.
    expect(retireHeldOpening(b, a)).toBeNull();
    expect(isLiveOpening(b, b)).toBe(true);

    // R3: an already retired or dismissed record is not retired again.
    expect(retireHeldOpening(retiredA, retiredA)).toBeNull();
    expect(retireHeldOpening(requestDismissal(a).opening, a)).toBeNull();

    // R4: a person's dismissal is never re-labelled as a retirement.
    const dismissal = requestDismissal(b);
    expect(retireHeldOpening(dismissal.opening, dismissal.opening)).toBeNull();
    expect(dismissal.opening.dismissed).toBe(true);

    // R5: nothing is held.
    expect(retireHeldOpening(a, null)).toBeNull();

    // R6: the record was cleared (connection lost) while a render still held it.
    expect(retireHeldOpening(null, a)).toBeNull();
  });
});
