/**
 * Display popover dismissal: one opening, one dismissal, one focus restore.
 *
 * Every way out of the popover (its head close, the scrim tap, Android back
 * and the assistive escape gesture) funnels through the same opening record.
 * The record is created when the card opens and captures, at that moment, the
 * connection ownership and the native Display button. An opening is consumed
 * by its first dismissal; a second event from the same opening (escape and
 * back in one tick, or both native sheet callbacks) is a no-op. A callback
 * that arrives after a newer opening has started carries the older record and
 * is refused, so it can neither dismiss nor focus the newer card.
 *
 * Focus restoration is a separate, delayed decision: it may only land while
 * that same opening object is still current, the route is live, the
 * connection still has the owner and generation captured at open, and the
 * originating button still resolves to the same native tag. A dismissal that
 * races navigation, ownership or a reopen therefore closes the card but
 * leaves focus where the system put it.
 *
 * The window chooser is a nested native sheet with its own close, so it has
 * its own instance record: focus returns to the "Share a window…" row only on
 * an ordinary dismissal of the current chooser, once, while the row is still
 * mounted, visible with a positive area and reachable.
 */

/** Ownership captured when the card opens. */
export interface DismissalToken {
  readonly macId: string;
  readonly gen: number;
  readonly owner: string | undefined;
}

/** One mount of the popover, from open to close. */
export interface PopoverOpening {
  /** Unique across the app run: a closed opening is never reissued. */
  readonly id: number;
  readonly dismissed: boolean;
  /** Connection ownership captured at open, not at close. */
  readonly token: DismissalToken;
  /** Native tag of the Display button at open; null when it was not mounted. */
  readonly originTag: number | null;
}

let nextOpeningId = 0;

/**
 * Starts a new opening. Identity is what fences older restores: the id only
 * labels the record, and the counter never resets after a connection loss.
 */
export function beginOpening(token: DismissalToken, originTag: number | null): PopoverOpening {
  nextOpeningId += 1;
  return { id: nextOpeningId, dismissed: false, token, originTag };
}

/** Same connection owner and generation, for the token captured at open. */
export function sameToken(a: DismissalToken, b: DismissalToken): boolean {
  return a.macId === b.macId && a.gen === b.gen && a.owner === b.owner;
}

/**
 * Authority to act on, close or restore focus for this exact live record.
 * A dismissed copy keeps its id but loses identity: it is no longer live.
 */
export function isLiveOpening(
  current: PopoverOpening | null,
  held: PopoverOpening | null,
): boolean {
  return held !== null && current === held && !held.dismissed;
}

/** Authority to start a new opening: nothing is live right now. */
export function mayBeginOpening(current: PopoverOpening | null): boolean {
  return current === null || current.dismissed;
}

/**
 * Feedback for this opening's own action: same opening, live or already
 * closed, and no newer opening has begun. A dismissed copy keeps the id, so
 * its failure notice still lands; a newer opening has a new id, so it does not.
 */
export function isSameOpening(
  current: PopoverOpening | null,
  held: PopoverOpening | null,
): boolean {
  return held !== null && current !== null && current.id === held.id;
}

/**
 * Marks an opening dismissed without a focus restore. Used when the opening
 * loses authority (route blur, AppState loss, owner change) rather than being
 * dismissed by the person: the id stays for feedback, nothing pulls focus.
 */
export function retire(opening: PopoverOpening): PopoverOpening {
  return opening.dismissed ? opening : { ...opening, dismissed: true };
}

/**
 * Retires exactly the opening a render can no longer draw: only when `held`
 * is the identical live record. A newer opening, an already dismissed or
 * retired one, or null returns null. This is a retirement, not a person's
 * dismissal: the id stays for feedback, and nothing restores focus.
 */
export function retireHeldOpening(
  current: PopoverOpening | null,
  held: PopoverOpening | null,
): PopoverOpening | null {
  if (held === null || !isLiveOpening(current, held)) return null;
  return retire(held);
}

