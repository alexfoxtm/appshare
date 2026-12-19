/**
 * The stage's window chooser. The Mac sends one frozen flat list, so nothing pages or polls. It
 * depends only on the pending request, never on the Display card's reachability, so the keyboard
 * a search opens cannot unmount it.
 */

import { Image } from "expo-image";
import { msg, part, plural, useGT, useMessages } from "gt-react-native";
import { useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import {
  ActivityIndicator,
  Platform,
  Pressable,
  // oxlint-disable-next-line eslint/no-restricted-imports -- this fork pruned the shared ui/RefreshControl wrapper; the chooser is a full-screen stage, not a bottom sheet, so the pull cannot fight a sheet.
  RefreshControl,
  ScrollView,
  View,
} from "react-native";

import { AppText, AppTextInput } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { Button } from "../../components/ui/Button";
import { ListSection } from "../../components/ui/ListSection";
import { RowPressable } from "../../components/ui/RowPressable";
import { cn } from "../../lib/cn";
import {
  getAppShareMirror,
  isInstalledAppsAvailable,
  windowArtworkUri,
  windowStillUri,
  type ConnectionState,
  type WindowChoice,
} from "../../../modules/appshare-mirror/src/index.ts";
import { mirrorStatusCopy } from "./mirrorCopy.ts";
import { MIRROR_CHROME_BODY, MIRROR_CHROME_TITLE } from "./mirrorChromeTokens.ts";
import { MirrorInstalledApps } from "./MirrorInstalledApps.tsx";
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
import {
  WINDOW_LIST_TIMEOUT_MS,
  windowListRecovery,
  type WindowListState,
} from "./mirrorOffers.ts";
import { useWindowArtwork, type WindowArtworkStore } from "./useWindowArtwork.ts";

const HORIZONTAL_PAD = 16;

/** One list row's text inset, matching the grouped list's leading rail. */
const LIST_INSET = 16;

const android = Platform.OS === "android";

/**
 * The chooser's color layer. Android rides the Material theme roles; the iOS
 * chooser stays the always-dark Neon chrome, whose fixed pairs live in
 * mirrorChromeTokens.ts because the light theme's foreground measures ~1:1
 * on it.
 */
const CHROME_SURFACE = android ? "bg-screen" : "bg-black";
const CHROME_TITLE = android ? "text-foreground" : undefined;
const CHROME_TITLE_STYLE = android ? undefined : { color: MIRROR_CHROME_TITLE };
const CHROME_BODY = android ? "text-foreground-muted" : undefined;
const CHROME_BODY_STYLE = android ? undefined : { color: MIRROR_CHROME_BODY };
/** A filter chip: Material's tonal card when idle, the primary fill when chosen. */
const CHIP_IDLE = android ? "border border-border bg-card" : "bg-secondary";
const CHIP_IDLE_TEXT = android ? "text-foreground" : "text-secondary-foreground";

function rowLabel(choice: WindowChoice, title: string): string {
  const detail = choice.detail?.trim() ? `, ${choice.detail.trim()}` : "";
  const app = choice.app.trim();
  return title === app ? `${app}${detail}` : `${app}, ${title}${detail}`;
}

/**
 * A row's fixed 40 pt slot: the app icon with its still drawn aspect-fit
 * over it, or the window symbol until one paints; both share the slot while
 * they decode, so it is never blank. It asks once for its own still while
 * drawn, and another row's still never touches this one.
 */
function WindowIconSlot(props: {
  readonly artwork: WindowArtworkStore;
  readonly choices: readonly WindowChoice[];
  readonly choice: WindowChoice;
  /** The live list's request, which the still ask must name; null asks nothing. */
  readonly offerId: string | null;
}) {
  const { artwork, choices, choice, offerId } = props;
  const snapshot = useSyncExternalStore(artwork.subscribe, () => {
    const held = artwork.pictures();
    return `${windowArtworkUri(held, choices, choice) ?? ""}\n${windowStillUri(held, choice) ?? ""}`;
  });
  const [iconUri, stillUri] = snapshot.split("\n");
  const icon = iconUri === "" ? undefined : iconUri;
  const still = stillUri === "" ? undefined : stillUri;
  const [paintedIconUri, setPaintedIconUri] = useState(() =>
    icon !== undefined && artwork.painted.has(icon) ? icon : undefined,
  );
  const [paintedStillUri, setPaintedStillUri] = useState(() =>
    still !== undefined && artwork.painted.has(still) ? still : undefined,
  );
  // The one still that failed, by URI: a newer picture is not it, so no reset.
  const [failedStillUri, setFailedStillUri] = useState<string | null>(null);
  const iconPainted = icon !== undefined && paintedIconUri === icon;
  const stillFailed = still !== undefined && failedStillUri === still;
  const stillPainted = still !== undefined && !stillFailed && paintedStillUri === still;
  const painted = iconPainted || stillPainted;
  // One still ask for the row this slot draws: the native side re-checks the
  // live offer and ignores a repeat, and an older build has no such call.
  const askedRef = useRef<string | null>(null);
  const choiceId = choice.id;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- asks the Mac once for the drawn row's still while the row is drawn
  useEffect(() => {
    if (offerId === null) return;
    const key = `${offerId}/${choiceId}`;
    if (askedRef.current === key) return;
    askedRef.current = key;
    void getAppShareMirror()
      .requestWindowStill?.({ offerId, choiceId })
      ?.catch(() => {});
  }, [offerId, choiceId]);
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className={
        painted
          ? "size-10 items-center justify-center"
          : "size-10 items-center justify-center rounded-xl bg-foreground/10"
      }
    >
      {painted ? null : (
        <SymbolView name="macwindow" size={22} tintColorClassName="accent-secondary-foreground" />
      )}
      {icon !== undefined ? (
        <Image
          accessibilityIgnoresInvertColors
          // Window pictures stay in memory for the live list only: the default writes to disk.
          cachePolicy="none"
          onDisplay={() => {
            artwork.painted.add(icon);
            setPaintedIconUri(icon);
          }}
          source={{ uri: icon }}
          style={{ position: "absolute", width: 40, height: 40 }}
        />
      ) : null}
      {still !== undefined && !stillFailed ? (
        <Image
          accessibilityIgnoresInvertColors
          // Window pictures stay in memory for the live list only: the default writes to disk.
          cachePolicy="none"
          contentFit="contain"
          onDisplay={() => {
            artwork.painted.add(still);
            setPaintedStillUri(still);
          }}
          onError={() => setFailedStillUri(still)}
          source={{ uri: still }}
          style={{ position: "absolute", width: 40, height: 40 }}
        />
      ) : null}
    </View>
  );
}

