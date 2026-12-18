import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import {
  useMemo,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ComponentRef,
  type ReactNode,
} from "react";
import {
  AccessibilityInfo,
  Animated,
  AppState,
  findNodeHandle,
  I18nManager,
  Platform,
  Pressable,
  View,
  useWindowDimensions,
  type LayoutChangeEvent,
  type PressableProps,
  type ViewStyle,
} from "react-native";
import { Gesture, GestureDetector } from "react-native-gesture-handler";
import type { AndroidSymbol, SFSymbol } from "expo-symbols";
import { AsyncResult } from "effect/reactivity";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { isMacBusy, useMacBusy } from "../mirror/macBusy";
import {
  clearHeldMirrorSession,
  heldMirrorSessionLive,
  loadHeldMirrorSession,
} from "../mirror/mirrorHeldSession";
import { rememberWindow } from "../mirror/mirrorWindowMemory";
import { isSendFilesAvailable } from "../send-files/sendFilesNative";
import { beginSend } from "../send-files/sendFilesSelection";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { confirm } from "../../components/ui/Dialog";
import { EmptyState } from "../../components/ui/EmptyState";
import {
  home,
  readLocalNetworkAccess,
  type Row,
  type Snapshot,
} from "../../connection/homePairing";
import { canScanPairingCode } from "../../connection/pairing-command";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { DeviceArtwork } from "./DeviceArtwork";
import { QuickActionGlyph } from "./QuickActionGlyph";
import { SavedMacActionsMenu, type SavedMacMenuAction } from "./SavedMacActionsMenu";
import { SetupChecklistSection } from "./SetupChecklistSection";
import {
  beginView,
  consumeView,
  deviceFavoriteKey,
  filterSavedMacRows,
  isOnlineNow,
  isSavedMacsSplitWidth,
  SAVED_MACS_COMPACT_MAX_WIDTH,
  SAVED_MACS_GRID_GAP,
  savedMacsCardWidth,
  savedMacsGridColumns,
} from "./savedMacs";
import type { SavedMacsLayout, SavedMacsPalette, SavedMacsTab } from "./savedMacs";
import { deriveSetupChecklist } from "./setupChecklist";
import { readSavedMacs, readSavedMacPeers } from "./savedMacsNative";
import { launchTerminal } from "./terminalSelection";
import {
  forgetMirrorDisplayAfterRemoval,
  shouldForgetMirrorDisplayOnRemoval,
} from "../../lib/mirrorDisplayMemory";
import { saveMobilePreferences } from "../../state/preferences";
import { useAtomCommand } from "../../state/use-atom-command";

const SWIPE_ACTION_WIDTH = 80;
const SWIPE_OPEN_THRESHOLD = SWIPE_ACTION_WIDTH / 2;
const NO_FAVORITES: ReadonlySet<string> = new Set();
const GRID_CARD_BACKGROUND = "#0A0206";
// The accent the system tab bar uses for the selected tab, so a selected card
// reads as selected without a second palette.
const SELECTED_ACCENT = "#4C9AFF";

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

const ACTION_GAP = 2;
// List rows must keep the name, status and notices readable beside the action
// group. The group's own width is measured from its real targets instead of
// guessed, and the text keeps this much room before the artwork is dropped and
// then the group moves below the text.
const LIST_TEXT_FLOOR = 132;
const LIST_ROW_INSET = 16 + 8; // the row's pl-4 and pr-2
const ARTWORK_WIDTH = 86;
const ARTWORK_GAP = 12;
const STAR_TARGET = 48;

function actionTargetSize() {
  // Material 3 expressive icon buttons are 48 dp; SF Symbol buttons may be 44 pt.
  return Platform.OS === "android" ? 48 : 44;
}

function actionGlyphSize() {
  return Platform.OS === "android" ? 24 : 18;
}

/** The Apple SF Symbol and the Android Material symbol for one quick action. */
type QuickActionName = {
  readonly ios: SFSymbol;
  readonly android: AndroidSymbol;
};

/** The part of Pressability's activation event that only a real touch carries. */
type PressActivation = {
  readonly nativeEvent?: {
    readonly touches?: unknown;
    readonly changedTouches?: unknown;
    readonly identifier?: unknown;
  };
};

/**
 * A touch release carries a touch list; Pressability's onClick (keyboard,
 * accessibility) has none and never had a press-in. The token fences a touch
 * release that began on another action. A drag-terminated touch reaches no
 * onPress, so the next activation retires it; onPressOut must not clear it.
 */
function usePressIntent(token: string, run: (fromTouch: boolean) => void) {
  const startedOn = useRef<string | null>(null);
  return {
    onPressIn: () => {
      startedOn.current = token;
    },
    onPress: (event?: PressActivation) => {
      const started = startedOn.current;
      startedOn.current = null;
      const native = event?.nativeEvent;
      const fromTouch =
        native != null &&
        (native.touches != null || native.changedTouches != null || native.identifier != null);
      if (fromTouch && started !== null && started !== token) return;
      run(fromTouch);
    },
  };
}

/**
 * One inline action beside the row: a bounded target with its own label, a
 * decorative glyph, and pressed/focus feedback that never moves the layout.
 */
