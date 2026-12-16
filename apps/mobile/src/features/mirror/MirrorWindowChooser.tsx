/**
 * The stage's window chooser: the list a pending window request draws over the
 * picture. The Mac sends one frozen flat list, so there is nothing to page,
 * refresh or poll: a search field and one app filter narrow it, a count line
 * says how much is shown, and a fixed title row keeps Cancel reachable while
 * the list scrolls under it.
 *
 * It depends only on the pending request, never on the Display card's
 * reachability, so the keyboard a search opens cannot unmount it.
 */

import { msg, part, plural, useGT, useMessages } from "gt-react-native";
import { useEffect, useState } from "react";
import { ActivityIndicator, Pressable, ScrollView, View } from "react-native";

import { AppText, AppTextInput } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";
import {
  windowAppFilters,
  windowChooserColumns,
  windowChooserRows,
  windowCountLine,
  visibleWindowRows,
  WINDOW_CHOOSER_GAP,
  WINDOW_CHOOSER_STACK_FONT_SCALE,
  type WindowAppFilter,
} from "./mirrorWindowFilter.ts";
import type { WindowListState } from "./mirrorOffers.ts";

/** How long a list may take before one line names the usual Mac cause. */
const SLOW_LIST_HINT_MS = 8_000;

const HORIZONTAL_PAD = 16;

function rowLabel(choice: WindowChoice, title: string): string {
  const detail = choice.detail?.trim() ? `, ${choice.detail.trim()}` : "";
  const app = choice.app.trim();
  return title === app ? `${app}${detail}` : `${app}, ${title}${detail}`;
}

