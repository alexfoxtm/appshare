/**
 * The window list on the overflow menu's Window page: the current window, the
 * Mac's siblings, a ready offer's choices, the Mac's own picker and the pager.
 * A pick is validated again at delivery (offer, catalog epoch, live menu).
 */

import { useGT } from "gt-react-native";
import { useEffect, useRef, useState } from "react";
import { ActivityIndicator, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { MirrorMenuRow } from "./MirrorChromeSurface";
import type { Sources, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import {
  flattenOfferPages,
  isOfferActionable,
  type WindowOfferPage,
  type WindowOfferRow,
} from "./mirrorOffers.ts";

export function MirrorWindowList(props: {
  readonly sources: Sources;
  /** The window shared now, named; null when the share is a screen. */
  readonly currentWindowLabel: string | null;
  /** The live window offer from the session, when the Mac published one. */
  readonly liveOffer?: WindowOffer;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  /** The Mac offers its own window picker (a device-picker-only catalog). */
  readonly canRequestWindow: boolean;
  /** The window catalog epoch; a pick must still see the same one. */
  readonly windowEpoch: number;
  readonly getWindowEpoch: () => number;
  /** Whether the menu opening that drew this list is still live. */
  readonly isLive: () => boolean;
  readonly onRequestWindow: () => void;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (opts: { offerId: string; choiceId: string }) => void;
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
}) {
  const gt = useGT();
  const liveOfferId = props.liveOffer?.offerId;
  /**
   * Pager state, tagged with the offer it belongs to: a new offer retires the
   * superseded pages, the failed page and the stale-pick notice during render
   * (no effect round trip).
   */
  const [pager, setPager] = useState<{
    readonly offerId: string | undefined;
    readonly pages: WindowOfferPage[];
    readonly failed: boolean;
    readonly notice: string | null;
  }>({ offerId: liveOfferId, pages: [], failed: false, notice: null });
  if (pager.offerId !== liveOfferId) {
    setPager({ offerId: liveOfferId, pages: [], failed: false, notice: null });
  }
  const [loadingMore, setLoadingMore] = useState(false);
  /** The newest live offer; a pick validates against this, not its render. */
  const liveOfferRef = useRef(props.liveOffer);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a detached row's late callback must read the newest offer, not the one it rendered with
  useEffect(() => {
    liveOfferRef.current = props.liveOffer;
  });

  const liveRows: WindowOfferRow[] = (props.liveOffer?.choices ?? []).map((choice) => ({
    offerId: props.liveOffer!.offerId,
    phase: props.liveOffer!.phase,
    choice,
  }));
  const extraRows = flattenOfferPages(pager.pages);
  const pageCount = props.liveOffer?.pageCount ?? 0;
  const loadedPages = 1 + pager.pages.length;

  const loadMore = (retry = false) => {
    if (loadingMore || (pager.failed && !retry) || loadedPages >= pageCount || !props.isLive())
      return;
    setLoadingMore(true);
    setPager((prev) => ({ ...prev, failed: false }));
    void props.requestWindowChoices({ page: loadedPages }).then(
      (offer) => {
        if (!props.isLive()) return;
        setPager((prev) => ({
          ...prev,
          pages: [
            ...prev.pages,
            { offerId: offer.offerId, phase: offer.phase, choices: offer.choices },
          ],
        }));
        setLoadingMore(false);
      },
      () => {
        if (!props.isLive()) return;
        setLoadingMore(false);
        setPager((prev) => ({ ...prev, failed: true }));
      },
    );
  };

  const pick = (row: WindowOfferRow, fromLivePage: boolean) => {
    const live = liveOfferRef.current;
    if (
      !isOfferActionable(row.phase) ||
      (fromLivePage && live?.offerId !== row.offerId) ||
      props.windowEpoch !== props.getWindowEpoch() ||
      !props.isLive()
    ) {
      setPager((prev) => ({ ...prev, notice: gt`The window list changed. Pick again.` }));
      return;
    }
    setPager((prev) => ({ ...prev, notice: null }));
    props.onShareWindowChoice({ offerId: row.offerId, choiceId: row.choice.id });
  };

  const row = (offerRow: WindowOfferRow, fromLivePage: boolean) => {
    const actionable = isOfferActionable(offerRow.phase);
    return (
      <MirrorMenuRow
        key={`${offerRow.offerId}:${offerRow.choice.id}`}
        icon="macwindow"
        title={offerRow.choice.title}
        value={[offerRow.choice.app, offerRow.choice.detail].filter(Boolean).join(" · ")}
        label={
          actionable
            ? gt`Share ${{ app: offerRow.choice.app }}, ${{ title: offerRow.choice.title }}`
            : gt`${{ app: offerRow.choice.app }}, ${{ title: offerRow.choice.title }} (not ready)`
        }
        disabled={props.disabled || !actionable}
        onPress={() => pick(offerRow, fromLivePage)}
      />
    );
  };

  const hasRows = liveRows.length > 0 || extraRows.length > 0;
  const hasActionable = [...liveRows, ...extraRows].some((offerRow) =>
    isOfferActionable(offerRow.phase),
  );

  return (
    <View className="py-1">
      {props.currentWindowLabel !== null ? (
        <View
          accessible
          accessibilityRole="text"
          accessibilityLabel={props.currentWindowLabel}
          className="min-h-[48px] justify-center px-4"
        >
          <AppText numberOfLines={1} className="text-[15px] font-t3-medium text-foreground">
            {props.currentWindowLabel}
          </AppText>
          <AppText className="text-xs text-foreground-muted">{gt`Sharing now`}</AppText>
        </View>
      ) : null}
      {props.sources.siblings.map((sibling) => (
        <MirrorMenuRow
          key={`sibling-${sibling.windowId}`}
          icon="macwindow"
          title={`${sibling.app}: ${sibling.title}`}
          label={gt`Share ${{ app: sibling.app }}, ${{ title: sibling.title }}`}
          disabled={props.disabled}
          onPress={() => props.onShareWindowId(sibling.windowId)}
        />
      ))}
      {props.canRequestWindow ? (
        <MirrorMenuRow
          icon="macwindow"
          title={gt`Choose a window`}
          disabled={props.disabled}
          onPress={props.onRequestWindow}
        />
      ) : null}
      {pager.notice !== null ? (
        <AppText className="px-4 py-1 text-xs text-foreground-muted">{pager.notice}</AppText>
      ) : null}
      {liveRows.map((offerRow) => row(offerRow, true))}
      {extraRows.map((offerRow) => row(offerRow, false))}
      {props.liveOffer === undefined ||
      props.liveOffer.phase === "pending" ||
      props.liveOffer.phase === "available" ? (
        <View
          accessible
          accessibilityRole="progressbar"
          accessibilityLabel={gt`Loading windows`}
          className="min-h-[48px] flex-row items-center gap-2 px-4"
        >
          <ActivityIndicator />
          <AppText className="text-sm text-foreground-muted">{gt`Loading windows…`}</AppText>
        </View>
      ) : props.liveOffer.phase === "denied" ? (
        <AppText className="px-4 py-2 text-sm text-foreground-muted">
          {gt`The Mac did not allow window sharing.`}
        </AppText>
      ) : !hasRows ? (
        <AppText className="px-4 py-2 text-sm text-foreground-muted">
          {gt`No windows are available.`}
        </AppText>
      ) : null}
      {hasRows && !hasActionable && !loadingMore ? (
        <AppText className="px-4 py-1 text-xs text-foreground-muted">
          {gt`The Mac has not made these windows ready to share yet.`}
        </AppText>
      ) : null}
      {pager.failed ? (
        <View className="gap-1 px-4 py-2">
          <AppText className="text-sm text-foreground-muted">
            {gt`Couldn’t load the window list.`}
          </AppText>
          <MirrorMenuRow
            icon="arrow.clockwise"
            title={gt`Retry`}
            label={gt`Retry loading windows`}
            onPress={() => loadMore(true)}
          />
        </View>
      ) : loadedPages < pageCount ? (
        <MirrorMenuRow
          icon="arrow.down"
          title={gt`Load more`}
          label={gt`Load more windows`}
          disabled={loadingMore}
          onPress={loadMore}
        />
      ) : null}
    </View>
  );
}
