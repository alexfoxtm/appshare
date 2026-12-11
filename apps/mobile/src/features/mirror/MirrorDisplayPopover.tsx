/**
 * The display popover: an anchored card in the in-window `OverlayPortal`.
 *
 * Sections in order: Screens (one card per display), Window (current, then
 * siblings, then "Share a window…" with a Sheet pager), Spaces (only from a
 * native capability, ownership and a valid current host offer), and the
 * iOS-only "Split at fold" toggle while the crease reports no angle. The
 * contract forbids resizing the Mac from the viewer. The window list keeps
 * window focus (no RN Modal), so the keyboard stays up while choosing.
 *
 * Round 2: chooser rows each carry their own offer (choice ids are
 * offer-scoped), rows act only on `ready` offers, and the card answers the
 * assistive escape gesture. The selected ring uses the theme token.
 */

import { useEffect, useMemo, useState } from "react";
import {
  ActivityIndicator,
  Platform,
  Pressable,
  ScrollView,
  View,
  type ViewStyle,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { MOBILE_SHAPE } from "../../lib/designTokens";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { ListToggleRow } from "../../components/ui/ListToggleRow";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import { RowPressable } from "../../components/ui/RowPressable";
import { Sheet } from "../../components/ui/Sheet";
import type {
  Sources,
  Spaces,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  flattenOfferPages,
  isOfferActionable,
  type WindowOfferPage,
} from "./mirrorOffers.ts";
import { MirrorSpacesRow } from "./MirrorSpacesRow";
import type { MirrorSpaceAdmission, MirrorSpaceRequest } from "./mirrorSpaces.ts";

export function MirrorDisplayPopover(props: {
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly currentDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  readonly showSplitToggle: boolean;
  readonly splitAtFold: boolean;
  readonly onSplitChange: (value: boolean) => void;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  /**
   * The live window offer from the session. Rows whose offerId matches are
   * re-gated to its phase, and a new offerId refetches page 0 — a page that
   * arrived `pending` must not stay disabled after the Mac makes it `ready`,
   * and a superseded `ready` row must not stay tappable.
   */
  readonly liveOffer?: WindowOffer;
  /**
   * The host's Spaces offer for the shown display and the native capability
   * to select one. Both are optional: an older native build sends neither,
   * and the row then stays absent rather than disabled or guessed.
   */
  readonly spaces?: Spaces;
  readonly canSelectSpaces?: boolean;
  /** Opaque native ownership identity; never the control grant itself. */
  readonly spacesOwnership?: string;
  /** Owner-bound handoff for a captured selection; no input is sent here. */
  readonly onSelectSpace?: (
    request: MirrorSpaceRequest,
  ) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
  readonly onShareScreen: (displayId: string) => void;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (opts: { offerId: string; choiceId: string }) => void;
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
  readonly onClose: () => void;
}) {
  const insets = useSafeAreaInsets();
  const [chooserOpen, setChooserOpen] = useState(false);
  // The row lives inside the card's 12 pt content padding.
  const rowWidth =
    typeof props.cardStyle.width === "number" ? Math.max(0, props.cardStyle.width - 24) : 0;
  return (
    <OverlayPortal>
      <GlassSurface
        glassEffectStyle="regular"
        accessibilityRole="menu"
        accessibilityLabel="Display options"
        onAccessibilityEscape={props.onClose}
        style={[
          {
            borderRadius:
              Platform.OS === "android" ? MOBILE_SHAPE.group.android : MOBILE_SHAPE.group.ios,
            overflow: "hidden",
          },
          props.cardStyle,
        ]}
      >
        <ScrollView
          showsVerticalScrollIndicator
          contentContainerStyle={{ padding: 12, paddingBottom: Math.max(insets.bottom, 12) }}
        >
          {props.unavailableNotice ? (
            <AppText className="px-2 py-3 text-sm text-foreground-muted">
              {props.unavailableNotice}
            </AppText>
          ) : (
            <View className="gap-4">
              {props.sources.screen.offered ? (
                <View className="gap-2">
                  <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                    Screens
                  </AppText>
                  {props.sources.screen.displays.map((display) => {
                    const selected = display.id === props.currentDisplayId;
                    return (
                      <RowPressable
                        key={display.id}
                        accessibilityRole="button"
                        accessibilityLabel={`${display.name}${selected ? ", selected" : ""}`}
                        accessibilityState={{ selected }}
                        disabled={props.disabled}
                        onPress={() => props.onShareScreen(display.id)}
                        className={
                          selected
                            ? "rounded-2xl border-2 border-primary bg-secondary px-4 py-3"
                            : "rounded-2xl bg-secondary px-4 py-3"
                        }
                      >
                        <View className="flex-row items-center gap-3">
                          <SymbolView
                            name="desktopcomputer"
                            size={22}
                            tintColorClassName="accent-secondary-foreground"
                          />
                          <AppText
                            numberOfLines={1}
                            className="flex-1 text-base font-t3-medium text-secondary-foreground"
                          >
                            {display.name}
                          </AppText>
                        </View>
                      </RowPressable>
                    );
                  })}
                </View>
              ) : null}

              <View className="gap-2">
                <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                  Window
                </AppText>
                {props.currentWindowLabel ? (
                  <View className="rounded-2xl bg-secondary px-4 py-3">
                    <AppText
                      numberOfLines={1}
                      className="text-base font-t3-medium text-secondary-foreground"
                    >
                      {props.currentWindowLabel}
                    </AppText>
                  </View>
                ) : null}
                {props.sources.siblings.map((sibling) => (
                  <RowPressable
                    key={sibling.windowId}
                    accessibilityRole="button"
                    accessibilityLabel={`Share ${sibling.app}, ${sibling.title}`}
                    disabled={props.disabled}
                    onPress={() => props.onShareWindowId(sibling.windowId)}
                    className="rounded-2xl bg-secondary px-4 py-3"
                  >
                    <AppText
                      numberOfLines={1}
                      className="text-base text-secondary-foreground"
                    >{`${sibling.app} — ${sibling.title}`}</AppText>
                  </RowPressable>
                ))}
                <RowPressable
                  accessibilityRole="button"
                  accessibilityLabel="Share a window"
                  accessibilityHint="Opens the window chooser"
                  disabled={props.disabled}
                  onPress={() => setChooserOpen(true)}
                  className="items-center rounded-2xl border border-border px-4 py-3"
                >
                  <AppText className="text-base font-t3-medium text-foreground">
                    Share a window…
                  </AppText>
                </RowPressable>
              </View>

              <MirrorSpacesRow
                spaces={props.spaces}
                canSelect={props.canSelectSpaces}
                ownership={props.spacesOwnership}
                onSelect={props.onSelectSpace}
                availableWidth={rowWidth}
              />

              {props.showSplitToggle ? (
                <ListToggleRow
                  label="Split at fold"
                  description="Put the picture above the crease while the hinge reports no angle."
                  value={props.splitAtFold}
                  onValueChange={props.onSplitChange}
                />
              ) : null}
            </View>
          )}
        </ScrollView>
      </GlassSurface>
      {chooserOpen ? (
        <WindowChooserSheet
          onClose={() => setChooserOpen(false)}
          liveOffer={props.liveOffer}
          onPick={(offerId, choiceId) => {
            setChooserOpen(false);
            props.onShareWindowChoice({ offerId, choiceId });
          }}
          requestWindowChoices={props.requestWindowChoices}
        />
      ) : null}
    </OverlayPortal>
  );
}

function WindowChooserSheet(props: {
  readonly onClose: () => void;
  readonly onPick: (offerId: string, choiceId: string) => void;
  readonly liveOffer?: WindowOffer;
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
}) {
  const [pages, setPages] = useState<WindowOfferPage[]>([]);
  const [pageCount, setPageCount] = useState(0);
  const [loading, setLoading] = useState(true);
  const liveOfferId = props.liveOffer?.offerId;

  const fetchPage = (page: number, reset: boolean) => {
    setLoading(true);
    void props.requestWindowChoices({ page }).then((offer) => {
      const next: WindowOfferPage = {
        offerId: offer.offerId,
        phase: offer.phase,
        choices: offer.choices,
      };
      setPages((prev) => (reset ? [next] : [...prev, next]));
      setPageCount(offer.pageCount);
      setLoading(false);
    });
  };

  // Initial open and every later offer: page 0 of the current offer.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- pager (re)loads page 0 on open and on offer change
  useEffect(() => {
    fetchPage(0, true);
  }, [liveOfferId]);

  const loadedPages = pages.length;
  const loadMore = () => {
    if (loading || loadedPages >= pageCount) return;
    fetchPage(loadedPages, false);
  };

  const rows = useMemo(() => {
    const live = props.liveOffer;
    return flattenOfferPages(
      live === undefined
        ? pages
        : pages.map((page) =>
            page.offerId === live.offerId ? { ...page, phase: live.phase } : page,
          ),
    );
  }, [pages, props.liveOffer]);
  const hasActionable = rows.some((row) => isOfferActionable(row.phase));

  return (
    <Sheet title="Share a window" onClose={props.onClose}>
      <ScrollView contentContainerStyle={{ padding: 16, gap: 8 }}>
        {loading && rows.length === 0 ? (
          <ActivityIndicator accessibilityLabel="Loading windows" />
        ) : rows.length === 0 ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            No windows are offered right now.
          </AppText>
        ) : (
          rows.map((row) => {
            const actionable = isOfferActionable(row.phase);
            return (
              <RowPressable
                key={`${row.offerId}:${row.choice.id}`}
                accessibilityRole="button"
                accessibilityLabel={
                  actionable
                    ? `Share ${row.choice.app}, ${row.choice.title}`
                    : `${row.choice.app}, ${row.choice.title} (not ready)`
                }
                accessibilityState={{ disabled: !actionable }}
                disabled={!actionable}
                onPress={() => props.onPick(row.offerId, row.choice.id)}
                className="rounded-2xl bg-secondary px-4 py-3"
              >
                <View className="gap-0.5">
                  <AppText className="text-base font-t3-medium text-secondary-foreground">
                    {row.choice.title}
                  </AppText>
                  <AppText className="text-xs text-foreground-muted">
                    {[row.choice.app, row.choice.detail].filter(Boolean).join(" · ")}
                  </AppText>
                </View>
              </RowPressable>
            );
          })
        )}
        {!hasActionable && !loading && rows.length > 0 ? (
          <AppText className="px-2 py-1 text-xs text-foreground-muted">
            The Mac has not made these windows ready to share yet.
          </AppText>
        ) : null}
        {loadedPages < pageCount ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel="Load more windows"
            onPress={loadMore}
            className="items-center rounded-full bg-secondary px-4 py-3"
          >
            <AppText className="text-sm font-t3-medium text-secondary-foreground">
              Load more
            </AppText>
          </Pressable>
        ) : null}
      </ScrollView>
    </Sheet>
  );
}