export function MirrorWindowChooser(props: {
  /** The one window-list state the stage already resolves. */
  readonly state: WindowListState;
  /** The fixed title row's line: the wait, a refusal, an error or the list. */
  readonly label: string;
  readonly choosing: boolean;
  /** Ready windows, or null while the Mac prepares them. */
  readonly choices: readonly WindowChoice[] | null;
  readonly disconnecting: boolean;
  /** What the stage reserves: the safe edges and the capsule band below. */
  readonly padding: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly width: number;
  readonly fontScale: number;
  readonly onChoose: (choiceId: string) => void;
  readonly onCancel: () => void;
  /** One manual retry: Refresh while a list shows, Try again at a dead end. */
  readonly onRestart: () => void;
  readonly restarting: boolean;
}) {
  const gt = useGT();
  const resolve = useMessages();
  const [query, setQuery] = useState("");
  const [app, setApp] = useState<string | null>(null);
  const [slowHint, setSlowHint] = useState(false);

  const pending = props.state === "pending" && !props.choosing;
  // A wait over 8 s is usually the Mac's screen-recording permission, which
  // sends nothing: one line names it, and a list that arrives drops it.
  useEffect(() => {
    if (!pending) return;
    const timer = setTimeout(() => setSlowHint(true), SLOW_LIST_HINT_MS);
    return () => clearTimeout(timer);
  }, [pending]);
  if (!pending && slowHint) setSlowHint(false);

  const choices = props.choices ?? [];
  const filters = windowAppFilters(choices);
  // A list that no longer holds the filtered app drops the filter: never a
  // blank list that hides every window. While a retry has no list yet, keep
  // the search and filter so the refreshed list comes back as it was.
  if (props.state === "choices" && app !== null && !filters.some((filter) => filter.app === app)) {
    setApp(null);
  }
  const rows = windowChooserRows(choices);
  const shown = visibleWindowRows(rows, { query, app });
  const listWidth = Math.max(
    0,
    props.width - props.padding.left - props.padding.right - HORIZONTAL_PAD * 2,
  );
  const columns = windowChooserColumns({ width: listWidth, fontScale: props.fontScale });
  const stacked = props.fontScale >= WINDOW_CHOOSER_STACK_FONT_SCALE;
  // Whole points: a rounded-up row would push the last column onto its own line.
  const rowWidth = Math.floor((listWidth - WINDOW_CHOOSER_GAP * (columns - 1)) / columns);
  const listable = props.state === "choices" && !props.choosing;
  const needle = query.trim();
  const count =
    choices.length === 0 ? null : windowCountLine({ total: choices.length, shown: shown.length });

  const countText = (() => {
    if (count === null) return null;
    switch (count.kind) {
      case "total":
        return resolve(
          msg`${plural(
            { count: count.count },
            {
              one: part`${{ count: count.count }} window`,
              other: part`${{ count: count.count }} windows`,
            },
          )}`,
        );
      case "narrowed":
        return resolve(
          msg`${{ shown: count.shown }} of ${plural(
            { count: count.total },
            {
              one: part`${{ count: count.total }} window`,
              other: part`${{ count: count.total }} windows`,
            },
          )}`,
        );
      case "capped":
        return resolve(
          msg`First ${plural(
            { count: count.count },
            {
              one: part`${{ count: count.count }} window`,
              other: part`${{ count: count.count }} windows`,
            },
          )}`,
        );
    }
  })();

  const filterChip = (filter: WindowAppFilter | null) => {
    const selected = app === (filter?.app ?? null);
    const name = filter === null ? gt`All` : filter.app;
    const chipCount = filter === null ? choices.length : filter.count;
    return (
      <Pressable
        key={filter?.app ?? "all"}
        accessibilityRole="button"
        accessibilityLabel={`${name}, ${chipCount}`}
        accessibilityState={{ selected }}
        onPress={() => setApp(selected ? null : (filter?.app ?? null))}
        className={
          selected
            ? "min-h-9 flex-row items-center justify-center rounded-full bg-primary px-3 py-1.5"
            : "min-h-9 flex-row items-center justify-center rounded-full bg-secondary px-3 py-1.5"
        }
      >
        <AppText
          className={
            selected
              ? "text-sm font-t3-medium text-primary-foreground"
              : "text-sm font-t3-medium text-secondary-foreground"
          }
        >
          {name} ({chipCount})
        </AppText>
      </Pressable>
    );
  };

  return (
    <View
      className="absolute inset-0 bg-black"
      style={{
        paddingTop: props.padding.top,
        paddingLeft: props.padding.left,
        paddingRight: props.padding.right,
      }}
    >
      <View className="flex-row items-center gap-3 px-4 pb-2">
        <AppText
          accessibilityRole="header"
          accessibilityLiveRegion="polite"
          className="flex-1 text-lg font-t3-medium text-white"
        >
          {props.label}
        </AppText>
        {props.state === "choices" || props.restarting ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={resolve(msg("Refresh"))}
            disabled={props.restarting}
            className="min-h-[48px] items-center justify-center rounded-full bg-secondary px-4"
            onPress={props.onRestart}
          >
            <AppText className="text-base font-t3-medium text-secondary-foreground">
              {resolve(msg("Refresh"))}
            </AppText>
          </Pressable>
        ) : props.state === "failed" || props.state === "empty" || props.state === "closed" ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={resolve(msg("Try again"))}
            className="min-h-[48px] items-center justify-center rounded-full bg-secondary px-4"
            onPress={props.onRestart}
          >
            <AppText className="text-base font-t3-medium text-secondary-foreground">
              {resolve(msg("Try again"))}
            </AppText>
          </Pressable>
        ) : null}
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={resolve(msg("Cancel"))}
          disabled={props.disconnecting}
          onPress={props.onCancel}
          className="min-h-[48px] min-w-[48px] items-center justify-center rounded-full bg-secondary px-4"
        >
          <AppText className="text-base font-t3-medium text-secondary-foreground">
            {resolve(msg("Cancel"))}
          </AppText>
        </Pressable>
      </View>
      <ScrollView
        className="flex-1"
        contentContainerStyle={{
          paddingHorizontal: HORIZONTAL_PAD,
          paddingBottom: props.padding.bottom,
          gap: 12,
        }}
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="interactive"
      >
        {choices.length > 0 ? (
          <View className="flex-row items-center gap-2">
            <AppTextInput
              accessibilityLabel={gt`Search windows`}
              autoCapitalize="none"
              autoCorrect={false}
              className="min-h-11 flex-1 rounded-xl px-3.5"
              onChangeText={setQuery}
              placeholder={gt`Search windows`}
              returnKeyType="search"
              value={query}
            />
            {query !== "" ? (
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Clear search`}
                hitSlop={8}
                onPress={() => setQuery("")}
              >
                <SymbolView
                  name="xmark.circle.fill"
                  size={18}
                  tintColorClassName="accent-foreground-muted"
                />
              </Pressable>
            ) : null}
          </View>
        ) : null}
        {filters.length >= 2 ? (
          <ScrollView horizontal showsHorizontalScrollIndicator={false}>
            <View className="flex-row gap-2">
              {filterChip(null)}
              {filters.map((filter) => filterChip(filter))}
            </View>
          </ScrollView>
        ) : null}
        {countText !== null ? (
          <AppText accessibilityLiveRegion="polite" className="px-1 text-sm text-white/70">
            {countText}
          </AppText>
        ) : null}
        {listable ? (
          shown.length > 0 ? (
            <View className="flex-row flex-wrap" style={{ gap: WINDOW_CHOOSER_GAP }}>
              {shown.map((row) => (
                <Pressable
                  key={row.choice.id}
                  accessibilityRole="button"
                  accessibilityLabel={rowLabel(row.choice, row.title)}
                  disabled={props.disconnecting}
                  onPress={() => props.onChoose(row.choice.id)}
                  style={{ width: rowWidth, minHeight: 48 }}
                  className={
                    stacked
                      ? "gap-2 rounded-2xl bg-secondary px-3 py-3 active:opacity-70"
                      : "flex-row items-center gap-3 rounded-2xl bg-secondary px-3 py-2.5 active:opacity-70"
                  }
                >
                  <View className="size-10 items-center justify-center rounded-xl bg-foreground/10">
                    <SymbolView
                      name="macwindow"
                      size={22}
                      tintColorClassName="accent-secondary-foreground"
                    />
                  </View>
                  <View className={stacked ? "gap-0.5" : "flex-1 gap-0.5"}>
                    <AppText
                      numberOfLines={stacked ? 3 : 2}
                      className="text-base font-t3-medium text-secondary-foreground"
                    >
                      {row.title}
                    </AppText>
                    {row.subtitle !== null ? (
                      <AppText numberOfLines={1} className="text-sm text-foreground-muted">
                        {row.subtitle}
                      </AppText>
                    ) : null}
                  </View>
                </Pressable>
              ))}
            </View>
          ) : needle !== "" ? (
            <View className="flex-row flex-wrap items-center gap-3 px-1 py-3">
              <AppText className="text-sm text-white/70">
                {gt`No windows match “${{ query: needle }}”`}
              </AppText>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Clear`}
                className="min-h-[44px] items-center justify-center rounded-full bg-secondary px-4"
                onPress={() => setQuery("")}
              >
                <AppText className="text-sm font-t3-medium text-secondary-foreground">
                  {gt`Clear`}
                </AppText>
              </Pressable>
            </View>
          ) : null
        ) : null}
        {props.choosing || props.state === "pending" ? (
          <ActivityIndicator color="white" style={{ marginTop: 16 }} />
        ) : null}
        {slowHint ? (
          <AppText className="px-1 text-center text-sm text-white/70">
            {gt`Check that AppShare may record the screen on your Mac.`}
          </AppText>
        ) : null}
      </ScrollView>
    </View>
  );
}