function SavedMacActionButton(props: {
  readonly variant: SavedMacsLayout;
  readonly label: string;
  readonly spokenLabel: string;
  readonly name: QuickActionName;
  readonly tint: string;
  readonly selected?: boolean;
  /** The Mac is held by another device; the action still retries if pressed. */
  readonly busy?: boolean;
  readonly token: string;
  readonly onPress: (fromTouch: boolean) => void;
}) {
  const [focused, setFocused] = useState(false);
  const press = usePressIntent(props.token, props.onPress);
  const isStar = props.selected !== undefined;
  const size = isStar ? STAR_TARGET : actionTargetSize();
  const accessibilityState = {
    ...(isStar ? { selected: props.selected } : {}),
    ...(props.busy ? { busy: true } : {}),
  };
  return (
    <Pressable
      accessible
      accessibilityRole="button"
      accessibilityLabel={props.label + " · " + props.spokenLabel}
      accessibilityState={
        Object.keys(accessibilityState).length > 0 ? accessibilityState : undefined
      }
      android_ripple={{ color: "rgba(127, 127, 127, 0.24)", borderless: false }}
      focusable
      onBlur={() => setFocused(false)}
      onFocus={() => setFocused(true)}
      onPressIn={press.onPressIn}
      onPress={press.onPress}
      style={({ pressed }) => [
        {
          width: size,
          height: size,
          alignItems: "center",
          justifyContent: "center",
          borderRadius: 999,
          overflow: "hidden",
        },
        pressed
          ? {
              backgroundColor:
                props.variant === "grid"
                  ? "rgba(255, 255, 255, 0.16)"
                  : "rgba(127, 127, 127, 0.16)",
            }
          : null,
        focused ? { borderWidth: 2, borderColor: props.tint } : null,
      ]}
    >
      <View
        pointerEvents="none"
        accessibilityElementsHidden
        importantForAccessibility="no-hide-descendants"
      >
        <QuickActionGlyph name={props.name} size={actionGlyphSize()} tintColor={props.tint} />
      </View>
    </Pressable>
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
  /** This build's native module can open a send-files run. */
  readonly canSendFiles: boolean;
  readonly viewable: boolean | null;
  /** Usable list width after screen insets and the Duo rail; 0 until measured. */
  readonly availableWidth?: number;
  readonly rowRef?: (node: ComponentRef<typeof View> | null) => void;
  readonly reduceMotion: boolean;
  readonly presentation: object;
  readonly maySwipe: () => boolean;
  readonly open: boolean;
  readonly anyOpen: boolean;
  /** The split's detail shows this row. */
  readonly selected?: boolean;
  /** In the split, a press selects the row instead of leaving the list. */
  readonly onSelect?: () => void;
  readonly palette: SavedMacsPalette;
  readonly favorite: boolean;
  /** Online peers from the last status read; null when cleared. */
  readonly onlinePeers: ReadonlySet<string> | null;
  readonly onToggleFavorite?: (row: Row) => void;
  readonly onOpenTerminal: (row: Row) => void;
  readonly onSendFiles: (row: Row) => void;
  readonly onOpen: () => void;
  readonly onClose: () => void;
  readonly onDismiss: () => void;
  readonly onViewScreen: () => void;
  readonly onViewWindow: () => void;
  readonly onForget: (accessible: boolean) => void;
  /** More than one way in exists: long press opens the same actions as a menu. */
  readonly showActions: boolean;
  readonly onShowActions: () => void;
}) {
  const gt = useGT();
  // The ordinal separates equal names, so it stays in every spoken label as
  // well as its own untruncated slot.
  const spokenLabel = props.ordinal ? `${props.label} · ${props.ordinal}` : props.label;
  const [translateX] = useState(() => new Animated.Value(0));
  // The Forget panel is anchored at the logical trailing edge, so RTL reveals
  // it from the left: the content moves right and the drag direction mirrors.
  const swipeOffset = I18nManager.isRTL ? SWIPE_ACTION_WIDTH : -SWIPE_ACTION_WIDTH;
  const offsetRef = useRef(0);
  const startOffsetRef = useRef(0);
  const swipingRef = useRef(false);
  const startedRef = useRef<object | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a changed presentation resets the held swipe before the next gesture
  useLayoutEffect(() => {
    startedRef.current = null;
    swipingRef.current = false;
    startOffsetRef.current = 0;
    offsetRef.current = 0;
    translateX.stopAnimation?.();
    translateX.setValue(0);
    // oxlint-disable-next-line react/exhaustive-effect-dependencies -- presentation is the reset trigger, not a value read here
  }, [props.presentation, translateX]);

  const settle = useCallback(
    (value: number) => {
      offsetRef.current = value;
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- settles the row's native swipe offset when the parent opens or closes it
  useEffect(() => {
    settle(props.open ? swipeOffset : 0);
  }, [props.open, settle, swipeOffset]);

  const finishSwipe = () => {
    if (startedRef.current !== props.presentation) return;
    startedRef.current = null;
    if (!props.maySwipe()) {
      settle(0);
      return;
    }
    const shouldOpen = Math.abs(offsetRef.current) >= SWIPE_OPEN_THRESHOLD;
    settle(shouldOpen ? swipeOffset : 0);
    // Releasing only reveals the action. It never forgets.
    if (shouldOpen) props.onOpen();
    else props.onClose();
  };

  // Always enabled: a row that cannot swipe (a Network Mac has no Forget)
  // still has to cancel its press on a drag, so the gesture must see the touch.
  /* oxlint-disable react/refs -- the gesture callbacks run on touch events after render; the refs only hold the swipe in progress */
  // oxlint-disable-next-line react/capitalized-calls -- Gesture.Pan is a gesture factory, not a React component.
  const pan = Gesture.Pan()
    // Horizontal intent only: a vertical drag stays with the scroll view.
    .activeOffsetX([-10, 10])
    .failOffsetY([-10, 10])
    .runOnJS(true)
    .onBegin(() => {
      // A new touch clears the last swipe's press guard before the Pressable
      // can see it; the guard then stays set until this touch ends.
      swipingRef.current = false;
      if (!props.maySwipe()) return;
      startedRef.current = props.presentation;
      startOffsetRef.current = offsetRef.current;
    })
    .onStart(() => {
      // Only a real horizontal drag blocks the row's press. A tap must still
      // reach the Pressable, so this cannot live in onBegin. The guard is set
      // for every drag, removable or not.
      swipingRef.current = true;
      if (startedRef.current !== props.presentation || !props.maySwipe()) return;
    })
    .onUpdate((event) => {
      if (startedRef.current !== props.presentation || !props.maySwipe()) return;
      const next =
        swipeOffset < 0
          ? Math.min(0, Math.max(swipeOffset, startOffsetRef.current + event.translationX))
          : Math.max(0, Math.min(swipeOffset, startOffsetRef.current + event.translationX));
      offsetRef.current = next;
      translateX.setValue(next);
    })
    // Runs on release and on cancellation, so an aborted swipe settles instead
    // of leaving the row half open or the press held.
    .onFinalize(() => finishSwipe());
  /* oxlint-enable react/refs */

  // A drag owns the release of the touch that began it, so a press with a
  // press-in behind it is dropped while the guard is set. Keyboard and
  // screen-reader activation has no touch to own and also retires the guard so
  // it cannot outlive the drag.
  const claimPress = (fromTouch: boolean) => {
    if (fromTouch) return !swipingRef.current;
    swipingRef.current = false;
    return true;
  };

  const pressRow = (fromTouch: boolean) => {
    if (!claimPress(fromTouch)) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    if (props.onSelect) {
      props.onSelect();
      return;
    }
    if (!props.canView) return;
    if (props.tab === "windows") props.onViewWindow();
    else props.onViewScreen();
  };
  const pressFavorite = (fromTouch: boolean) => {
    if (!claimPress(fromTouch)) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    props.onToggleFavorite?.(props.row);
  };
  // Card actions honour the same swipe guard as the row itself.
  const guarded = (run: () => void) => (fromTouch: boolean) => {
    if (!claimPress(fromTouch)) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    run();
  };

  // Every press names the tab, the action and the exact Mac revision it began
  // on, so a release can be matched against the touch that startedRef it.
  const actionToken = (action: string) => `${props.tab}|${action}|${rowKey(props.row)}`;
  const rowPress = usePressIntent(actionToken("row"), pressRow);

  const saved = props.row.state === "saved";
  const busy = useMacBusy(props.row.macId);
  const onlineNow = isOnlineNow(props.row, props.onlinePeers);
  const status = saved
    ? busy
      ? gt`Saved on this device · In use`
      : onlineNow
        ? gt`Saved on this device · Online now`
        : gt`Saved on this device`
    : props.row.source === "network"
      ? gt`Pair again to view.`
      : gt`Forget the old pairing on this device before pairing again.`;
  const networkNotice =
    props.row.source === "network" ? gt`Manage this Mac in AppShare Network.` : null;
  const unavailableNotice =
    saved && props.viewable === false ? gt`Viewing is unavailable in this build.` : null;
  const rowEnabled = props.canView || props.anyOpen;
  const primaryAction = busy
    ? gt`In use`
    : props.tab === "windows"
      ? gt`Choose a window`
      : gt`Start screen mirror`;
  const accessibleName = [
    props.canView ? primaryAction + " · " + spokenLabel : spokenLabel,
    networkNotice,
    unavailableNotice,
  ]
    .filter(Boolean)
    .join(" ");

  const accessibilityActions: PressableProps["accessibilityActions"] = [
    ...(props.canSendFiles && props.canView
      ? [{ name: "send-files", label: gt`Send files…` }]
      : []),
    ...(props.canRemove ? [{ name: "delete", label: gt`Forget` }] : []),
    ...(props.showActions ? [{ name: "more", label: gt`More actions` }] : []),
  ];
  const pressableProps: PressableProps = {
    accessibilityActions: accessibilityActions.length > 0 ? accessibilityActions : undefined,
    accessible: true,
    accessibilityLabel: accessibleName,
    accessibilityValue: { text: status },
    accessibilityRole: props.canView ? "button" : "text",
    accessibilityState: {
      busy,
      disabled: !rowEnabled && !props.canRemove && !props.showActions,
    },
    onAccessibilityAction: (event) => {
      if (props.canSendFiles && props.canView && event.nativeEvent.actionName === "send-files")
        props.onSendFiles(props.row);
      else if (props.canRemove && event.nativeEvent.actionName === "delete") props.onForget(true);
      else if (props.showActions && event.nativeEvent.actionName === "more") props.onShowActions();
    },
    onLongPress: props.showActions ? props.onShowActions : undefined,
    onPressIn: rowEnabled ? rowPress.onPressIn : undefined,
    onPress: rowEnabled ? rowPress.onPress : undefined,
  };

  // Terminal needs a real transport as well as a viewable Mac; the star is a
  // display preference and stays available on its own.
  const canTerminal = props.canView && props.row.source !== "legacy";
  const favoriteTint =
    props.variant === "grid"
      ? props.favorite
        ? "#FFE3D8"
        : "rgba(255, 255, 255, 0.85)"
      : props.favorite
        ? props.palette.foreground
        : props.palette.muted;
  const actionTint = props.variant === "grid" ? "#ffffff" : props.palette.muted;

  const displayButton = props.canView ? (
    <SavedMacActionButton
      variant={props.variant}
      token={actionToken(props.tab === "windows" ? "display-screen" : "display-window")}
      label={
        busy ? gt`In use` : props.tab === "windows" ? gt`Mirror whole screen` : gt`Choose a window`
      }
      spokenLabel={spokenLabel}
      busy={busy}
      name={
        props.tab === "windows"
          ? { ios: "desktopcomputer", android: "desktop_windows" }
          : { ios: "macwindow", android: "window" }
      }
      tint={busy ? props.palette.muted : actionTint}
      onPress={guarded(props.tab === "windows" ? props.onViewScreen : props.onViewWindow)}
    />
  ) : null;

  const terminalButton = canTerminal ? (
    <SavedMacActionButton
      variant={props.variant}
      token={actionToken("terminal")}
      label={gt`Open Terminal`}
      spokenLabel={spokenLabel}
      name={{ ios: "terminal", android: "terminal" }}
      tint={actionTint}
      onPress={guarded(() => props.onOpenTerminal(props.row))}
    />
  ) : null;

  const favoriteButton =
    saved && props.onToggleFavorite ? (
      <SavedMacActionButton
        variant={props.variant}
        token={actionToken(props.favorite ? "unfavorite" : "favorite")}
        label={props.favorite ? gt`Remove from Favorites` : gt`Add to Favorites`}
        spokenLabel={spokenLabel}
        name={
          props.favorite
            ? { ios: "star.fill", android: "star" }
            : { ios: "star", android: "star_border" }
        }
        tint={favoriteTint}
        selected={props.favorite}
        onPress={pressFavorite}
      />
    ) : null;

  const actionCount = (displayButton ? 1 : 0) + (terminalButton ? 1 : 0) + (favoriteButton ? 1 : 0);
  const actionGroup =
    actionCount === 0 ? null : (
      <View
        pointerEvents="box-none"
        style={{ flexDirection: "row", alignItems: "center", gap: ACTION_GAP }}
      >
        {displayButton}
        {terminalButton}
        {favoriteButton}
      </View>
    );

  // A list row gives the text the width that is actually left: after the screen
  // insets and the Duo rail have already been applied to this container. The
  // artwork goes first, then the intact action group moves below the text.
  const actionGroupWidth =
    (displayButton ? actionTargetSize() : 0) +
    (terminalButton ? actionTargetSize() : 0) +
    (favoriteButton ? STAR_TARGET : 0) +
    ACTION_GAP * Math.max(0, actionCount - 1);
  const measuredWidth = props.availableWidth ?? 0;
  const fitsBeside = (extra: number) =>
    measuredWidth === 0 ||
    measuredWidth >= LIST_ROW_INSET + extra + LIST_TEXT_FLOOR + actionGroupWidth;
  const showArtwork = !props.dense && fitsBeside(ARTWORK_WIDTH + ARTWORK_GAP);
  const actionsBelow = measuredWidth > 0 && !fitsBeside(0);

  const trash = props.canRemove ? (
    <View style={{ position: "absolute", top: 0, bottom: 0, end: 0, width: SWIPE_ACTION_WIDTH }}>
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
        ref={props.rowRef}
        style={[
          {
            position: "relative",
            backgroundColor: props.palette.background,
            ...(props.selected ? { borderLeftWidth: 4, borderLeftColor: SELECTED_ACCENT } : null),
          },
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
                {showArtwork ? (
                  <DeviceArtwork
                    style={{
                      width: ARTWORK_WIDTH,
                      height: 55,
                      borderRadius: 8,
                      overflow: "hidden",
                      flexShrink: 0,
                    }}
                  />
                ) : null}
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
              {actionsBelow ? null : actionGroup}
            </View>
            {actionsBelow ? (
              <View
                style={{
                  flexDirection: "row",
                  justifyContent: "flex-end",
                  paddingHorizontal: 8,
                  paddingBottom: 8,
                }}
              >
                {actionGroup}
              </View>
            ) : null}
          </Animated.View>
        </GestureDetector>
      </View>
    );
  }

  const detail = [networkNotice, unavailableNotice].filter(Boolean).join(" ");
  // A grid tile is text over the artwork, so an accessibility size has to win
  // over the fixed aspect ratio: drop the clamps and let the card grow with the
  // caption. List rows keep their own dense rules.
  const accessibleGrid = props.dense;
  const captionMinHeight = props.cardWidth
    ? Math.round(((props.cardWidth * 2) / 3) * 0.27)
    : undefined;
  return (
    <View
      ref={props.rowRef}
      style={{
        width: props.cardWidth ?? "100%",
        minHeight: props.cardWidth ? Math.round((props.cardWidth * 2) / 3) : 180,
        borderRadius: 12,
        overflow: "hidden",
        borderWidth: props.selected ? 2 : 1,
        borderColor: props.selected ? SELECTED_ACCENT : props.palette.hairline,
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
              paddingRight: 10,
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
              <View
                style={{
                  minWidth: 0,
                  flexDirection: "row",
                  alignItems: "baseline",
                  flexWrap: accessibleGrid ? "wrap" : "nowrap",
                  gap: 4,
                }}
              >
                <Text
                  numberOfLines={accessibleGrid ? undefined : props.dense ? 3 : 2}
                  ellipsizeMode={accessibleGrid ? undefined : "middle"}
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
                numberOfLines={accessibleGrid ? undefined : props.dense ? 4 : 2}
                style={{ fontSize: 13, color: "rgba(255, 255, 255, 0.88)" }}
              >
                {status}
              </Text>
              {detail ? <Text style={{ color: "#ffffff", fontSize: 13 }}>{detail}</Text> : null}
            </View>
          </View>
          {actionGroup ? (
            <View
              pointerEvents="box-none"
              style={{
                position: "absolute",
                top: Platform.OS === "android" ? 0 : 2,
                end: 2,
                flexDirection: "row",
                alignItems: "center",
                gap: ACTION_GAP,
                padding: 2,
                borderRadius: 999,
                // The artwork under the band is arbitrary; the buttons keep a
                // dark backing so every glyph stays legible.
                backgroundColor: "rgba(0, 0, 0, 0.55)",
              }}
            >
              {actionGroup}
            </View>
          ) : null}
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
        numberOfLines={2}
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
  /** Focus lands here when the last Favorites row disappears. */
  readonly messageRef?: (node: ComponentRef<typeof View> | null) => void;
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
      <View
        ref={props.messageRef}
        accessible
        accessibilityRole="text"
        focusable
        style={{ alignSelf: "stretch" }}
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
      </View>
      {trimmedQuery && props.onClearQuery ? (
        <View style={{ marginTop: 12, alignItems: "flex-start" }}>
          <Button label={gt`Clear search`} tone="secondary" onPress={props.onClearQuery} />
        </View>
      ) : null}
    </View>
  );
}

/**
 * The split's detail column: the selected Mac, then every way into it. The
 * screen and the windows are both offered so the column answers either press.
 */
function SavedMacDetail(props: {
  readonly row: Row;
  readonly label: string;
  readonly ordinal: string | null;
  readonly tab: SavedMacsTab;
  readonly favorite: boolean;
  readonly onlinePeers: ReadonlySet<string> | null;
  readonly canView: boolean;
  readonly canRemove: boolean;
  readonly canSendFiles: boolean;
  readonly viewable: boolean | null;
  readonly palette: SavedMacsPalette;
  readonly onViewScreen: () => void;
  readonly onViewWindow: () => void;
  readonly onOpenTerminal: () => void;
  readonly onSendFiles: () => void;
  readonly onToggleFavorite?: () => void;
  readonly onForget: () => void;
}) {
  const gt = useGT();
  const saved = props.row.state === "saved";
  const status = saved
    ? isOnlineNow(props.row, props.onlinePeers)
      ? gt`Saved on this device · Online now`
      : gt`Saved on this device`
    : props.row.source === "network"
      ? gt`Pair again to view.`
      : gt`Forget the old pairing on this device before pairing again.`;
  const networkNotice =
    props.row.source === "network" ? gt`Manage this Mac in AppShare Network.` : null;
  const unavailableNotice =
    saved && props.viewable === false ? gt`Viewing is unavailable in this build.` : null;
  const canTerminal = props.canView && props.row.source !== "legacy";
  return (
    <View
      style={{
        gap: 14,
        borderRadius: 14,
        borderWidth: 1,
        borderColor: props.palette.hairline,
        backgroundColor: props.palette.background,
        padding: 16,
      }}
    >
      <DeviceArtwork
        style={{ width: "100%", aspectRatio: 3 / 2, borderRadius: 10, overflow: "hidden" }}
      />
      <View style={{ gap: 3 }}>
        <Text
          numberOfLines={2}
          style={{ fontSize: 20, fontWeight: "700", color: props.palette.foreground }}
        >
          {props.ordinal ? `${props.label} · ${props.ordinal}` : props.label}
        </Text>
        <Text style={{ fontSize: 14, color: props.palette.muted }}>{status}</Text>
        {networkNotice ? (
          <Text style={{ fontSize: 14, color: props.palette.muted }}>{networkNotice}</Text>
        ) : null}
        {unavailableNotice ? (
          <Text style={{ fontSize: 14, color: props.palette.muted }}>{unavailableNotice}</Text>
        ) : null}
      </View>
      {props.canView ? (
        <View style={{ gap: 8 }}>
          <Text
            accessibilityRole="header"
            style={{
              fontSize: 13,
              fontWeight: "700",
              textTransform: "uppercase",
              color: props.palette.muted,
            }}
          >
            {gt`Windows`}
          </Text>
          <Button
            fullWidth
            icon={props.tab === "windows" ? "macwindow" : "desktopcomputer"}
            label={props.tab === "windows" ? gt`Choose a window` : gt`Start screen mirror`}
            onPress={props.tab === "windows" ? props.onViewWindow : props.onViewScreen}
          />
          <Button
            fullWidth
            tone="secondary"
            icon={props.tab === "windows" ? "desktopcomputer" : "macwindow"}
            label={props.tab === "windows" ? gt`Mirror whole screen` : gt`Choose a window`}
            onPress={props.tab === "windows" ? props.onViewScreen : props.onViewWindow}
          />
        </View>
      ) : null}
      <View style={{ gap: 8 }}>
        {canTerminal ? (
          <Button
            fullWidth
            tone="secondary"
            icon="terminal"
            label={gt`Open Terminal`}
            onPress={props.onOpenTerminal}
          />
        ) : null}
        {props.canView && props.canSendFiles ? (
          <Button
            fullWidth
            tone="secondary"
            icon="square.and.arrow.up"
            label={gt`Send files…`}
            onPress={props.onSendFiles}
          />
        ) : null}
        {saved && props.onToggleFavorite ? (
          <Button
            fullWidth
            tone="secondary"
            icon={props.favorite ? "star.fill" : "star"}
            label={props.favorite ? gt`Remove from Favorites` : gt`Add to Favorites`}
            onPress={props.onToggleFavorite}
          />
        ) : null}
        {props.canRemove ? (
          <Button
            fullWidth
            tone="danger"
            icon="trash"
            label={gt`Forget`}
            onPress={props.onForget}
          />
        ) : null}
      </View>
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
  readonly onlinePeers: ReadonlySet<string> | null;
  readonly onOpen: (row: Row) => void;
  readonly onClose: (row: Row) => void;
  readonly onDismiss: (row: Row) => void;
  readonly onViewScreen: (row: Row) => void;
  readonly onViewWindow: (row: Row) => void;
  readonly onOpenTerminal: (row: Row) => void;
  readonly onSendFiles: (row: Row) => void;
  readonly canSendFiles: boolean;
  readonly onToggleFavorite?: (row: Row) => void;
  readonly onForget: (row: Row, label: string, accessible: boolean) => void;
  readonly onClearQuery?: () => void;
}) {
  const gt = useGT();
  const { themeAppearance } = useAppearancePreferences();
  const palette = paletteFor(themeAppearance === "dark");
  const { fontScale, width: windowWidth, height: windowHeight } = useWindowDimensions();
  // At accessibility sizes the text slot is the scarce space: the artwork is
  // decorative, so it goes first and the name, status and ordinal keep room.
  const dense = fontScale >= 1.5;
  const [measuredWidth, setMeasuredWidth] = useState(0);
  const columns = savedMacsGridColumns({
    availableWidth: measuredWidth,
    cardCount: props.filtered.length,
    layout: props.layout,
    maxColumns: windowWidth < SAVED_MACS_COMPACT_MAX_WIDTH ? 1 : undefined,
  });
  const cardWidth = savedMacsCardWidth(measuredWidth, columns);
  // Regular width keeps the Mac list and the selected Mac's detail side by
  // side, the way the system split does; a phone stays one column.
  const split = isSavedMacsSplitWidth({ width: windowWidth, height: windowHeight });
  // A selection belongs to the presentation it was made in: a tab, search or
  // layout change drops it instead of letting the detail outlive its row.
  const [selection, setSelection] = useState<{
    readonly presentation: object;
    readonly key: string;
  } | null>(null);
  const selectedKey = selection?.presentation === props.presentation ? selection.key : null;
  const selectedRow =
    split && selectedKey !== null
      ? (props.filtered.find((row) => rowKey(row) === selectedKey) ?? null)
      : null;

  const rowNodesRef = useRef(new Map<string, ComponentRef<typeof View> | null>());
  const emptyMessageRef = useRef<ComponentRef<typeof View> | null>(null);
  const pendingFocusRef = useRef<{ readonly removed: string; readonly target: string } | null>(
    null,
  );
  const [actionMenu, setActionMenu] = useState<{
    readonly row: Row;
    readonly presentation: object;
  } | null>(null);
  // A menu belongs to the presentation it opened in: a tab, search or list
  // change retires it instead of letting it act on a row that is gone.
  const actionRow =
    actionMenu !== null && actionMenu.presentation === props.presentation ? actionMenu.row : null;
  const actionKey = actionRow ? rowKey(actionRow) : null;

  const closeActions = useCallback(() => {
    setActionMenu(null);
    if (actionKey === null) return;
    const node = rowNodesRef.current.get(actionKey);
    if (!node || typeof findNodeHandle !== "function") return;
    const tag = findNodeHandle(node);
    if (typeof tag === "number" && typeof AccessibilityInfo.setAccessibilityFocus === "function") {
      AccessibilityInfo.setAccessibilityFocus(tag);
    }
  }, [actionKey]);

  // React does not move native focus when the pressed star removes its row.
  // Once Favorites really drops that row, hand focus to the next row, the
  // previous one, or the empty message instead of leaving it nowhere.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- moves native accessibility focus after the list changes
  useLayoutEffect(() => {
    const pending = pendingFocusRef.current;
    if (pending === null) return;
    pendingFocusRef.current = null;
    if (props.filtered.some((row) => rowKey(row) === pending.removed)) return;
    const node =
      pending.target === "empty"
        ? emptyMessageRef.current
        : rowNodesRef.current.get(pending.target);
    if (!node || typeof findNodeHandle !== "function") return;
    try {
      const tag = findNodeHandle(node);
      if (
        typeof tag === "number" &&
        typeof AccessibilityInfo.setAccessibilityFocus === "function"
      ) {
        AccessibilityInfo.setAccessibilityFocus(tag);
      }
    } catch {
      // Best effort: the list still changes when focus cannot move.
    }
  }, [props.filtered]);

  const toggleFavorite = (row: Row) => {
    if (props.tab === "favorites" && props.favorites.has(deviceFavoriteKey(row))) {
      const removed = rowKey(row);
      const index = props.filtered.findIndex((candidate) => rowKey(candidate) === removed);
      const neighbor = props.filtered[index + 1] ?? props.filtered[index - 1] ?? null;
      pendingFocusRef.current = { removed, target: neighbor ? rowKey(neighbor) : "empty" };
    }
    props.onToggleFavorite?.(row);
  };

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
  const fullLabelOf = (row: Row) => {
    const identity = labels.get(row.macId);
    const label = identity?.name ?? row.name;
    return identity?.ordinal ? `${label} · ${identity.ordinal}` : label;
  };

  // Every way in the row has, in the same order and with the same guards as
  // the inline buttons and the swipe. Forget keeps its confirmation.
  const actionsFor = (row: Row, fullLabel: string): SavedMacMenuAction[] => {
    const actions: SavedMacMenuAction[] = [];
    const canView = props.viewable === true && row.state === "saved";
    if (canView) {
      actions.push({
        id: "primary",
        label: isMacBusy(row.macId)
          ? gt`In use`
          : props.tab === "windows"
            ? gt`Choose a window`
            : gt`Start screen mirror`,
        run: () => (props.tab === "windows" ? props.onViewWindow(row) : props.onViewScreen(row)),
      });
      // The alternate display action is the row's other visible button, so it
      // is always on screen when it applies and the menu does not repeat it.
      if (row.source !== "legacy") {
        actions.push({
          id: "terminal",
          label: gt`Open Terminal`,
          run: () => props.onOpenTerminal(row),
        });
        if (props.canSendFiles) {
          actions.push({
            id: "send-files",
            label: gt`Send files…`,
            run: () => props.onSendFiles(row),
          });
        }
      }
    }
    if (row.state === "saved" && props.onToggleFavorite) {
      actions.push({
        id: "favorite",
        label: props.favorites.has(deviceFavoriteKey(row))
          ? gt`Remove from Favorites`
          : gt`Add to Favorites`,
        run: () => toggleFavorite(row),
      });
    }
    if (row.source !== "network") {
      actions.push({
        id: "forget",
        label: gt`Forget`,
        destructive: true,
        run: () => props.onForget(row, fullLabel, true),
      });
    }
    return actions;
  };

  const renderRow = (row: Row, index: number) => {
    const key = rowKey(row);
    const identity = labels.get(row.macId);
    const label = identity?.name ?? row.name;
    const ordinal = identity?.ordinal ?? null;
    const fullLabel = fullLabelOf(row);
    const actions = actionsFor(row, fullLabel);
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
        availableWidth={props.layout === "list" ? measuredWidth : undefined}
        rowRef={(node) => {
          if (node) rowNodesRef.current.set(key, node);
          else rowNodesRef.current.delete(key);
        }}
        separated={props.layout === "list" && index > 0}
        canView={props.viewable === true && row.state === "saved"}
        canRemove={row.source !== "network"}
        canSendFiles={props.canSendFiles}
        viewable={props.viewable}
        reduceMotion={props.reduceMotion}
        open={props.openKey === key}
        anyOpen={props.openKey !== null}
        selected={split && selectedKey === key}
        onSelect={
          split
            ? () => {
                if (!props.eligible(row)) return;
                setSelection({ presentation: props.presentation, key });
              }
            : undefined
        }
        palette={palette}
        favorite={props.favorites.has(deviceFavoriteKey(row))}
        onlinePeers={props.onlinePeers}
        presentation={props.presentation}
        maySwipe={() => props.eligible(row) && row.source !== "network"}
        onToggleFavorite={props.onToggleFavorite ? toggleFavorite : undefined}
        onOpenTerminal={props.onOpenTerminal}
        onSendFiles={() => props.onSendFiles(row)}
        onOpen={() => props.onOpen(row)}
        onClose={() => props.onClose(row)}
        onDismiss={() => props.onDismiss(row)}
        onViewScreen={() => props.onViewScreen(row)}
        onViewWindow={() => props.onViewWindow(row)}
        onForget={(accessible) => props.onForget(row, fullLabel, accessible)}
        showActions={actions.length > 0}
        onShowActions={() => {
          if (!props.eligible(row)) return;
          props.onDismiss(row);
          setActionMenu({ row, presentation: props.presentation });
        }}
      />
    );
  };

  // oxlint-disable-next-line react/refs -- renderRow only stores row nodes from ref callbacks, which React calls after mount
  const renderedRows = props.filtered.map(renderRow);
  // oxlint-disable-next-line react/refs -- the menu actions run on press; the row-node ref is read then, not here
  const actionItems = actionRow ? actionsFor(actionRow, fullLabelOf(actionRow)) : [];

  const collection =
    props.filtered.length === 0 ? (
      <SavedMacsFilteredEmpty
        tab={props.tab}
        query={props.query}
        onClearQuery={props.onClearQuery}
        messageRef={(node) => {
          emptyMessageRef.current = node;
        }}
      />
    ) : props.layout === "list" ? (
      <View
        onLayout={(event: LayoutChangeEvent) => setMeasuredWidth(event.nativeEvent.layout.width)}
        style={{ overflow: "hidden", backgroundColor: palette.background }}
      >
        {renderedRows}
      </View>
    ) : (
      <View
        onLayout={(event: LayoutChangeEvent) => setMeasuredWidth(event.nativeEvent.layout.width)}
        style={{
          flexDirection: "row",
          flexWrap: "wrap",
          gap: SAVED_MACS_GRID_GAP,
          marginHorizontal: 6,
        }}
      >
        {renderedRows}
      </View>
    );

  const detail = selectedRow ? (
    <SavedMacDetail
      row={selectedRow}
      label={labels.get(selectedRow.macId)?.name ?? selectedRow.name}
      ordinal={labels.get(selectedRow.macId)?.ordinal ?? null}
      tab={props.tab}
      favorite={props.favorites.has(deviceFavoriteKey(selectedRow))}
      onlinePeers={props.onlinePeers}
      canView={props.viewable === true && selectedRow.state === "saved"}
      canRemove={selectedRow.source !== "network"}
      canSendFiles={props.canSendFiles}
      viewable={props.viewable}
      palette={palette}
      onViewScreen={() => props.onViewScreen(selectedRow)}
      onViewWindow={() => props.onViewWindow(selectedRow)}
      onOpenTerminal={() => props.onOpenTerminal(selectedRow)}
      onSendFiles={() => props.onSendFiles(selectedRow)}
      onToggleFavorite={props.onToggleFavorite ? () => toggleFavorite(selectedRow) : undefined}
      onForget={() => props.onForget(selectedRow, fullLabelOf(selectedRow), true)}
    />
  ) : (
    <View
      style={{
        borderRadius: 14,
        borderWidth: 1,
        borderStyle: "dashed",
        borderColor: palette.hairline,
        padding: 16,
      }}
    >
      <Text style={{ fontSize: 14, color: palette.muted }}>
        {props.tab === "windows"
          ? gt`Select a Mac to choose one of its windows.`
          : gt`Select a Mac to see its details.`}
      </Text>
    </View>
  );

  return (
    <View style={{ gap: 12 }}>
      {split ? (
        <View
          style={{
            flexDirection: "row",
            gap: SAVED_MACS_GRID_GAP,
            alignItems: "flex-start",
          }}
        >
          <View style={{ flex: 1, minWidth: 0 }}>{collection}</View>
          <View style={{ flex: 1, minWidth: 0 }}>{detail}</View>
        </View>
      ) : (
        collection
      )}
      {actionRow ? (
        <SavedMacActionsMenu
          label={fullLabelOf(actionRow)}
          actions={actionItems}
          palette={palette}
          onClose={closeActions}
        />
      ) : null}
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
  const [onlinePeers, setOnlinePeers] = useState<ReadonlySet<string> | null>(null);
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

  // The notice is a live region on Android; iOS ignores it, so announce a new
  // one once there. The row it is about has already changed underneath.
  const announcedNotice = useRef<string | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- iOS ignores live regions, so a new notice is announced once here
  useEffect(() => {
    if (!notice) {
      announcedNotice.current = null;
      return;
    }
    if (announcedNotice.current === notice) return;
    announcedNotice.current = notice;
    if (Platform.OS !== "ios" || !active()) return;
    AccessibilityInfo.announceForAccessibility(notice);
  }, [notice, active]);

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
  // A build without openHomeFiles gets no dead Send files entry.
  const sendable = isSendFilesAvailable();
  // Pairing is available through either route: local Wi-Fi or the AppShare
  // Network scanner. The empty state otherwise leads with one instruction
  // and Add Mac; the checklist is recovery and shows only when a step
  // actually needs action.
  const pairingAvailable = home.isHomePairingAvailable() || canScanPairingCode();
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the ref in step with the latest callback instead of re-subscribing
  useLayoutEffect(() => {
    reconcile.current = onReconcileFavorites;
  }, [onReconcileFavorites]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire stale gestures before input reaches a different view
  useLayoutEffect(() => {
    committed.current = presentation;
    confirming.current = null;
    // oxlint-disable-next-line react/set-state-in-effect -- closing the revealed row is the point of retiring a presentation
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

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a refresh version asks native storage to be read again
  useLayoutEffect(refresh, [refresh, refreshVersion]);

  // After a process death only this list can say which Mirror was left: one
  // saved-state read per mount, resumed while the Mac's hold lasts. A normal
  // exit already cleared it, so nothing redials then.
  const heldChecked = useRef(false);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- one saved-state read answers which Mirror a dead process left
  useEffect(() => {
    if (heldChecked.current || viewable !== true || snapshot?.status !== "ready" || !active()) {
      return;
    }
    heldChecked.current = true;
    void loadHeldMirrorSession().then((held) => {
      if (held === null) return;
      void clearHeldMirrorSession();
      if (!heldMirrorSessionLive(held, Date.now()) || !active()) return;
      const row = rows.find(
        (candidate) => candidate.macId === held.macId && candidate.state === "saved",
      );
      if (row === undefined) return;
      if (held.window !== null) {
        rememberWindow(row.macId, {
          id: held.window.choiceId,
          app: held.window.app,
          title: held.window.title,
        });
      }
      const selection = beginView(row, held.intent);
      consumeView(selection);
      navigation.navigate("Mirror", { selection, resume: true });
    });
  }, [rows, snapshot, viewable, active, navigation]);

  const hasPeer = rows.some((row) => row.peer !== undefined);

  // Presence is a local read, not a push: one status read when the list
  // becomes usable, then every 15 s only while it stays focused, the app is
  // active and a row has a peer. A reply that outlives blur, background or a
  // newer read is dropped; a failed read or a stopped engine clears the claim.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the engine's peer list is external state read on a timer
  useEffect(() => {
    if (!hasPeer) {
      // oxlint-disable-next-line react/set-state-in-effect -- no peer left means no online claim to keep
      setOnlinePeers(null);
      return;
    }
    let live = true;
    let reading = false;
    let request = 0;
    const read = async () => {
      if (!live || reading || !active()) return;
      reading = true;
      const mine = ++request;
      let online: ReadonlySet<string> | null = null;
      try {
        online = await readSavedMacPeers();
      } catch {
        online = null;
      }
      reading = false;
      if (!live || mine !== request || !active()) return;
      setOnlinePeers(online);
    };
    void read();
    const timer = setInterval(() => void read(), 15_000);
    return () => {
      live = false;
      request += 1;
      clearInterval(timer);
    };
  }, [active, hasPeer]);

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

  function sendFiles(row: Row) {
    if (!available(row) || !isSendFilesAvailable()) return;
    invalidate();
    navigation.navigate("SendFiles", { selection: beginSend(row) });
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
        // even if a blur retires this prompt mid-await; only `forgotten` clears
        // them, and the write goes through the reactive preferences command so
        // the Mirror screen sees it. A save failure surfaces in the notice.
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
          {/* Recovery only: the empty state otherwise leads with one instruction
            and Add Mac. Starting discovery here could prompt for Local Network
            access, so discovery-dependent steps stay pending until pairing
            observes them; only a blocked step earns this checklist. */}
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
            onlinePeers={onlinePeers}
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
            onSendFiles={sendFiles}
            canSendFiles={sendable}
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