/** What the Display toggle should do for the opening this render belongs to. */
export interface ToggleDecision {
  /** The opening to close, when this render's opening is still live. */
  readonly close: PopoverOpening | null;
  /** Start a new opening: only when this render had none and none is live. */
  readonly open: boolean;
}

/**
 * Binds the Display toggle to the opening captured at render. A held open
 * toggle closes only its own live record; a held closed toggle may begin only
 * while nothing is live. The Stage performs the returned decision.
 */
export function makeToggle(
  getCurrent: () => PopoverOpening | null,
  held: PopoverOpening | null,
): () => ToggleDecision {
  return () => {
    const current = getCurrent();
    if (held !== null) {
      return isLiveOpening(current, held)
        ? { close: held, open: false }
        : { close: null, open: false };
    }
    return mayBeginOpening(current) ? { close: null, open: true } : { close: null, open: false };
  };
}

/**
 * Whether an action rendered under `held` may still dispatch. Reads the
 * current record at delivery, so a held callback from an older opening is
 * refused even after a reopen.
 */
export function makeDispatchGate(
  getCurrent: () => PopoverOpening | null,
  held: PopoverOpening | null,
): () => boolean {
  return () => isLiveOpening(getCurrent(), held);
}

export interface OpeningLiveCheck {
  readonly getCurrent: () => PopoverOpening | null;
  readonly held: PopoverOpening | null;
  readonly isRouteActive: () => boolean;
  readonly captureToken: () => DismissalToken;
}

/**
 * The chooser's delivery-time check: the opening is still live, the route is
 * front, and the connection still has the owner and generation captured at
 * open. A blur and refocus makes the route true again, but retirement makes
 * the opening false; an owner change keeps the opening but breaks the token.
 */
export function makeOpeningLive(check: OpeningLiveCheck): () => boolean {
  return () => {
    const held = check.held;
    return (
      held !== null &&
      isLiveOpening(check.getCurrent(), held) &&
      check.isRouteActive() &&
      sameToken(check.captureToken(), held.token)
    );
  };
}

export interface DismissalResult {
  readonly opening: PopoverOpening;
  /** The dismissed record, or null when this opening was already dismissed. */
  readonly dismissal: PopoverOpening | null;
}

/** Consumes at most one dismissal per opening. */
export function requestDismissal(opening: PopoverOpening): DismissalResult {
  if (opening.dismissed) return { opening, dismissal: null };
  const dismissed = { ...opening, dismissed: true };
  return { opening: dismissed, dismissal: dismissed };
}

export interface FocusRestoreCheck {
  /** The opening whose dismissal requested the restore. */
  readonly requested: PopoverOpening;
  /** The opening mounted now, or null after a teardown. */
  readonly current: PopoverOpening | null;
  readonly routeActive: boolean;
  /** The current capture token equals the one captured at open. */
  readonly tokenCurrent: boolean;
  /** Native tag of the Display button now, or null when unmounted. */
  readonly originTag: number | null;
}

/** A restore lands only on the same opening, route, owner and native origin. */
export function canRestoreFocus(check: FocusRestoreCheck): boolean {
  return (
    check.requested === check.current &&
    check.routeActive &&
    check.tokenCurrent &&
    check.originTag !== null &&
    check.originTag === check.requested.originTag
  );
}

export interface ChooserRestoreCheck {
  readonly requestedChooser: number;
  readonly currentChooser: number;
  readonly mounted: boolean;
  /** A row pick is not a dismissal: it must not pull focus back. */
  readonly picked: boolean;
  /** The opening that owns this chooser is still live (route, owner, generation). */
  readonly openingLive: boolean;
  /** The row is inside the scroll viewport with a positive area. */
  readonly rowVisible: boolean;
  readonly rowTag: number | null;
}

/** Chooser focus returns only on an ordinary dismissal of the current sheet. */
export function canRestoreChooserFocus(check: ChooserRestoreCheck): boolean {
  return (
    check.mounted &&
    !check.picked &&
    check.requestedChooser === check.currentChooser &&
    check.openingLive &&
    check.rowVisible &&
    check.rowTag !== null
  );
}
