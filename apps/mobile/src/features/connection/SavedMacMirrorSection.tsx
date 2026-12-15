import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import {
  useMemo,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import {
  AccessibilityInfo,
  Animated,
  AppState,
  Platform,
  Pressable,
  View,
  useWindowDimensions,
  type LayoutChangeEvent,
  type PressableProps,
  type ViewStyle,
} from "react-native";
import { Gesture, GestureDetector } from "react-native-gesture-handler";
import { AsyncResult } from "effect/reactivity";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { confirm } from "../../components/ui/Dialog";
import { EmptyState } from "../../components/ui/EmptyState";
import { Menu } from "../../components/ui/Menu";
import {
  home,
  PairingAnchor,
  readLocalNetworkAccess,
  type Row,
  type Snapshot,
} from "../../connection/homePairing";
import { isAppSharePairingAvailable } from "../../connection/pairing-command";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { DeviceArtwork } from "./DeviceArtwork";
import { SetupChecklistSection } from "./SetupChecklistSection";
import { beginView, deviceFavoriteKey, filterSavedMacRows } from "./savedMacs";
import type { SavedMacsLayout, SavedMacsTab } from "./savedMacs";
import { deriveSetupChecklist } from "./setupChecklist";
import { readSavedMacs } from "./savedMacsNative";
import { launchTerminal } from "./terminalSelection";
import {
  forgetMirrorDisplayAfterRemoval,
  shouldForgetMirrorDisplayOnRemoval,
} from "../../lib/mirrorDisplayMemory";
import { saveMobilePreferences } from "../../state/preferences";
import { useAtomCommand } from "../../state/use-atom-command";

const SWIPE_ACTION_WIDTH = 80;
const SWIPE_OPEN_THRESHOLD = SWIPE_ACTION_WIDTH / 2;
const GRID_GAP = 20;
const NO_FAVORITES: ReadonlySet<string> = new Set();
const GRID_CARD_BACKGROUND = "#0A0206";

type SavedMacsPalette = {
  readonly background: string;
  readonly foreground: string;
  readonly muted: string;
  readonly hairline: string;
};

function paletteFor(dark: boolean): SavedMacsPalette {
  return dark
    ? {
        background: "#000000",
        foreground: "#ffffff",
        muted: "rgba(255, 255, 255, 0.62)",
        hairline: "rgba(255, 255, 255, 0.16)",
      }
    : {
        background: "#ffffff",
        foreground: "#000000",
        muted: "rgba(0, 0, 0, 0.55)",
        hairline: "rgba(0, 0, 0, 0.12)",
      };
}

function rowKey(row: Row) {
  return row.macId + ":" + row.revision;
}

function useReduceMotion() {
  const [reduceMotion, setReduceMotion] = useState(false);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirror the system motion preference while the section is mounted
  useEffect(() => {
    let mounted = true;
    const subscription = AccessibilityInfo.addEventListener("reduceMotionChanged", (enabled) => {
      if (mounted) setReduceMotion(enabled);
    });
    void AccessibilityInfo.isReduceMotionEnabled().then((enabled) => {
      if (mounted) setReduceMotion(enabled);
    });
    return () => {
      mounted = false;
      subscription.remove();
    };
  }, []);
  return reduceMotion;
}

/**
 * The card's quiet second way in. Tapping the card opens what its tab says
 * (Mirror, or a window on the Windows tab); this one small button holds the
 * other way plus Terminal, so the card carries no row of buttons.
 */
function SavedMacMoreMenu(props: {
  readonly label: string;
  readonly tab: SavedMacsTab;
  readonly tint: string;
  readonly onViewScreen: () => void;
  readonly onViewWindow: () => void;
  readonly onOpenTerminal: (() => void) | null;
}) {
  const gt = useGT();
  const actions = [
    props.tab === "windows"
      ? {
          id: "screen",
          title: gt`Mirror whole screen`,
          image: "desktopcomputer",
          run: props.onViewScreen,
        }
      : { id: "window", title: gt`Choose a window`, image: "macwindow", run: props.onViewWindow },
    props.onOpenTerminal
      ? { id: "terminal", title: gt`Open Terminal`, image: "terminal", run: props.onOpenTerminal }
      : null,
  ].filter((action) => action !== null);
  return (
    <Menu
      accessible
      accessibilityRole="button"
      accessibilityLabel={gt`More ways to open` + " · " + props.label}
      // SF Symbols name the iOS menu icons; Android's menu takes no symbol names.
      actions={actions.map(({ id, title, image }) =>
        Platform.OS === "ios" ? { id, title, image } : { id, title },
      )}
      onPressAction={({ nativeEvent }) => {
        actions.find((action) => action.id === nativeEvent.event)?.run();
      }}
    >
      <View
        pointerEvents="none"
        style={{ width: 48, height: 48, alignItems: "center", justifyContent: "center" }}
      >
        <SymbolView name="ellipsis.circle" size={20} tintColor={props.tint} />
      </View>
    </Menu>
  );
}

function SavedMacRow(props: {
  readonly row: Row;
  readonly label: string;
  readonly ordinal: string | null;
  readonly dense: boolean;
  readonly tab: SavedMacsTab;
  readonly variant: SavedMacsLayout;
  readonly cardWidth?: number;
  readonly separated: boolean;
  readonly canView: boolean;
  readonly canRemove: boolean;
  readonly viewable: boolean | null;
  readonly reduceMotion: boolean;
  readonly presentation: object;
  readonly maySwipe: () => boolean;
  readonly open: boolean;
  readonly anyOpen: boolean;
  readonly palette: SavedMacsPalette;
  readonly favorite: boolean;
  readonly onToggleFavorite?: (row: Row) => void;
  readonly onOpenTerminal: (row: Row) => void;
  readonly onOpen: () => void;
  readonly onClose: () => void;
  readonly onDismiss: () => void;
  readonly onViewScreen: () => void;
  readonly onViewWindow: () => void;
  readonly onForget: (accessible: boolean) => void;
}) {
  const gt = useGT();
  // The ordinal separates equal names, so it stays in every spoken label as
  // well as its own untruncated slot.
  const spokenLabel = props.ordinal ? `${props.label} · ${props.ordinal}` : props.label;
  const translateX = useRef(new Animated.Value(0)).current;
  const offset = useRef(0);
  const startOffset = useRef(0);
  const swiping = useRef(false);
  const started = useRef<object | null>(null);
  useLayoutEffect(() => {
    started.current = null;
    swiping.current = false;
    startOffset.current = 0;
    offset.current = 0;
    translateX.stopAnimation?.();
    translateX.setValue(0);
  }, [props.presentation, translateX]);

  const settle = useCallback(
    (value: number) => {
      offset.current = value;
      if (props.reduceMotion) {
        translateX.setValue(value);
        return;
      }
      Animated.spring(translateX, {
        toValue: value,
        useNativeDriver: true,
        speed: 22,
        bounciness: 0,
      }).start();
    },
    [props.reduceMotion, translateX],
  );

  // The parent owns which row is open, so another row closing or a blur can
  // settle this one even when the gesture did not originate here.
  useEffect(() => {
    settle(props.open ? -SWIPE_ACTION_WIDTH : 0);
  }, [props.open, settle]);

  const finishSwipe = () => {
    if (started.current !== props.presentation) return;
    started.current = null;
    if (!props.maySwipe()) {
      settle(0);
      return;
    }
    const shouldOpen = offset.current <= -SWIPE_OPEN_THRESHOLD;
    settle(shouldOpen ? -SWIPE_ACTION_WIDTH : 0);
    // Releasing only reveals the action. It never forgets.
    if (shouldOpen) props.onOpen();
    else props.onClose();
  };

  const pan = Gesture.Pan()
    .enabled(props.canRemove)
    // Horizontal intent only: a vertical drag stays with the scroll view.
    .activeOffsetX([-10, 10])
    .failOffsetY([-10, 10])
    .runOnJS(true)
    .onBegin(() => {
      if (!props.maySwipe()) return;
      started.current = props.presentation;
      startOffset.current = offset.current;
      // A new touch clears the last swipe's press guard before the Pressable
      // can see it; the guard then stays set until this touch ends.
      swiping.current = false;
    })
    .onStart(() => {
      if (started.current !== props.presentation || !props.maySwipe()) return;
      // Only a real horizontal drag blocks the row's press. A tap must still
      // reach the Pressable, so this cannot live in onBegin.
      swiping.current = true;
    })
    .onUpdate((event) => {
      if (started.current !== props.presentation || !props.maySwipe()) return;
      const next = Math.min(
        0,
        Math.max(-SWIPE_ACTION_WIDTH, startOffset.current + event.translationX),
      );
      offset.current = next;
      translateX.setValue(next);
    })
    // Runs on release and on cancellation, so an aborted swipe settles instead
    // of leaving the row half open or the press held.
    .onFinalize(() => finishSwipe());

  const pressRow = () => {
    if (swiping.current) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    if (!props.canView) return;
    if (props.tab === "windows") props.onViewWindow();
    else props.onViewScreen();
  };
  const pressFavorite = () => {
    if (swiping.current) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    props.onToggleFavorite?.(props.row);
  };
  // Card actions honour the same swipe guard as the row itself.
  const guarded = (run: () => void) => () => {
    if (swiping.current) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    run();
  };

  const saved = props.row.state === "saved";
  const status = saved
    ? gt`Saved on this device`
    : props.row.source === "network"
      ? gt`Pair again to view.`
      : gt`Forget the old pairing on this device before pairing again.`;
  const networkNotice =
    props.row.source === "network" ? gt`Manage this Mac in AppShare Network.` : null;
  const unavailableNotice =
    saved && props.viewable === false ? gt`Viewing is unavailable in this build.` : null;
  const rowEnabled = props.canView || props.anyOpen;
  const primaryAction = props.tab === "windows" ? gt`Choose a window` : gt`Start screen mirror`;
  const accessibleName = [
    props.canView ? primaryAction + " · " + spokenLabel : spokenLabel,
    networkNotice,
    unavailableNotice,
  ]
    .filter(Boolean)
    .join(" ");

  const pressableProps: PressableProps = {
    accessibilityActions: props.canRemove ? [{ name: "delete", label: gt`Forget` }] : undefined,
    accessible: true,
    accessibilityLabel: accessibleName,
    accessibilityValue: { text: status },
    accessibilityRole: props.canView ? "button" : "text",
    accessibilityState: { disabled: !rowEnabled && !props.canRemove },
    onAccessibilityAction: (event) => {
      if (props.canRemove && event.nativeEvent.actionName === "delete") props.onForget(true);
    },
    onPress: rowEnabled ? pressRow : undefined,
  };

  const canTerminal = saved && props.row.source !== "legacy";
  const favoriteTint =
    props.variant === "grid"
      ? props.favorite
        ? "#FFE3D8"
        : "rgba(255, 255, 255, 0.85)"
      : props.favorite
        ? props.palette.foreground
        : props.palette.muted;

  const moreMenu = props.canView ? (
    <SavedMacMoreMenu
      label={spokenLabel}
      tab={props.tab}
      tint={props.variant === "grid" ? "#ffffff" : props.palette.muted}
      onViewScreen={guarded(props.onViewScreen)}
      onViewWindow={guarded(props.onViewWindow)}
      onOpenTerminal={canTerminal ? guarded(() => props.onOpenTerminal(props.row)) : null}
    />
  ) : null;

  const favoriteButton =
    saved && props.onToggleFavorite ? (
      <Pressable
        accessibilityLabel={
          (props.favorite ? gt`Remove from Favorites` : gt`Add to Favorites`) + " · " + spokenLabel
        }
        accessibilityRole="button"
        accessibilityState={{ selected: props.favorite }}
        onPress={pressFavorite}
        className="active:opacity-60"
        style={
          props.variant === "grid"
            ? {
                position: "absolute",
                top: 0,
                right: 0,
                width: 48,
                height: 48,
                alignItems: "center",
                justifyContent: "center",
              }
            : {
                minHeight: 48,
                minWidth: 48,
                alignItems: "center",
                justifyContent: "center",
              }
        }
      >
        <SymbolView
          name={props.favorite ? "star.fill" : "star"}
          size={props.variant === "grid" ? 16 : 18}
          tintColor={favoriteTint}
        />
      </Pressable>
    ) : null;

  const trash = props.canRemove ? (
    <View style={{ position: "absolute", top: 0, bottom: 0, right: 0, width: SWIPE_ACTION_WIDTH }}>
      <Pressable
        accessibilityElementsHidden={!props.open}
        accessibilityLabel={gt`Forget` + " · " + spokenLabel}
        accessibilityRole="button"
        importantForAccessibility={props.open ? "auto" : "no-hide-descendants"}
        onPress={() => props.onForget(false)}
        pointerEvents={props.open ? "auto" : "none"}
        className="flex-1 items-center justify-center bg-danger-foreground active:opacity-70"
      >
        <SymbolView name="trash" size={22} tintColorClassName="accent-danger" />
      </Pressable>
    </View>
  ) : null;

  // Opaque, so the Forget panel under the card shows only when swiped open,
  // never as a stray red block through a see-through part of the card.
  const animatedStyle: ViewStyle =
    props.variant === "grid"
      ? {
          flexGrow: 1,
          paddingTop: 52,
          backgroundColor: GRID_CARD_BACKGROUND,
          transform: [{ translateX }],
        }
      : { backgroundColor: props.palette.background, transform: [{ translateX }] };

  if (props.variant === "list") {
    return (
      <View
        style={[
          { position: "relative", backgroundColor: props.palette.background },
          props.separated ? { borderTopWidth: 1, borderTopColor: props.palette.hairline } : null,
        ]}
      >
        {trash}
        <GestureDetector gesture={pan}>
          <Animated.View style={animatedStyle}>
            <View
              style={{
                flexDirection: "row",
                alignItems: "center",
                backgroundColor: props.palette.background,
              }}
            >
              <Pressable
                {...pressableProps}
                className="min-h-[72px] min-w-0 flex-1 flex-row items-center gap-3 py-3 pl-4 pr-2 active:bg-subtle"
              >
                {props.dense ? null : (
                  <DeviceArtwork
                    style={{
                      width: 86,
                      height: 55,
                      borderRadius: 8,
                      overflow: "hidden",
                      flexShrink: 0,
                    }}
                  />
                )}
                <View style={{ minWidth: 0, flex: 1, gap: 2 }}>
                  <View
                    style={{
                      minWidth: 0,
                      flexDirection: "row",
                      alignItems: "baseline",
                      gap: 4,
                    }}
                  >
                    <Text
                      numberOfLines={props.dense ? 2 : 1}
                      ellipsizeMode="middle"
                      style={{
                        flexShrink: 1,
                        fontSize: 16,
                        fontWeight: "600",
                        color: props.palette.foreground,
                      }}
                    >
                      {props.label}
                    </Text>
                    {props.ordinal ? (
                      <Text
                        numberOfLines={1}
                        style={{
                          flexShrink: 0,
                          fontSize: 16,
                          fontWeight: "600",
                          color: props.palette.foreground,
                        }}
                      >
                        {`· ${props.ordinal}`}
                      </Text>
                    ) : null}
                  </View>
                  <Text
                    numberOfLines={props.dense ? 4 : 2}
                    style={{ fontSize: 14, color: props.palette.muted }}
                  >
                    {status}
                  </Text>
                  {networkNotice ? (
                    <Text
                      numberOfLines={props.dense ? 4 : 2}
                      style={{ fontSize: 14, color: props.palette.muted }}
                    >
                      {networkNotice}
                    </Text>
                  ) : null}
                  {unavailableNotice ? (
                    <Text
                      numberOfLines={props.dense ? 4 : 2}
                      style={{ fontSize: 14, color: props.palette.muted }}
                    >
                      {unavailableNotice}
                    </Text>
                  ) : null}
                </View>
              </Pressable>
              {favoriteButton}
              {moreMenu}
            </View>
          </Animated.View>
        </GestureDetector>
      </View>
    );
  }

  const detail = [networkNotice, unavailableNotice].filter(Boolean).join(" ");
  const captionMinHeight = props.cardWidth
    ? Math.round(((props.cardWidth * 2) / 3) * 0.27)
    : undefined;
  return (
    <View
      style={{
        width: props.cardWidth ?? "100%",
        minHeight: props.cardWidth ? Math.round((props.cardWidth * 2) / 3) : 180,
        borderRadius: 12,
        overflow: "hidden",
        borderWidth: 1,
        borderColor: props.palette.hairline,
        backgroundColor: GRID_CARD_BACKGROUND,
      }}
    >
      {trash}
      <GestureDetector gesture={pan}>
        <Animated.View style={animatedStyle}>
          <Pressable {...pressableProps} style={{ position: "absolute", inset: 0 }}>
            <DeviceArtwork style={{ position: "absolute", top: 0, left: 0, right: 0, bottom: 0 }} />
          </Pressable>
          <View
            pointerEvents="box-none"
            style={{
              marginTop: "auto",
              minHeight: captionMinHeight,
              flexDirection: "row",
              alignItems: "center",
              gap: 4,
              paddingLeft: 10,
              paddingRight: moreMenu ? 0 : 10,
              paddingTop: 6,
              paddingBottom: 8,
              backgroundColor: "rgba(0, 0, 0, 0.62)",
            }}
          >
            <View
              pointerEvents="none"
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
              style={{ minWidth: 0, flex: 1, gap: 3 }}
            >
              <View style={{ minWidth: 0, flexDirection: "row", alignItems: "baseline", gap: 4 }}>
                <Text
                  numberOfLines={props.dense ? 3 : 2}
                  ellipsizeMode="middle"
                  style={{ flexShrink: 1, fontSize: 15, fontWeight: "600", color: "#ffffff" }}
                >
                  {props.label}
                </Text>
                {props.ordinal ? (
                  <Text
                    numberOfLines={1}
                    style={{ flexShrink: 0, fontSize: 15, fontWeight: "600", color: "#ffffff" }}
                  >
                    {`· ${props.ordinal}`}
                  </Text>
                ) : null}
              </View>
              <Text
                numberOfLines={props.dense ? 4 : 2}
                style={{ fontSize: 13, color: "rgba(255, 255, 255, 0.88)" }}
              >
                {status}
              </Text>
              {detail ? <Text style={{ color: "#ffffff", fontSize: 13 }}>{detail}</Text> : null}
            </View>
            {moreMenu}
          </View>
          {favoriteButton}
        </Animated.View>
      </GestureDetector>
    </View>
  );
}

function SavedMacsHeader(props: { readonly collapsed: boolean; readonly onToggle: () => void }) {
  const gt = useGT();
  return (
    <Pressable
      accessibilityLabel={props.collapsed ? gt`Expand Saved Macs` : gt`Collapse Saved Macs`}
      accessibilityRole="button"
      accessibilityState={{ expanded: !props.collapsed }}
      onPress={props.onToggle}
      className="active:opacity-60"
      style={{
        minHeight: 48,
        flexDirection: "row",
        alignItems: "center",
        justifyContent: "space-between",
        gap: 12,
        paddingLeft: 4,
        paddingRight: 4,
      }}
    >
      <Text
        accessibilityRole="header"
        numberOfLines={1}
        style={{ fontSize: 20, fontWeight: "700" }}
        className="shrink text-foreground"
      >
        {gt`Saved Macs`}
      </Text>
      <SymbolView
        name={props.collapsed ? "chevron.right" : "chevron.down"}
        size={14}
        tintColorClassName="accent-foreground-muted"
      />
    </Pressable>
  );
}

/**
 * The one explanation for a tab or search with nothing to show. It serves both
 * a saved list filtered to nothing and a section with no saved Macs at all, so
 * the copy and Clear search cannot drift apart between the two.
 */
function SavedMacsFilteredEmpty(props: {
  readonly tab: SavedMacsTab;
  readonly query: string;
  readonly onClearQuery?: () => void;
}) {
  const gt = useGT();
  const { themeAppearance } = useAppearancePreferences();
  const palette = paletteFor(themeAppearance === "dark");
  const trimmedQuery = props.query.trim();
  return (
    <View
      style={{
        borderRadius: 14,
        borderWidth: 1,
        borderColor: palette.hairline,
        backgroundColor: palette.background,
        padding: 16,
      }}
    >
      <Text style={{ color: palette.muted, fontSize: 14 }}>
        {!trimmedQuery
          ? props.tab === "windows"
            ? gt`Add a Mac to choose one of its windows.`
            : gt`No favorite Macs yet.`
          : props.tab === "favorites"
            ? gt`No favorite Macs match “${{ query: trimmedQuery }}”.`
            : gt`No saved Macs match “${{ query: trimmedQuery }}”.`}
      </Text>
      {trimmedQuery && props.onClearQuery ? (
        <View style={{ marginTop: 12, alignItems: "flex-start" }}>
          <Button label={gt`Clear search`} tone="secondary" onPress={props.onClearQuery} />
        </View>
      ) : null}
    </View>
  );
}

function SavedMacsContent(props: {
  readonly rows: readonly Row[];
  readonly filtered: readonly Row[];
  readonly presentation: object;
  readonly eligible: (row: Row) => boolean;
  readonly tab: SavedMacsTab;
  readonly layout: SavedMacsLayout;
  readonly query: string;
  readonly favorites: ReadonlySet<string>;
  readonly openKey: string | null;
  readonly reduceMotion: boolean;
  readonly viewable: boolean | null;
  readonly onOpen: (row: Row) => void;
  readonly onClose: (row: Row) => void;
  readonly onDismiss: (row: Row) => void;
  readonly onViewScreen: (row: Row) => void;
  readonly onViewWindow: (row: Row) => void;
  readonly onOpenTerminal: (row: Row) => void;
  readonly onToggleFavorite?: (row: Row) => void;
  readonly onForget: (row: Row, label: string, accessible: boolean) => void;
  readonly onClearQuery?: () => void;
}) {
  const { themeAppearance } = useAppearancePreferences();
  const palette = paletteFor(themeAppearance === "dark");
  const { fontScale } = useWindowDimensions();
  // At accessibility sizes the text slot is the scarce space: the artwork is
  // decorative, so it goes first and the name, status and ordinal keep room.
  const dense = fontScale >= 1.5;
  const [measuredWidth, setMeasuredWidth] = useState(0);
  const columns =
    props.layout === "list" ? 1 : measuredWidth >= 1090 ? 3 : measuredWidth >= 520 ? 2 : 1;
  const cardWidth =
    measuredWidth > 0
      ? columns === 1
        ? measuredWidth
        : Math.floor((measuredWidth - GRID_GAP * (columns - 1)) / columns)
      : undefined;

  // Numbered from the complete row set, so filtering never renumbers a row.
  const labels = new Map<string, { readonly name: string; readonly ordinal: string }>();
  const byName = new Map<string, Row[]>();
  for (const row of props.rows) {
    const group = byName.get(row.name);
    if (group) group.push(row);
    else byName.set(row.name, [row]);
  }
  for (const [name, group] of byName) {
    if (group.length < 2) continue;
    [...group]
      .sort((left, right) => left.macId.localeCompare(right.macId))
      .forEach((row, index) => labels.set(row.macId, { name, ordinal: String(index + 1) }));
  }

  const renderRow = (row: Row, index: number) => {
    const key = rowKey(row);
    const identity = labels.get(row.macId);
    const label = identity?.name ?? row.name;
    const ordinal = identity?.ordinal ?? null;
    const fullLabel = ordinal ? `${label} · ${ordinal}` : label;
    return (
      <SavedMacRow
        key={key}
        row={row}
        label={label}
        ordinal={ordinal}
        dense={dense}
        tab={props.tab}
        variant={props.layout}
        cardWidth={cardWidth}
        separated={props.layout === "list" && index > 0}
        canView={props.viewable === true && row.state === "saved"}
        canRemove={row.source !== "network"}
        viewable={props.viewable}
        reduceMotion={props.reduceMotion}
        open={props.openKey === key}
        anyOpen={props.openKey !== null}
        palette={palette}
        favorite={props.favorites.has(deviceFavoriteKey(row))}
        presentation={props.presentation}
        maySwipe={() => props.eligible(row) && row.source !== "network"}
        onToggleFavorite={props.onToggleFavorite}
        onOpenTerminal={props.onOpenTerminal}
        onOpen={() => props.onOpen(row)}
        onClose={() => props.onClose(row)}
        onDismiss={() => props.onDismiss(row)}
        onViewScreen={() => props.onViewScreen(row)}
        onViewWindow={() => props.onViewWindow(row)}
        onForget={(accessible) => props.onForget(row, fullLabel, accessible)}
      />
    );
  };

  return (
    <View style={{ gap: 12 }}>
      {props.filtered.length === 0 ? (
        <SavedMacsFilteredEmpty
          tab={props.tab}
          query={props.query}
          onClearQuery={props.onClearQuery}
        />
      ) : props.layout === "list" ? (
        <View style={{ overflow: "hidden", backgroundColor: palette.background }}>
          {props.filtered.map(renderRow)}
        </View>
      ) : (
        <View
          onLayout={(event: LayoutChangeEvent) => setMeasuredWidth(event.nativeEvent.layout.width)}
          style={{ flexDirection: "row", flexWrap: "wrap", gap: GRID_GAP, marginHorizontal: 6 }}
        >
          {props.filtered.map(renderRow)}
        </View>
      )}
    </View>
  );
}

export function SavedMacMirrorSection({
  refreshVersion,
  emptyAction,
  tab = "devices",
  layout = "grid",
  query = "",
  favorites = NO_FAVORITES,
  onToggleFavorite,
  onReconcileFavorites,
  onClearQuery,
}: {
  readonly refreshVersion?: number;
  readonly emptyAction?: ReactNode;
  readonly tab?: SavedMacsTab;
  readonly layout?: SavedMacsLayout;
  readonly query?: string;
  readonly favorites?: ReadonlySet<string>;
  readonly onToggleFavorite?: (row: Row) => void;
  readonly onReconcileFavorites?: (rows: readonly Row[]) => void;
  readonly onClearQuery?: () => void;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const reduceMotion = useReduceMotion();
  // The remembered display lives in the reactive preferences atom the Mirror
  // screen reads; forgetting through the same command keeps the re-pair from
  // seeing a stale pick in this session.
  const savePreferences = useAtomCommand(saveMobilePreferences, { reportFailure: false });
  const [snapshot, publish] = useState<Snapshot | null>(null);
  const [viewable, setViewable] = useState<boolean | null>(null);
  const [notice, report] = useState("");
  const [openKey, setOpenKey] = useState<string | null>(null);
  const [collapsed, setCollapsed] = useState(false);
  const generation = useRef(0);
  const current = useRef<Row[]>([]);
  const confirming = useRef<symbol | null>(null);
  const removing = useRef(false);
  const reconcile = useRef(onReconcileFavorites);
  const committed = useRef<object | null>(null);
  const revealed = useRef<Row | null>(null);
  const reveal = useCallback((row: Row | null) => {
    revealed.current = row;
    setOpenKey(row ? rowKey(row) : null);
  }, []);
  const active = useCallback(
    () => navigation.isFocused() && AppState.currentState === "active",
    [navigation],
  );

  const invalidate = useCallback(() => {
    generation.current++;
    committed.current = null;
    revealed.current = null;
    current.current = [];
    confirming.current = null;
    removing.current = false;
  }, []);

  const refresh = useCallback(() => {
    if (removing.current) return;
    const request = ++generation.current;
    if (!active()) return;
    void readSavedMacs().then((next) => {
      if (request !== generation.current || !active()) return;
      if (next.status === "ready") reconcile.current?.(next.rows);
      const old = current.current;
      // Discovery also wakes the list. An unchanged read must not cancel a confirmation.
      if (
        next.status === "ready" &&
        old.length > 0 &&
        next.rows.length === old.length &&
        next.rows.every(
          (row, i) =>
            row.macId === old[i]?.macId &&
            row.revision === old[i]?.revision &&
            row.source === old[i]?.source &&
            row.name === old[i]?.name &&
            row.state === old[i]?.state,
        )
      )
        return;
      confirming.current = null;
      committed.current = null;
      revealed.current = null;
      current.current = next.status === "ready" ? next.rows : [];
      setOpenKey(null);
      publish(next);
    });
    void isHomeMirrorAvailable().then((enabled) => {
      if (request === generation.current && active()) setViewable(enabled);
    });
  }, [active]);

  const rows = snapshot?.status === "ready" ? snapshot.rows : [];
  // Pairing is available through either route: local Wi-Fi or the AppShare
  // Network scanner. The empty state otherwise leads with one instruction
  // and Add Mac; the checklist is recovery and shows only when a step
  // actually needs action.
  const pairingAvailable =
    home.isHomePairingAvailable() ||
    (Platform.OS === "ios" && PairingAnchor !== null && isAppSharePairingAvailable());
  const showRecoveryChecklist = deriveSetupChecklist({
    discovery: null,
    localAccess: readLocalNetworkAccess(),
    pairingAvailable,
    savedState: snapshot?.status ?? "unreadable",
    savedMacCount: 0,
    hasNetworkMac: false,
  }).steps.some((step) => step.state === "blocked");
  const filteredRows = filterSavedMacRows(rows, { query, tab, favorites });
  const visibleSignature = collapsed ? "" : filteredRows.map(rowKey).join("|");

  // An open confirmation and even a queued callback belong to the visible
  // presentation, including its intent. Equal keys can outlive a tab change.
  const presentation = useMemo(
    () => ({ tab, query, layout, collapsed, visibleSignature, snapshot, viewable }),
    [tab, query, layout, collapsed, visibleSignature, snapshot, viewable],
  );
  useLayoutEffect(() => {
    reconcile.current = onReconcileFavorites;
  }, [onReconcileFavorites]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire stale gestures before input reaches a different view
  useLayoutEffect(() => {
    committed.current = presentation;
    confirming.current = null;
    reveal(null);
    return () => {
      if (committed.current === presentation) {
        committed.current = null;
        confirming.current = null;
        revealed.current = null;
      }
    };
  }, [presentation, reveal]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- invalidate held presses immediately, even across batched focus changes
  useLayoutEffect(() => {
    const clear = () => {
      invalidate();
      publish(null);
      report("");
      setViewable(null);
      setOpenKey(null);
    };
    const blur = navigation.addListener("blur", clear);
    const focus = navigation.addListener("focus", refresh);
    const app = AppState.addEventListener("change", (state) => {
      if (state === "active") refresh();
      else clear();
    });
    return () => {
      invalidate();
      app.remove();
      blur();
      focus();
    };
  }, [navigation, invalidate, refresh]);

  useLayoutEffect(refresh, [refresh, refreshVersion]);

  const eligible = (row: Row) =>
    committed.current === presentation &&
    active() &&
    !presentation.collapsed &&
    !removing.current &&
    !confirming.current &&
    current.current.includes(row) &&
    filteredRows.includes(row);

  const available = (row: Row) =>
    eligible(row) &&
    revealed.current === null &&
    row.state === "saved" &&
    presentation.viewable === true;

  // Every card reaches all three ways in: the tap and its More menu.
  function viewScreen(row: Row) {
    if (!available(row)) return;
    invalidate();
    navigation.navigate("Mirror", { selection: beginView(row, "screen") });
  }

  function viewWindow(row: Row) {
    if (!available(row)) return;
    invalidate();
    navigation.navigate("Mirror", { selection: beginView(row, "window") });
  }

  function openTerminal(row: Row) {
    if (
      row.source === "legacy" ||
      row.state !== "saved" ||
      !eligible(row) ||
      revealed.current !== null
    )
      return;
    invalidate();
    launchTerminal(navigation, row);
  }

  function forget(row: Row, label: string, accessible: boolean) {
    if (!eligible(row) || row.source === "network") return;
    if (!accessible && revealed.current !== row) return;
    reveal(null);
    const prompt = Symbol();
    confirming.current = prompt;
    confirm({
      title: gt`Forget on this device?`,
      message:
        label + "\n" + gt`To revoke access on your Mac, remove this device in Settings → Devices.`,
      confirmText: gt`Forget`,
      destructive: true,
      onCancel: () => {
        if (confirming.current === prompt) confirming.current = null;
      },
      onConfirm: async () => {
        if (confirming.current !== prompt) return;
        confirming.current = null;
        if (!eligible(row) || row.source === "network") return;
        invalidate();
        removing.current = true;
        publish(null);
        setOpenKey(null);
        const request = generation.current;
        const result = await home.forgetHomeMac(row.macId, row.revision);
        // A confirmed removal forgets the Mac's remembered display and quality
        // before the focus/generation guards below: a blur or background during
        // the await retires this prompt, but the pairing is gone either way.
        // Only a confirmed `forgotten` removal forgets; a stale pairing, a
        // network-managed row or a failed removal keeps its picks. The write
        // goes through the reactive preferences command so the Mirror screen's
        // atom sees it in this session; a save failure surfaces in the notice
        // instead of leaving a stale preselection silently.
        let memoryLingered = false;
        if (shouldForgetMirrorDisplayOnRemoval(result.status)) {
          try {
            await forgetMirrorDisplayAfterRemoval({
              macId: row.macId,
              updatePreferences: async (transform) => {
                const memoryResult = await savePreferences({ transform });
                if (!AsyncResult.isSuccess(memoryResult)) throw memoryResult.cause;
                return memoryResult;
              },
            });
          } catch {
            // The pairing is still forgotten; only its display preselection
            // survives, and the notice below says so instead of swallowing it.
            memoryLingered = true;
          }
        }
        if (request !== generation.current) return;
        removing.current = false;
        if (!active()) return;
        report(
          memoryLingered
            ? gt`Forgotten on this device, but its saved display or quality picks may linger.`
            : result.status === "forgotten"
              ? gt`Forgotten on this device.`
              : result.status === "stale"
                ? gt`This pairing changed. Check Saved Macs again.`
                : result.status === "managed-elsewhere"
                  ? gt`Manage this Mac in AppShare Network.`
                  : gt`Removal wasn’t confirmed. Check Saved Macs before trying again.`,
        );
        refresh();
      },
    });
  }

  // The first read has not answered yet: a transient frame, not a fact, so
  // draw nothing rather than flash a header. Every answer below explains
  // itself on every tab: locked, unreadable, unavailable or empty.
  if (!snapshot) return null;
  return (
    <View className="gap-3">
      {rows.length > 0 ? (
        <SavedMacsHeader
          collapsed={collapsed}
          onToggle={() => {
            if (committed.current === presentation && active()) setCollapsed((value) => !value);
          }}
        />
      ) : (
        <>
          <View style={{ minHeight: 48, justifyContent: "center", paddingLeft: 4 }}>
            <Text
              accessibilityRole="header"
              style={{ fontSize: 20, fontWeight: "700" }}
              className="text-foreground"
            >
              {gt`Saved Macs`}
            </Text>
          </View>
          {/* Recovery only: the empty state otherwise leads with one
            instruction and Add Mac (the parent's emptyAction). Starting
            discovery here could prompt for Local Network access, so
            discovery-dependent steps stay pending until pairing observes
            them; only a blocked step earns this checklist. */}
          {tab === "devices" && !query.trim() && showRecoveryChecklist ? (
            <SetupChecklistSection
              discovery={null}
              localAccess={readLocalNetworkAccess()}
              pairingAvailable={pairingAvailable}
              savedState={snapshot.status}
              savedMacCount={rows.length}
              hasNetworkMac={rows.some((row) => row.source === "network")}
              onOpenNetworkSettings={() => {
                if (active()) navigation.navigate("SettingsAppShareNetwork");
              }}
            />
          ) : null}
        </>
      )}
      {notice ? (
        <Text accessibilityLiveRegion="polite" className="px-4 py-2 text-foreground-muted">
          {notice}
        </Text>
      ) : null}
      {rows.length > 0 ? (
        collapsed ? null : (
          <SavedMacsContent
            rows={rows}
            filtered={filteredRows}
            presentation={presentation}
            eligible={eligible}
            tab={tab}
            layout={layout}
            query={query}
            favorites={favorites}
            openKey={openKey}
            reduceMotion={reduceMotion}
            viewable={viewable}
            onOpen={(row) => {
              if (eligible(row) && row.source !== "network") reveal(row);
            }}
            onClose={(row) => {
              if (eligible(row) && revealed.current === row) reveal(null);
            }}
            onDismiss={(row) => {
              if (eligible(row)) reveal(null);
            }}
            onViewScreen={viewScreen}
            onViewWindow={viewWindow}
            onOpenTerminal={openTerminal}
            onToggleFavorite={
              onToggleFavorite &&
              ((row) => {
                if (row.state === "saved" && eligible(row) && revealed.current === null)
                  onToggleFavorite(row);
              })
            }
            onForget={forget}
            onClearQuery={onClearQuery}
          />
        )
      ) : snapshot.status === "locked" ? (
        <EmptyState
          title={gt`Saved Macs are locked`}
          detail={gt`Unlock this device to see saved Macs.`}
        />
      ) : snapshot.status === "unreadable" ? (
        <EmptyState
          title={gt`Saved Macs couldn’t be read`}
          detail={gt`Try again in a moment.`}
          actionLabel={gt`Retry`}
          onAction={refresh}
        />
      ) : snapshot.status === "unavailable" ? (
        <EmptyState
          title={gt`Saved Macs aren’t available`}
          detail={gt`This device can’t read saved Macs.`}
        />
      ) : tab === "favorites" ||
        (tab === "windows" && emptyAction !== undefined && !collapsed) ||
        query.trim() ? (
        // Nothing is saved yet, but Favorites, Windows or a search still
        // explains why the list is empty and how to leave it. Devices keeps
        // its onboarding instead.
        <SavedMacsFilteredEmpty tab={tab} query={query} onClearQuery={onClearQuery} />
      ) : null}
      {emptyAction &&
      (tab === "devices" || tab === "windows") &&
      !collapsed &&
      snapshot.status === "ready" &&
      rows.length === 0 &&
      !query.trim()
        ? emptyAction
        : null}
    </View>
  );
}