/**
 * One row of the native Android list: the 40 pt slot in flow, then the
 * numbered title and its muted second line. It stacks when the text grows, so
 * a 200% font keeps the whole title.
 */
function ChooserRowContent(props: {
  readonly leading: ReactNode;
  readonly title: string;
  readonly subtitle: string | null;
  readonly stacked: boolean;
}) {
  return (
    <View
      className={cn(
        "min-h-14 gap-3 py-2.5 pr-4",
        props.stacked ? "items-start" : "flex-row items-center",
      )}
      style={{ paddingLeft: LIST_INSET }}
    >
      {props.leading}
      <View className={cn("min-w-0 gap-0.5", !props.stacked && "flex-1")}>
        <AppText
          numberOfLines={props.stacked ? 3 : 2}
          className="text-base font-t3-medium text-foreground"
        >
          {props.title}
        </AppText>
        {props.subtitle !== null ? (
          <AppText numberOfLines={1} className="text-sm text-foreground-muted">
            {props.subtitle}
          </AppText>
        ) : null}
      </View>
    </View>
  );
}

export function MirrorWindowChooser(props: {
  /** The one window-list state the stage already resolves. */
  readonly state: WindowListState;
  /** The fixed title row's line: the wait, a refusal, an error or the list. */
  readonly label: string;
  /** What the return from a background has to say, e.g. that the share ended. */
  readonly note?: string | null;
  readonly choosing: boolean;
  /** Ready windows, or null while the Mac prepares them. */
  readonly choices: readonly WindowChoice[] | null;
  /** The live list's request, which its app icons must name; null once picked or gone. */
  readonly artworkOfferId: string | null;
  /** The live connection: the Mac's name and its true state, never assumed from the list. */
  readonly connection: ConnectionState | null;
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
  /**
   * Leave the window list and share the whole Mac screen. Falls back to
   * Cancel, which returns to the live Full Screen stream when the chooser
   * replaced one.
   */
  readonly onShareFullScreen?: (() => void) | undefined;
  /** One manual retry: Refresh while a list shows, Try again at a dead end. */
  readonly onRestart: () => void;
  readonly restarting: boolean;
  /** The local search owns the IME while it is focused, not the Mac. */
  readonly onSearchFocusChange: (focused: boolean) => void;
}) {
  const gt = useGT();
  const resolve = useMessages();
  const [query, setQuery] = useState("");
  const [app, setApp] = useState<string | null>(null);
  const [timedOut, setTimedOut] = useState(false);
  // The empty state's primary action opens the installed-app catalog; the
  // section owns that ask, so the chooser only raises its signal.
  const [openAppsSignal, setOpenAppsSignal] = useState(0);
  // Kept here, not in the installed section: the refresh an open starts
  // remounts that section, and the note must outlive it.
  const [openedNote, setOpenedNote] = useState<string | null>(null);
  // A pick owns the share: an open answer that lands later must not restart
  // it. The ref, not a prop, because the in-flight open holds an old render.
  const pickedRef = useRef(false);
  // A restart (Try again, Refresh) or a refused pick abandons the pick: only
  // then may the next open refresh the chooser. An accepted pick leaves the
  // chooser on its pending window with no choosing flag, and stays guarded.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirrors the pick's live owner into the ref the in-flight open reads
  useEffect(() => {
    if (props.restarting || (props.state === "choices" && !props.choosing))
      pickedRef.current = false;
  }, [props.restarting, props.state, props.choosing]);
  // The window this chooser is opening, kept from the press itself with the
  // icon already on the phone: the list is withdrawn once the choice is sent,
  // and the wait still shows which window is coming.
  const [pickedUri, setPickedUri] = useState<string | undefined>(undefined);
  const artwork = useWindowArtwork(props.artworkOfferId);

  const pending = props.state === "pending" && !props.choosing;
  // A wait is bounded: the Mac sends nothing when it lacks screen-recording
  // permission, so after the timeout the chooser offers a retry and a way
  // back to Full Screen instead of spinning for ever. A list that arrives,
  // or a retry, drops the timeout.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- times a wait on the Mac, which sends nothing when it lacks permission
  useEffect(() => {
    if (!pending || timedOut) return;
    const timer = setTimeout(() => setTimedOut(true), WINDOW_LIST_TIMEOUT_MS);
    return () => clearTimeout(timer);
  }, [pending, timedOut]);
  if (!pending && timedOut) setTimedOut(false);
  const recovery = windowListRecovery(props.state, timedOut ? WINDOW_LIST_TIMEOUT_MS : 0);
  const shareFullScreen = props.onShareFullScreen ?? props.onCancel;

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
  // The installed section sits under a ready list (or an empty one); a dead
  // offer, a refusal or a retry in flight hides it with the window rows.
  const installedListable =
    !props.choosing && (props.state === "choices" || props.state === "empty");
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

  // Only the live phase may say Connected: a list from the Mac is not proof
  // that the link is up now, and a name is only known while it is. A Mac that
  // sends no name is still named by its id, never left blank.
  const connection = props.connection;
  const macName =
    connection?.phase === "connected" ? connection.macName.trim() || connection.macId : "";
  const connectionText =
    connection?.phase === "connected"
      ? resolve(msg("Connected"))
      : connection?.phase === "reconnecting"
        ? mirrorStatusCopy.reconnecting()
        : connection?.phase === "connecting"
          ? mirrorStatusCopy.connecting()
          : null;
  const countLine =
    [macName, connectionText, countText]
      .filter((value): value is string => value !== null && value !== "")
      .join(" · ") || null;

  // The pull is the header button's own action: Refresh while a list shows,
  // Try again at a dead end. One request at a time, so it waits out a retry.
  const canRefresh =
    props.state === "choices" ||
    props.state === "failed" ||
    props.state === "empty" ||
    props.state === "denied" ||
    props.state === "closed";
  const refreshControl =
    canRefresh || props.restarting ? (
      <RefreshControl
        onRefresh={() => {
          if (props.restarting || !canRefresh) return;
          props.onRestart();
        }}
        refreshing={props.restarting}
        // Android's pull takes the theme's own accent; the iOS chooser is dark chrome.
        {...(android ? {} : { tintColor: MIRROR_CHROME_TITLE })}
      />
    ) : undefined;

  const filterChip = (filter: WindowAppFilter | null) => {
    const selected = app === (filter?.app ?? null);
    const name = filter === null ? gt`All` : filter.app;
    const chipCount = filter === null ? choices.length : filter.count;
    return (
      <RowPressable
        key={filter?.app ?? "all"}
        accessibilityRole="button"
        accessibilityLabel={`${name}, ${chipCount}`}
        accessibilityState={{ selected }}
        onPress={() => setApp(selected ? null : (filter?.app ?? null))}
        className={cn(
          "min-h-[44px] flex-row items-center justify-center rounded-full px-3 py-1.5 android:min-h-[48px]",
          selected ? "bg-primary" : CHIP_IDLE,
        )}
      >
        <AppText
          className={cn(
            "text-sm font-t3-medium",
            selected ? "text-primary-foreground" : CHIP_IDLE_TEXT,
          )}
        >
          {name} ({chipCount})
        </AppText>
      </RowPressable>
    );
  };

  return (
    <View
      // Opaque even while a pick opens: a window switch closes the connection
      // first, so there is never a held picture under this wait to show.
      className={cn("absolute inset-0", CHROME_SURFACE)}
      style={{
        paddingTop: props.padding.top,
        paddingLeft: props.padding.left,
        paddingRight: props.padding.right,
      }}
    >
      <View className={stacked ? "gap-2 px-4 pb-2" : "flex-row items-center gap-3 px-4 pb-2"}>
        {props.choosing && pickedUri !== undefined ? (
          <Image
            accessibilityIgnoresInvertColors
            // The icon stays in memory: the chooser's list is gone, and the
            // default would write it to disk.
            cachePolicy="none"
            source={{ uri: pickedUri }}
            style={{ width: 28, height: 28 }}
          />
        ) : null}
        <AppText
          accessibilityRole="header"
          accessibilityLiveRegion="polite"
          className={cn("text-lg font-t3-medium", stacked ? undefined : "flex-1", CHROME_TITLE)}
          style={CHROME_TITLE_STYLE}
        >
          {props.label}
        </AppText>
        {props.state === "choices" || props.restarting ? (
          <Button
            label={resolve(msg("Refresh"))}
            disabled={props.restarting}
            onPress={props.onRestart}
          />
        ) : props.state === "failed" || props.state === "denied" || props.state === "closed" ? (
          <Button label={resolve(msg("Try again"))} onPress={props.onRestart} />
        ) : null}
        <Button
          label={resolve(msg("Cancel"))}
          disabled={props.disconnecting}
          onPress={props.onCancel}
        />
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
        refreshControl={refreshControl}
      >
        {(openedNote ?? props.note) ? (
          <AppText
            accessibilityLiveRegion="polite"
            className="rounded-xl bg-secondary px-3 py-2 text-sm text-secondary-foreground"
          >
            {openedNote ?? props.note}
          </AppText>
        ) : null}
        {choices.length > 0 ? (
          <View className="flex-row items-center gap-2">
            <AppTextInput
              accessibilityLabel={gt`Search windows`}
              autoCapitalize="none"
              autoCorrect={false}
              className="min-h-11 flex-1 rounded-xl px-3.5"
              onChangeText={setQuery}
              onBlur={() => props.onSearchFocusChange(false)}
              onFocus={() => props.onSearchFocusChange(true)}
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
          <ScrollView horizontal showsHorizontalScrollIndicator={false} className="-my-1">
            <View className="flex-row gap-2 py-1">
              {filterChip(null)}
              {filters.map((filter) => filterChip(filter))}
            </View>
          </ScrollView>
        ) : null}
        {countLine !== null ? (
          <AppText
            accessibilityLiveRegion="polite"
            className={cn("px-1 text-sm", CHROME_BODY)}
            style={CHROME_BODY_STYLE}
          >
            {countLine}
          </AppText>
        ) : null}
        {recovery === "empty" && !props.choosing ? (
          <View className="flex-row flex-wrap gap-3 px-1">
            {isInstalledAppsAvailable() ? (
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Open an App…`}
                className="min-h-[48px] items-center justify-center rounded-full bg-primary px-4"
                onPress={() => setOpenAppsSignal((signal) => signal + 1)}
              >
                <AppText className="text-base font-t3-medium text-primary-foreground">
                  {gt`Open an App…`}
                </AppText>
              </Pressable>
            ) : null}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={gt`Share Full Screen`}
              className="min-h-[48px] items-center justify-center rounded-full bg-secondary px-4"
              onPress={shareFullScreen}
            >
              <AppText className="text-base font-t3-medium text-secondary-foreground">
                {gt`Share Full Screen`}
              </AppText>
            </Pressable>
          </View>
        ) : null}
        {recovery === "retry" && props.state === "pending" ? (
          <View className="gap-3 rounded-2xl bg-secondary px-4 py-3">
            <AppText accessibilityLiveRegion="polite" className="text-sm text-secondary-foreground">
              {gt`The Mac is taking longer than usual to answer.`}
            </AppText>
            <View className="flex-row flex-wrap gap-3">
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Retry`}
                className="min-h-[48px] items-center justify-center rounded-full bg-primary px-4"
                onPress={() => {
                  setTimedOut(false);
                  props.onRestart();
                }}
              >
                <AppText className="text-base font-t3-medium text-primary-foreground">
                  {gt`Retry`}
                </AppText>
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Share Full Screen`}
                className="min-h-[48px] items-center justify-center rounded-full bg-card px-4"
                onPress={shareFullScreen}
              >
                <AppText className="text-base font-t3-medium text-foreground">
                  {gt`Share Full Screen`}
                </AppText>
              </Pressable>
            </View>
          </View>
        ) : null}
        {listable ? (
          shown.length > 0 ? (
            android ? (
              <ListSection>
                {shown.map((row, index) => (
                  <RowPressable
                    key={row.choice.id}
                    accessibilityRole="button"
                    accessibilityLabel={rowLabel(row.choice, row.title)}
                    accessibilityState={{ disabled: props.disconnecting }}
                    disabled={props.disconnecting}
                    onPress={() => {
                      pickedRef.current = true;
                      setPickedUri(windowArtworkUri(artwork.pictures(), choices, row.choice));
                      props.onChoose(row.choice.id);
                    }}
                    className={cn(index > 0 && "border-t border-border-subtle")}
                  >
                    <ChooserRowContent
                      leading={
                        <WindowIconSlot
                          artwork={artwork}
                          choices={choices}
                          choice={row.choice}
                          offerId={props.artworkOfferId}
                        />
                      }
                      title={row.title}
                      subtitle={row.subtitle}
                      stacked={stacked}
                    />
                  </RowPressable>
                ))}
              </ListSection>
            ) : (
              <View className="flex-row flex-wrap" style={{ gap: WINDOW_CHOOSER_GAP }}>
                {shown.map((row) => (
                  <Pressable
                    key={row.choice.id}
                    accessibilityRole="button"
                    accessibilityLabel={rowLabel(row.choice, row.title)}
                    disabled={props.disconnecting}
                    onPress={() => {
                      pickedRef.current = true;
                      setPickedUri(windowArtworkUri(artwork.pictures(), choices, row.choice));
                      props.onChoose(row.choice.id);
                    }}
                    style={{ width: rowWidth, minHeight: 48 }}
                    className={cn(
                      "rounded-2xl bg-secondary px-3 active:opacity-70",
                      stacked ? "gap-2 py-3" : "flex-row items-center gap-3 py-2.5",
                    )}
                  >
                    <WindowIconSlot
                      artwork={artwork}
                      choices={choices}
                      choice={row.choice}
                      offerId={props.artworkOfferId}
                    />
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
            )
          ) : needle !== "" ? (
            <View className="flex-row flex-wrap items-center gap-3 px-1 py-3">
              <AppText className={cn("text-sm", CHROME_BODY)} style={CHROME_BODY_STYLE}>
                {gt`No windows match “${{ query: needle }}”`}
              </AppText>
              <Button label={gt`Clear`} onPress={() => setQuery("")} />
            </View>
          ) : null
        ) : null}
        <MirrorInstalledApps
          key={props.artworkOfferId ?? "no-offer"}
          hidden={app !== null}
          fontScale={props.fontScale}
          offerId={installedListable ? props.artworkOfferId : null}
          openSignal={openAppsSignal}
          showHeader={!(props.state === "empty" && !props.choosing)}
          onOpened={(note) => {
            if (pickedRef.current) return;
            setOpenedNote(note);
            props.onRestart();
          }}
          query={query}
          rowWidth={rowWidth}
        />
        {props.choosing || (props.state === "pending" && !timedOut) ? (
          <ActivityIndicator
            color={android ? undefined : MIRROR_CHROME_TITLE}
            style={{ marginTop: 16 }}
          />
        ) : null}
      </ScrollView>
    </View>
  );
}
