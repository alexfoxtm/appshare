/**
 * The display popover: an anchored card in the in-window `OverlayPortal`.
 *
 * Sections in order: Screens (one card per display), Window (current, then
 * siblings, then "Share a window…" with a Sheet pager), and the iOS-only
 * "Split at fold" toggle while the crease reports no angle. Spaces is
 * omitted on purpose — `Sources` carries no Spaces data, and the contract
 * forbids resizing the Mac from the viewer, so a captured-resolution row
 * would be a lie. The window list keeps window focus (no RN Modal), so the
 * keyboard stays up while choosing.
 */

import { useEffect, useState } from "react";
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
import { AppText } from "../ui/AppText";
import { SymbolView } from "../ui/AppSymbol";
import { GlassSurface } from "../ui/GlassSurface";
import { ListToggleRow } from "../ui/ListToggleRow";
import { OverlayPortal } from "../ui/OverlayPortal";
import { RowPressable } from "../ui/RowPressable";
import { Sheet } from "../ui/Sheet";
import type { Sources, WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";

export function MirrorDisplayPopover(props: {
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly currentDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  readonly showSplitToggle: boolean;
  readonly splitAtFold: boolean;
  readonly onSplitChange: (value: boolean) => void;
  readonly onShareScreen: (displayId: string) => void;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (offerId: string, choiceId: string) => void;
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    query?: string;
    page?: number;
  }) => Promise<{
    offerId: string;
    phase: string;
    choices: WindowChoice[];
    page: number;
    pageCount: number;
  }>;
  readonly onClose: () => void;
}) {
  const insets = useSafeAreaInsets();
  const [chooserOpen, setChooserOpen] = useState(false);
  return (
    <OverlayPortal>
      <GlassSurface
        glassEffectStyle="regular"
        accessibilityRole="menu"
        accessibilityLabel="Display options"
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
                        onPress={() => props.onShareScreen(display.id)}
                        className="rounded-2xl bg-secondary px-4 py-3"
                        style={selected ? { borderWidth: 2, borderColor: "#0a84ff" } : undefined}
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
                  onPress={() => setChooserOpen(true)}
                  className="items-center rounded-2xl border border-border px-4 py-3"
                >
                  <AppText className="text-base font-t3-medium text-foreground">
                    Share a window…
                  </AppText>
                </RowPressable>
              </View>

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
          onPick={(offerId, choiceId) => {
            setChooserOpen(false);
            props.onShareWindowChoice(offerId, choiceId);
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
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    query?: string;
    page?: number;
  }) => Promise<{
    offerId: string;
    phase: string;
    choices: WindowChoice[];
    page: number;
    pageCount: number;
  }>;
}) {
  const [offerId, setOfferId] = useState("");
  const [choices, setChoices] = useState<WindowChoice[]>([]);
  const [page, setPage] = useState(0);
  const [pageCount, setPageCount] = useState(0);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let alive = true;
    setLoading(true);
    void props.requestWindowChoices({ page: 0 }).then((offer) => {
      if (!alive) return;
      setOfferId(offer.offerId);
      setChoices(offer.choices);
      setPage(offer.page);
      setPageCount(offer.pageCount);
      setLoading(false);
    });
    return () => {
      alive = false;
    };
    // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- pager loads its first page on open
  }, []);

  const loadMore = () => {
    if (page + 1 >= pageCount) return;
    setLoading(true);
    void props.requestWindowChoices({ page: page + 1 }).then((offer) => {
      setChoices((prev) => [...prev, ...offer.choices]);
      setPage(offer.page);
      setPageCount(offer.pageCount);
      setLoading(false);
    });
  };

  return (
    <Sheet title="Share a window" onClose={props.onClose}>
      <ScrollView contentContainerStyle={{ padding: 16, gap: 8 }}>
        {loading && choices.length === 0 ? (
          <ActivityIndicator accessibilityLabel="Loading windows" />
        ) : choices.length === 0 ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            No windows are offered right now.
          </AppText>
        ) : (
          choices.map((choice) => (
            <RowPressable
              key={choice.id}
              accessibilityRole="button"
              accessibilityLabel={`Share ${choice.app}, ${choice.title}`}
              onPress={() => props.onPick(offerId, choice.id)}
              className="rounded-2xl bg-secondary px-4 py-3"
            >
              <View className="gap-0.5">
                <AppText className="text-base font-t3-medium text-secondary-foreground">
                  {choice.title}
                </AppText>
                <AppText className="text-xs text-foreground-muted">
                  {[choice.app, choice.detail].filter(Boolean).join(" · ")}
                </AppText>
              </View>
            </RowPressable>
          ))
        )}
        {page + 1 < pageCount ? (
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
