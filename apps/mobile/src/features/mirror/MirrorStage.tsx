/**
 * The Mirror stage: full-window letterbox, picture slot, deck slot, control
 * capsule, display popover and posture observers — the tree from the design
 * receipt, drawn with AppShare's own tokens.
 *
 * Gesture ownership: the stage is `pointerEvents="box-none"` so only drawn
 * chrome takes touches; everything else goes to the native view, which owns
 * pinch and input (contract §1 rule 7). The capsule never sits within 16pt
 * of the bottom system gesture area (`bottom >= max(safe.bottom, 12) + 12`).
 *
 * Round 2: the route owns Back lifecycle while its session is live — the
 * iOS edge swipe is disabled on this screen (it would steal one-finger Mac
 * drags), and any navigation away passes the same scoped Disconnect
 * confirmation. An already closed, failed or replaced session never blocks
 * escape. The picture and Fit unmount when the share is not active; closed
 * and ended states show a reason with an exit action.
 */

import { msg, useGT, useMessages } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useReducer,
  useRef,
  useState,
} from "react";
import {
  AccessibilityInfo,
  ActivityIndicator,
  Animated,
  AppState,
  BackHandler,
  findNodeHandle,
  Platform,
  Pressable,
  ScrollView,
  View,
  useWindowDimensions,
  type ViewStyle,
} from "react-native";
import type { ElementRef } from "react";
import { useNavigation } from "@react-navigation/native";
import Constants from "expo-constants";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AndroidHingeObserver, type Hinge } from "../../native/AndroidHingeObserver";
import { NativeLayoutObserver } from "../../native/NativeLayoutObserver";
import { MOBILE_SHAPE } from "../../lib/designTokens";
import { mirrorFrameRateCap } from "../../lib/mirrorFrameRate";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { SymbolView } from "../../components/ui/AppSymbol";
import * as Dialog from "../../components/ui/Dialog";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { getOptionalAppShareMirrorView } from "../../../modules/appshare-mirror/src/index.ts";
import type { MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import type { ViewIntent } from "../connection/savedMacs";
import { readLocalNetworkAccess } from "../../connection/homePairing";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { isConnectionActionable } from "./mirrorGuards.ts";
import {
  MIRROR_CAPSULE_HEIGHT,
  MIRROR_CAPSULE_IDLE_MS,
  MIRROR_DOCKED_TOP_PAD,
} from "./MirrorControlCapsule";
import { MirrorControlRail } from "./MirrorControlRail";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { MirrorZoomSwitch } from "./MirrorZoomSwitch";
import type { MirrorZoomMode } from "./mirrorZoomMode.ts";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { useMirrorKeyboard } from "./useMirrorKeyboard";
import {
  autoTuckAllowed,
  chromeReducer,
  INITIAL_CHROME_STATE,
  newCapsuleHoldOwner,
  type ChromeEnv,
} from "./mirrorChromePolicy.ts";
import {
  clipToInputDeck,
  deriveControlRail,
  deriveMirrorLayout,
  derivePopoverSlot,
  deriveRailContent,
  isDeckPanelReachable,
  type MirrorRect,
} from "./mirrorLayout.ts";
import {
  capsuleSpacesModel,
  isSpaceOwnership,
  type MirrorSpaceAdmission,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";
import {
  describeCloseGuidance,
  disconnectConfirmation,
  describeCloseReason,
  describeShareEndReason,
  macRecoveryReason,
  mirrorStatusCopy,
} from "./mirrorCopy";
import { mirrorStatusModel, pendingShareStatus } from "./mirrorStatusModel";
import { classifyMirrorProblem, type MirrorProblem } from "./mirrorDiagnosis";
import {
  beginOpening,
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
import { useMirrorPosture } from "./useMirrorPosture";
import { useMirrorZoomAccess } from "./mirrorZoomAccess.ts";
import { useMirrorDisconnectName } from "./useMirrorDisconnectName";
import { useMirrorSession } from "./useMirrorSession";

function useScreenReaderEnabled() {
  const [enabled, setEnabled] = useState<boolean | null>(null);
  useEffect(() => {
    let alive = true;
    void AccessibilityInfo.isScreenReaderEnabled().then(
      (value) => {
        if (alive) setEnabled((current) => current ?? value);
      },
      () => {
        if (alive) setEnabled((current) => current ?? false);
      },
    );
    const subscription = AccessibilityInfo.addEventListener("screenReaderChanged", setEnabled);
    return () => {
      alive = false;
      subscription.remove();
    };
  }, []);
  return enabled;
}

/**
 * The device's Local Network answer, read from the existing native getter and
 * refreshed only when the app returns (the person may have changed it in
 * Settings). It never asks for the permission.
 */
function useLocalNetworkAccess() {
  const [access, setAccess] = useState(readLocalNetworkAccess);
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "active") setAccess(readLocalNetworkAccess());
    });
    return () => subscription.remove();
  }, []);
  return access;
}

export function MirrorStage(props: {
  readonly macId: string;
  readonly revision: string;
  /** The saved-Mac press asked for this target; absent opens manual selection. */
  readonly intent?: ViewIntent | undefined;
  /** The app and route are in front; a session connects only then. */
  readonly active: boolean;
  /**
   * The route may keep its authorized session mounted. True through a
   * foreground interruption (`inactive`), false only on a real leave.
   */
  readonly foreground: boolean;
  readonly isRouteActive: () => boolean;
  readonly subscribeToRouteInactive: (retire: () => void) => () => void;
  readonly onClose: () => void;
  /**
   * Owner-bound Spaces handoff. Absent in this lane: no native input is
   * enabled, so the Spaces affordance stays hidden even when a host offers
   * desktops. The native owner admits the request; this callback only hands
   * it over.
   */
  readonly onSelectSpace?: (
    request: MirrorSpaceRequest,
  ) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
  /**
   * The Mac's remembered display for preselection in the Display card.
   * Selection only: the stage never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  /** Persist the last successfully shared display for this Mac. */
  readonly onRememberDisplay?: (macId: string, displayId: string) => void;
  /**
   * This device's remembered quality pick per row for this Mac, and how to
   * keep it. Selection only: nothing is sent when the card opens, and a pick
   * is remembered only after the Mac confirms it.
   */
  readonly rememberedQuality?: MirrorQualityMemory;
  readonly onRememberQuality?: (
    macId: string,
    field: "maxFPS" | "captureScale",
    value: number | null,
  ) => void;
  /**
   * The gesture lane's trackpad deck, once its producer exists. The controls
   * rail and the Display card both plan around it; absent means no deck.
   */
  readonly inputDeck?: MirrorRect | null;
}) {
  const { width, height, fontScale } = useWindowDimensions();
  const { mirrorFrameRate } = useAppearancePreferences();
  const insets = useSafeAreaInsets();
  // One accepted keyboard state feeds the layout and the drawn lift together;
  // the reserved height holds the lifted slot until the hide settles.
  const {
    height: keyboardHeight,
    lift: keyboardLift,
    reservedHeight: keyboardReservedHeight,
  } = useMirrorKeyboard(insets.bottom);
  // A zero-height keyboard (hardware keyboard, empty accessory bar) needs no
  // rail pinned and blocks no tuck, so the accepted height is the visibility.
  const keyboardVisible = keyboardHeight > 0;
  const readerEnabled = useScreenReaderEnabled();
  const screenReader = readerEnabled === true;
  const localNetworkAccess = useLocalNetworkAccess();
  const navigation = useNavigation();

  const [localMetrics, setLocalMetrics] = useState<NativeLayoutMetrics | null>(null);
  /** Stage-space Android crease; null after a clear event, never stale. */
  const [androidHinge, setAndroidHinge] = useState<Hinge | null>(null);
  const hinge = useMirrorPosture(localMetrics, androidHinge);
  const [splitAtFold, setSplitAtFold] = useState(true);
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [chrome, dispatchChrome] = useReducer(chromeReducer, INITIAL_CHROME_STATE);
  /**
   * Laid-out capsule height: the popover anchor follows the real capsule,
   * which wraps past `MIRROR_CAPSULE_HEIGHT` at accessibility type sizes.
   */
  const [capsuleHeight, setCapsuleHeight] = useState(MIRROR_CAPSULE_HEIGHT);
  // Measured separately from the row: a column stacks the chips, and sharing
  // one measurement made the right slot oscillate right -> tuck -> right.
  const [columnHeight, setColumnHeight] = useState(MIRROR_CAPSULE_HEIGHT);
  /** The compact sheet opened from a handle that has no room for a column. */
  const [compactOpen, setCompactOpen] = useState(false);
  /** The compact exit surface opened by a long press on the tucked handle. */
  const [exitOpen, setExitOpen] = useState(false);
  const exitActionRef = useRef<ElementRef<typeof Pressable> | null>(null);
  const gt = useGT();
  const resolve = useMessages();
  const [notice, setNotice] = useState<string | null>(null);

  const session = useMirrorSession(
    props.macId,
    props.revision,
    props.active,
    props.isRouteActive,
    props.subscribeToRouteInactive,
    readerEnabled,
    AccessibilityInfo.announceForAccessibility,
    props.intent,
    props.foreground,
  );
  /** Getter-failure lines dismiss independently of action notices. */
  const [errorDismissed, setErrorDismissed] = useState(false);
  useEffect(() => {
    setErrorDismissed(false);
  }, [session.error]);
  const displayRef = useRef<ElementRef<typeof Pressable> | null>(null);
  /** The current popover opening; identity fences every older callback. */
  const openingRef = useRef<PopoverOpening | null>(null);
  /** The one pending focus restore, consumed when its frame is scheduled. */
  const pendingFocusRef = useRef<PopoverOpening | null>(null);
  /** Set synchronously on a successful owned disconnect: the one navigation
      that follows must not re-confirm, even before React updates. */
  const leavingRef = useRef(false);

  /**
   * The opening loses authority without a person dismissal: a blur, AppState
   * loss or owner change. The record keeps its id so a share already in
   * flight can still report its failure, but nothing may close or focus for it.
   */
  const retireOpening = useCallback(() => {
    const current = openingRef.current;
    if (current === null) return;
    openingRef.current = retire(current);
    pendingFocusRef.current = null;
    setPopoverOpen(false);
  }, []);

  // One token per opening: the session's own retireRouteFocus bumps the
  // generation on the same events, so the opening must retire with it rather
  // than stay live under a token that can no longer be true.
  useLayoutEffect(
    () =>
      props.subscribeToRouteInactive(() => {
        retireOpening();
      }),
    [props.subscribeToRouteInactive, retireOpening],
  );

  // The gesture lane's trackpad deck: the rail, the card and the docked panel
  // never cover it. The route passes it once a producer exists; absent is no deck.
  const trackpadDeck: MirrorRect | null = props.inputDeck ?? null;

  const layout = useMemo(
    () =>
      deriveMirrorLayout({
        window: { width, height },
        safeArea: {
          top: insets.top,
          bottom: insets.bottom,
          left: insets.left,
          right: insets.right,
        },
        hinge,
        screenReader,
        keyboardHeight,
        splitAtFold,
        // The deck plans around the capsule's real measured height, so a
        // wrapped capsule at accessibility sizes keeps its controls and the
        // panel clear of the hinge and the keyboard.
        dockedCapsule: { height: capsuleHeight, pad: MIRROR_DOCKED_TOP_PAD },
        inputDeck: trackpadDeck,
      }),
    [
      width,
      height,
      insets,
      hinge,
      screenReader,
      keyboardHeight,
      splitAtFold,
      capsuleHeight,
      trackpadDeck,
    ],
  );

  const actionable =
    session.connection !== null &&
    "owner" in session.connection &&
    session.connection.owner !== undefined &&
    isConnectionActionable(session.connection, props.macId);
  /** Current native owner: an opening captured under another one is retired. */
  const connectionOwner =
    session.connection !== null && "owner" in session.connection
      ? session.connection.owner
      : undefined;
  const foreignMac =
    session.connection !== null &&
    session.connection.phase !== "idle" &&
    session.connection.macId !== props.macId;
  // A native retry in flight is not a terminal close: its reason would read as
  // final and wake the manual Retry the retry owner already owns. Only an
  // explicit native fact counts, never a retryable-looking reason.
  const retrying =
    session.connection?.phase === "reconnecting" ||
    (session.connection?.phase === "closed" && session.connection.willRetry === true);
  const closedReason =
    session.connection?.phase === "closed" && !retrying
      ? (session.connection.reason ?? "closed")
      : null;
  const shareReason = session.share?.phase === "ended" ? (session.share.reason ?? "ended") : null;
  // A share that ended on the lock screen recovers the same way a closed one
  // does: the Mac holds no session for Retry to join until it is unlocked.
  const recovery =
    !foreignMac && !session.displaced
      ? (macRecoveryReason(closedReason) ?? (shareReason === "macLocked" ? "macLocked" : null))
      : null;
  // One next step under the title for closes that name one; foreign routes
  // get their own action line instead, and recovery keeps its own hint.
  const closeGuidance =
    !foreignMac && !session.displaced ? describeCloseGuidance(closedReason) : null;
  // A live route that still waits names the reason from the sources
  // publication the session holds — a locked or borrowed Mac, or a held
  // catalog offering nothing to watch. No publication (pre-offer getters,
  // a reconnect that cleared it) waits generically; a start already
  // admitted keeps its generic line in the model.
  const waitingSources = session.sourcePublication;
  const shareActive =
    session.share?.phase === "starting" ||
    session.share?.phase === "sharing" ||
    session.share?.phase === "switching";
  // Keep errors dismissible while an owned connection still has controls.
  const showChrome = props.active && actionable && !session.loading && !foreignMac;
  const bannerError = showChrome && session.error !== null && !errorDismissed;
  const showPicture = showChrome && shareActive && session.sources.unavailable === undefined;
  // A foreground interruption keeps the picture mounted: the view owns the
  // selected mode and zoom, and rebinding would reset both. A real background
  // retires the share. An unavailable source retires the picture so the
  // recovery panel is not covered.
  const mountPicture =
    shareActive &&
    actionable &&
    !session.loading &&
    !foreignMac &&
    props.foreground &&
    session.sources.unavailable === undefined;
  const zoom = useMirrorZoomAccess({
    macId: props.macId,
    owner: connectionOwner,
    generation: session.generation,
    busy: session.acting || session.disconnecting,
    windowShare: session.share?.phase === "sharing" && session.share.target === "window",
    captureToken: session.captureToken,
    isRouteActive: props.isRouteActive,
    subscribeToRouteInactive: props.subscribeToRouteInactive,
    setNotice,
  });
  const showFit = showPicture && zoom.fitAvailable;
  const waitingForWindow = !!session.pendingWindow;
  const MirrorView = useMemo(getOptionalAppShareMirrorView, []);
  /**
   * The capsule slot is free: no Display card and no window chooser owns it.
   * Outside that, every item stays in the row - the set never changes with
   * the grant or the fold - and only its disabled state changes.
   */
  const capsuleSlotFree = showChrome && !popoverOpen && !waitingForWindow;
  // The Keyboard switch folds into the capsule. It draws whenever the slot is
  // free and is disabled - never removed - while no live grant can act.
  const keyboardControl = capsuleSlotFree
    ? {
        checked: session.control.keyboardVisible,
        disabled:
          !showPicture ||
          MirrorView === null ||
          !zoom.mounted ||
          session.control.phase !== "active" ||
          !session.control.canToggleKeyboard,
        onToggle: () => {
          if (!mayBeginOpening(openingRef.current) || !props.isRouteActive()) return;
          if (session.control.phase !== "active" || !session.control.canToggleKeyboard) return;
          // The label and this intent come from one drawn visibility.
          void session.control.setKeyboard(!session.control.keyboardVisible).then((message) => {
            if (message !== null) setNotice(message);
          });
        },
      }
    : undefined;
  // The input-mode switch shares the capsule with Keyboard. One chip in every
  // state: without a full-display grant it states the native default (Direct
  // Touch), disabled. A press never asks for control again.
  const inputModeControlState = session.control.inputMode;
  const inputModeControl = capsuleSlotFree
    ? {
        mode: inputModeControlState?.mode ?? "directTouch",
        pending: inputModeControlState?.pending ?? false,
        disabled:
          !showPicture ||
          MirrorView === null ||
          inputModeControlState === null ||
          !inputModeControlState.canSelect,
        onSelect: (mode: MirrorInputMode) => {
          if (!mayBeginOpening(openingRef.current) || !props.isRouteActive()) return;
          if (inputModeControlState === null || !inputModeControlState.canSelect) return;
          void inputModeControlState.select(mode).then((message) => {
            if (message !== null) setNotice(message);
          });
        },
      }
    : undefined;
  // The compact key row lives in the Display card: it exists only on a live
  // control grant with the native HID tap path, and each press is fenced
  // again by the session's send path before anything reaches the Mac.
  const keyControl = session.control.keys;
  const keyRow =
    keyControl === null
      ? undefined
      : {
          disabled: keyControl.disabled,
          onPress: (usage: number) => {
            if (!props.isRouteActive()) return;
            void keyControl.send(usage).then((message) => {
              if (message !== null) setNotice(message);
            });
          },
        };
  const toolbarMaxWidth =
    layout.capsule.mode === "docked" && layout.deck !== null
      ? Math.max(0, Math.min(layout.capsule.maxWidth, layout.deck.controlsRect.width))
      : layout.capsule.maxWidth;

  // One docked controls rail, placed by measured geometry (never by device
  // name): a vertical crease gives the right screen a column under the status
  // pill; otherwise the row sits on the native edge (iPad top, Android
  // bottom); the fixed column and the handle remain the fallbacks.
  const railInput = {
    window: { width, height },
    safeArea: insets,
    hinge,
    keyboardHeight,
    pane: layout.pictureRect,
    picture: zoom.picture,
    zoom: zoom.scale,
    capsule: { height: capsuleHeight, width: Math.min(360, toolbarMaxWidth), columnHeight },
    inputDeck: trackpadDeck,
    // A tablet keeps 600 pt on its short side in both orientations, so the
    // edge never flips on rotation: iPad takes the top (the home indicator
    // owns the bottom), while phone panes keep the thumb row. Android keeps
    // the bottom its IME lift already handles.
    horizontalEdge:
      Platform.OS === "ios" && Math.min(width, height) >= 600
        ? ("top" as const)
        : ("bottom" as const),
    // iOS accepts 44, which fits strips where Android's 48 dp minimum cannot.
    tuckSize: Platform.OS === "android" ? 48 : 44,
  };
  const settledRail = deriveControlRail(railInput);
  const baseRail = deriveControlRail({ ...railInput, keyboardHeight: 0 });
  // A bottom rail rides the keyboard's own animation: its keyboard-free rect
  // plus the animated lift equals the settled rect exactly.
  const ridesKeyboard =
    settledRail.kind === "rail" &&
    settledRail.slot === "bottom" &&
    baseRail.kind === "rail" &&
    baseRail.slot === "bottom";
  // While the bottom row rides the IME the painted rail is `base + lift`. A
  // hide drops the height to 0 at once, so the picture keeps the lifted
  // reservation (the lift the hide started from) until its did settles: it must
  // never extend under a rail that is still on its way down.
  const reservedLift =
    keyboardReservedHeight > 0
      ? Math.min(0, -(keyboardReservedHeight - Math.max(0, insets.bottom)))
      : 0;
  const reservationRail =
    ridesKeyboard && reservedLift < 0
      ? { ...baseRail, rect: { ...baseRail.rect, y: baseRail.rect.y + reservedLift } }
      : settledRail;
  // In a tuck only the handle draws at rest; the full row is an explicit press.
  const tucked = settledRail.kind === "tuck";
  // A tuck never draws a bottom row over the Dock: the full controls open as a
  // safe column above the handle, or the person gets only the reachable handle.
  // The revealed column keeps the rail's one right edge: a fold never moves it.
  const tuckMaxWidth = Math.min(148, Math.max(48, width - insets.left - insets.right - 16));
  const tuckX = Math.max(insets.left + 8, width - insets.right - 8 - tuckMaxWidth);
  const tuckWidth = tuckMaxWidth;
  const tuckColumn: MirrorRect = clipToInputDeck(
    {
      x: tuckX,
      y: insets.top + 8,
      width: tuckWidth,
      // The column draws only as tall as its measured chips, bounded by the
      // space above the handle: claiming the whole side would leave the
      // Display sheet no room anywhere.
      height: Math.max(
        0,
        Math.min(Math.max(columnHeight, capsuleHeight), settledRail.rect.y - (insets.top + 8) - 8),
      ),
    },
    trackpadDeck,
  );
  // A column too short for one chip would replace the handle with nothing:
  // keep the accessible handle instead of an unusable control surface.
  const tuckUsable = tuckColumn.height >= 48;
  // When even one chip does not fit above the handle, the handle opens the
  // controls as a safe sheet instead of being a button without actions. Below
  // 48 pt the sheet cannot hold one target, so the handle stays the whole
  // surface rather than an invisible button.
  const compactSheetRect: MirrorRect = clipToInputDeck(
    {
      x: insets.left + 8,
      y: insets.top + 8,
      width: Math.max(0, width - insets.left - insets.right - 16),
      height: Math.max(
        0,
        Math.min(height - insets.bottom, height - keyboardHeight) - insets.top - 16,
      ),
    },
    trackpadDeck,
  );
  const drawCompactSheet =
    !exitOpen && tucked && !tuckUsable && compactOpen && compactSheetRect.height >= 48;
  const backLabel = gt`Back`;
  const disconnectLabel = resolve(msg("Disconnect"));
  // The exit surface draws in the same visible strip, never in the capsule's
  // column: a long press must reach Disconnect and Back even when no chip
  // fits. Its row sits at the end nearest the handle that summoned it.
  const exitRect = compactSheetRect;
  const exitAtEnd =
    settledRail.rect.y + settledRail.rect.height / 2 > exitRect.y + exitRect.height / 2;
  // One row of two targets plus its padding. When it fits, the menu hugs it and
  // an empty-picture tap falls through to the scrim that closes the surface;
  // only a strip too short or too narrow becomes the scroll surface.
  const EXIT_ROW_HEIGHT = 56;
  const EXIT_ROW_MIN_WIDTH = 220;
  const EXIT_ROW_MAX_WIDTH = 320;
  const exitRowWidth = Math.min(exitRect.width, EXIT_ROW_MAX_WIDTH);
  const exitHugs = exitRect.height >= EXIT_ROW_HEIGHT && exitRect.width >= EXIT_ROW_MIN_WIDTH;
  const handleCenterX = settledRail.rect.x + settledRail.rect.width / 2;
  const exitRowX =
    handleCenterX < exitRect.x + exitRect.width / 2
      ? exitRect.x
      : exitRect.x + exitRect.width - exitRowWidth;
  const exitRowY = exitAtEnd ? exitRect.y + exitRect.height - EXIT_ROW_HEIGHT : exitRect.y;
  // The sheet is the revealed section: it owns the controls rect while it
  // draws, so the capsule is never squeezed into the 48 pt handle box.
  const controlsRect: MirrorRect = drawCompactSheet
    ? compactSheetRect
    : tucked
      ? chrome.visible && tuckUsable
        ? tuckColumn
        : settledRail.rect
      : ridesKeyboard
        ? baseRail.rect
        : settledRail.rect;
  const controlsColumn = tucked
    ? chrome.visible && tuckUsable
    : settledRail.kind === "rail" && settledRail.column;
  // What the floating renderer actually draws: the revealed sheet is a real
  // bounded surface, not just a boolean gate over the 48 pt handle.
  const drawRect: MirrorRect = drawCompactSheet ? compactSheetRect : controlsRect;
  const drawColumn = drawCompactSheet ? true : controlsColumn;

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the compact sheet belongs to one chrome reveal
  useEffect(() => {
    if (!chrome.visible || !tucked || tuckUsable) setCompactOpen(false);
  }, [chrome.visible, tucked, tuckUsable]);
  // The exit surface belongs to a floating stage: a docked plan or a route
  // that stopped drawing chrome closes it rather than leaving a stray menu.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the surface is only valid while the stage draws floating chrome
  useEffect(() => {
    if (!showChrome || layout.capsule.mode !== "floating") setExitOpen(false);
  }, [showChrome, layout.capsule.mode]);
  // What the person actually sees at rest: the settled rail, the revealed
  // column or the compact sheet. The keyboard ride only changes the animation
  // origin, never this - the Display card must anchor to the visual position,
  // not the origin.
  const visualRail: MirrorRect = drawCompactSheet
    ? compactSheetRect
    : tucked && chrome.visible
      ? tuckColumn
      : settledRail.rect;
  const controlsLift = ridesKeyboard;
  // A column too short for one chip would replace the handle with nothing.
  const showCapsule =
    !exitOpen && (drawCompactSheet || (chrome.visible && (!tucked || tuckUsable)));
  // The docked rail reserves its edge, so the picture keeps the rest of the
  // pane and the two can never overlap. On a vertical crease the picture stays
  // on the far screen from the rail. The laptop/tabletop deck owns its own
  // layout and a tucked handle is not a rail, so both are left alone.
  const railContent: MirrorRect = (() => {
    if (!showCapsule || layout.capsule.mode !== "floating") return layout.pictureRect;
    return deriveRailContent(
      layout.pictureRect,
      reservationRail,
      hinge !== null && hinge.orientation === "vertical" ? hinge.rect.x : null,
    );
  })();
  /**
   * One gate for the switch's enabled state and every press: a picture that
   * can act and a linked native view. The switch itself stays drawn while the
   * capsule slot is free, disabled when this is false.
   */
  const zoomDrawable = showPicture && MirrorView !== null && zoom.mounted;

  /** The gates the pure tuck policy reads; a ref keeps hold callbacks current. */
  const chromeEnv = useMemo<ChromeEnv>(
    () => ({
      active: showChrome,
      floating: layout.capsule.mode === "floating",
      laptop: layout.posture === "laptop",
      idleMs: MIRROR_CAPSULE_IDLE_MS,
    }),
    [showChrome, layout.capsule.mode, layout.posture],
  );
  const chromeEnvRef = useRef(chromeEnv);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- alert and focus callbacks outlive this render and must read the current gates
  useEffect(() => {
    chromeEnvRef.current = chromeEnv;
  }, [chromeEnv]);

  const windowShare =
    session.share?.phase === "sharing" && session.share.target === "window" ? session.share : null;
  const displayName = windowShare
    ? windowShare.app.trim() || resolve(msg("Mac window"))
    : (session.shownScreen?.label ?? "Display");
  const currentWindowLabel = windowShare
    ? [windowShare.app.trim(), windowShare.title.trim()].filter(Boolean).join(" — ") ||
      resolve(msg("Mac window"))
    : null;
  const shareTitle = session.shownScreen?.label;
  const choices = session.pendingOffer?.phase === "ready" ? session.pendingOffer.choices : null;
  const waitingLabel = session.choosing
    ? resolve(msg("Opening window…"))
    : choices === null
      ? resolve(msg("Loading windows…"))
      : choices.length === 0
        ? resolve(msg("No windows are available."))
        : resolve(msg("Choose a window"));
  const cancelLabel = resolve(msg("Cancel"));
  const macName = useMirrorDisconnectName(
    props.macId,
    props.revision,
    props.active,
    props.isRouteActive,
    session,
  );
  const closedReasonText = describeCloseReason(closedReason);
  const shareEndedReason = describeShareEndReason(
    session.share?.phase === "ended" ? (session.share.reason ?? "ended") : null,
  );
  // Not memoized: the copy resolves in the language on screen at call time.
  const status = mirrorStatusModel({
    loading: session.loading,
    connection: session.connection,
    share: session.share,
    error: showChrome || recovery !== null ? null : session.error,
    foreignMac,
    closedReason: closedReasonText,
    shareEndedReason,
    sources: waitingSources,
  });

  // One read of the state already on this route. Saved Macs and discovery are
  // not mounted here, so they stay null instead of being probed; the Local
  // Network answer is the existing getter, never a request for access. A
  // native retry in flight is not a terminal problem: its own Reconnecting
  // line is the honest state, and a diagnosis would replace it with a cause
  // the retry is already handling.
  const problem =
    session.loading || retrying || foreignMac || session.displaced === true
      ? null
      : classifyMirrorProblem({
          connection: session.connection,
          sources: session.sources,
          share: session.share,
          control: session.control.phase,
          savedMac: null,
          discovery: null,
          permissions: { localNetwork: localNetworkAccess },
          macVersion: session.sources.hostVersion ?? null,
          clientVersion: Constants.expoConfig?.version ?? null,
        });

  // Latest session for the removal guard below (the guard must not go stale).
  const sessionRef = useRef(session);
  const macNameRef = useRef(macName);
  /** Each route confirmation opening owns its hold; an old alert cannot release a successor. */
  const routeConfirmOwner = useRef(0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the navigation guard on the current session
  useEffect(() => {
    sessionRef.current = session;
    macNameRef.current = macName;
  });

  // Leaving the route while this route owns a live session goes through the
  // same scoped Disconnect confirmation. The one navigation that follows a
  // successful owned disconnect is allowed without re-confirmation, even
  // before React updates. Leaving this Mac's connecting or closed-willRetry
  // state cleans up quietly without a dialog; an idle, foreign, failed or
  // already-closed session never blocks escape and never starts teardown.
  useEffect(() => {
    const unsubscribe = navigation.addListener("beforeRemove", (e) => {
      if (leavingRef.current) return;
      const conn = sessionRef.current.connection;
      if (
        !isConnectionActionable(conn, props.macId) ||
        conn === null ||
        !("owner" in conn) ||
        !conn.owner
      ) {
        return;
      }
      e.preventDefault();
      const token = sessionRef.current.captureToken();
      // This opening owns its hold: a late callback from an older alert can
      // neither release this one nor arm a wait while it still needs controls.
      const owner = ++routeConfirmOwner.current;
      // The setter is local to this effect, so the guard's deps stay
      // [navigation, props.macId] and it never re-subscribes.
      const holdRouteConfirm = (on: boolean) =>
        dispatchChrome({
          event: { type: "hold", key: "routeConfirm", on, owner },
          env: chromeEnvRef.current,
          now: Date.now(),
        });
      holdRouteConfirm(true);
      Dialog.confirm({
        ...disconnectConfirmation(macNameRef.current, token.owner),
        destructive: true,
        onCancel: () => holdRouteConfirm(false),
        onConfirm: () => {
          // Keep this attempt's hold through the ownership check and the
          // hand-off to teardown; release only when it settles.
          void sessionRef.current
            .stopAndDisconnect(token)
            .then((message) => {
              if (message !== null) {
                setNotice(message);
                return;
              }
              leavingRef.current = true;
              navigation.dispatch(e.data.action);
            })
            .finally(() => holdRouteConfirm(false));
        },
      });
    });
    return unsubscribe;
  }, [navigation, props.macId]);

  // Losing the connection must not restore focus to a missing control.
  // An owner change keeps the card openable but retires its opening: the
  // token captured at open can no longer become true again.
  useEffect(() => {
    if (!actionable) {
      openingRef.current = null;
      pendingFocusRef.current = null;
      setPopoverOpen(false);
      return;
    }
    if (
      openingRef.current !== null &&
      (connectionOwner !== openingRef.current.token.owner ||
        session.generation !== openingRef.current.token.gen)
    ) {
      retireOpening();
    }
  }, [actionable, connectionOwner, session.generation, retireOpening]);

  // The tuck policy is pure; these effects only mirror the hold sources React
  // and native already own. A hold keeps the chrome up, and the last release
  // starts a full fresh wait rather than resuming a partly used one.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirrors popover, exit, screen reader and teardown state into the pure tuck policy
  useEffect(() => {
    const env = chromeEnvRef.current;
    dispatchChrome({
      event: { type: "hold", key: "popover", on: popoverOpen || waitingForWindow || exitOpen },
      env,
      now: Date.now(),
    });
    dispatchChrome({
      event: { type: "hold", key: "screenReader", on: screenReader },
      env,
      now: Date.now(),
    });
    dispatchChrome({
      event: { type: "hold", key: "disconnecting", on: session.disconnecting },
      env,
      now: Date.now(),
    });
  }, [popoverOpen, waitingForWindow, exitOpen, screenReader, session.disconnecting]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a new share or Fit availability restarts the wait, as it did before
  useEffect(() => {
    dispatchChrome({ event: { type: "interact" }, env: chromeEnvRef.current, now: Date.now() });
  }, [session.share, showFit]);

  // While the software keyboard is up the chrome may not tuck: the Hide
  // action has to stay one reach away from the person typing.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keyboard visibility is a chrome activity source
  useEffect(() => {
    dispatchChrome({
      event: { type: "hold", key: "keyboard", on: keyboardVisible },
      env: chromeEnvRef.current,
      now: Date.now(),
    });
  }, [keyboardVisible]);

  // A newly drawn or advanced consent surface refreshes the tuck wait; focused
  // actions hold it through the capsule's own chrome hold.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the consent surface is a chrome activity source
  useEffect(() => {
    if (session.control.phase !== "active") return;
    dispatchChrome({ event: { type: "interact" }, env: chromeEnvRef.current, now: Date.now() });
  }, [session.control.phase]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mode, posture and route activity gate tucking
  useEffect(() => {
    dispatchChrome({ event: { type: "env" }, env: chromeEnv, now: Date.now() });
  }, [chromeEnv]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the timer keeps the tuck deadline in step with the reducer while the route can draw the chrome
  useEffect(() => {
    if (chrome.deadline === null || !autoTuckAllowed(chrome, chromeEnv)) return;
    const timer = setTimeout(
      () =>
        dispatchChrome({
          event: { type: "tick" },
          env: chromeEnvRef.current,
          now: Date.now(),
        }),
      Math.max(0, chrome.deadline - Date.now()),
    );
    return () => clearTimeout(timer);
  }, [chrome, chromeEnv]);

  // The chip belongs over the native view only: without it the fallback panel
  // states the same line, and the status must never be drawn twice.
  const pendingStatus =
    session.switchingTo !== null
      ? resolve(msg`Switching to ${{ label: session.switchingTo }}…`)
      : pendingShareStatus(session.share)
        ? status.title
        : null;

  // Where the card can actually go around the rail. A top or right rail near
  // the safe top has no room above it; the slot then moves to another side or
  // becomes a safe-area sheet, never a zero-height modal with a scrim. The
  // layout's own popover area keeps a book card on its side of the crease.
  const popoverSlot = derivePopoverSlot({
    window: { width, height },
    safeArea: insets,
    rail: visualRail,
    bounds: layout.popoverBounds,
    inputDeck: trackpadDeck,
    keyboardHeight,
  });
  // One reachability gate for every real Display action, not only the docked dock.
  const panelReachable =
    layout.capsule.mode === "docked" ? isDeckPanelReachable(layout.deck) : popoverSlot !== null;

  const openPopover = (): boolean => {
    if (waitingForWindow) return false;
    // A held Spaces shortcut or closed-state toggle must not orphan a newer
    // opening: only begin while nothing is live.
    if (!mayBeginOpening(openingRef.current)) return false;
    // A pane with no room for the card would open an unreachable card; the
    // deck plan and the rail slot both refuse it, before any side effect.
    if (!panelReachable) return false;
    let originTag: number | null = null;
    try {
      originTag = findNodeHandle(displayRef.current) ?? null;
    } catch {
      originTag = null;
    }
    openingRef.current = beginOpening(session.captureToken(), originTag);
    pendingFocusRef.current = null;
    setPopoverOpen(true);
    return true;
  };

  /**
   * One dismissal path: the popover's head close, the scrim, Android back and
   * the assistive escape gesture all land here with the opening they belong
   * to. Each opening is dismissed at most once, and a callback from an older
   * opening can neither dismiss nor focus a newer one. Focus returns only
   * after the card is gone, to the same opening, while the route still owns
   * the connection captured at open and the same native Display button is
   * mounted.
   */
  const closePopover = useCallback((opening: PopoverOpening) => {
    if (!isLiveOpening(openingRef.current, opening)) return;
    const result = requestDismissal(opening);
    openingRef.current = result.opening;
    if (result.dismissal !== null) pendingFocusRef.current = result.dismissal;
    setPopoverOpen(false);
  }, []);

  // The restore waits one frame: by then the overlay host has rendered the
  // removed entry, so focus never targets a card that is still present. Every
  // condition is rechecked at delivery; the frame is harmless otherwise.
  useEffect(() => {
    if (popoverOpen) return;
    const pending = pendingFocusRef.current;
    if (pending === null) return;
    pendingFocusRef.current = null;
    requestAnimationFrame(() => {
      if (openingRef.current !== pending) return;
      if (!props.isRouteActive()) return;
      if (!sameToken(sessionRef.current.captureToken(), pending.token)) return;
      let originTag: number | null = null;
      try {
        originTag = findNodeHandle(displayRef.current) ?? null;
      } catch {
        originTag = null;
      }
      if (
        originTag === null ||
        !canRestoreFocus({
          requested: pending,
          current: openingRef.current,
          routeActive: true,
          tokenCurrent: true,
          originTag,
        })
      ) {
        return;
      }
      try {
        AccessibilityInfo.setAccessibilityFocus(originTag);
      } catch {
        // Best effort: no focus API, no trap.
      }
    });
  }, [popoverOpen, props.isRouteActive]);

  // Android hardware back closes the popover; the route itself is guarded by
  // beforeRemove above. A listener left over from a blurred or hidden opening
  // must not swallow Back, so consumption is decided at delivery against the
  // opening that registered it. The window chooser is a separate native dialog
  // window, so its Back never reaches this listener.
  useEffect(() => {
    if (!popoverOpen || !showChrome) return;
    const opening = openingRef.current;
    if (opening === null) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      const current = openingRef.current;
      if (current !== opening || current.dismissed) return false;
      if (!props.isRouteActive()) return false;
      closePopover(opening);
      return true;
    });
    return () => subscription.remove();
  }, [popoverOpen, showChrome, props.isRouteActive, closePopover]);

  const interact = () => {
    dispatchChrome({ event: { type: "interact" }, env: chromeEnvRef.current, now: Date.now() });
  };

  const exitAfterDisconnect = () => {
    leavingRef.current = true;
    props.onClose();
  };

  /** One close path for the surface's Back, its scrim and hardware Back. */
  const closeExit = useCallback(() => setExitOpen(false), []);

  /**
   * The exit's Disconnect keeps the capsule's one confirmation: the token is
   * captured at open and re-checked at confirm, so a replacement fails closed.
   */
  const disconnectFromExit = () => {
    const token = session.captureToken();
    const owner = newCapsuleHoldOwner();
    const hold = (on: boolean) =>
      dispatchChrome({
        event: { type: "hold", key: "confirm", on, owner },
        env: chromeEnvRef.current,
        now: Date.now(),
      });
    hold(true);
    Dialog.confirm({
      ...disconnectConfirmation(macName, token.owner),
      destructive: true,
      onCancel: () => hold(false),
      onConfirm: () => {
        void session
          .stopAndDisconnect(token)
          .then((message) => {
            if (message !== null) {
              setNotice(message);
              return;
            }
            exitAfterDisconnect();
          })
          .finally(() => hold(false));
      },
    });
  };

  // A long press removes the focused handle from the tree: move focus to the
  // surface's first action so assistive users are not dropped on the picture.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- focus follows the surface opening, an external accessibility system
  useEffect(() => {
    if (!exitOpen) return;
    const frame = requestAnimationFrame(() => {
      const tag = findNodeHandle(exitActionRef.current);
      if (tag != null) AccessibilityInfo.setAccessibilityFocus(tag);
    });
    return () => cancelAnimationFrame(frame);
  }, [exitOpen]);

  // Android hardware Back closes the exit surface first; the route itself is
  // guarded by beforeRemove, exactly as it is behind the Display card.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the hardware Back listener dismisses the surface while it owns the screen
  useEffect(() => {
    if (!exitOpen || !showChrome) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      closeExit();
      return true;
    });
    return () => subscription.remove();
  }, [exitOpen, showChrome, closeExit]);

  const showSplitToggle =
    Platform.OS === "ios" && hinge?.orientation === "horizontal" && hinge.bent === null;

  /** Keep the popover anchor on the capsule's real height, not its minimum. */
  const onCapsuleHeight = (next: number) => {
    if (!Number.isFinite(next) || next <= 0) return;
    const set = controlsColumn ? setColumnHeight : setCapsuleHeight;
    set((current) => (Math.abs(current - next) < 0.5 ? current : next));
  };

  const popoverCardStyle: ViewStyle = useMemo(() => {
    if (layout.capsule.mode === "docked" && layout.deck !== null) {
      // The deck plan owns the docked card: inline under the capsule when
      // the deck holds it, beside the capsule on a wide short deck, or in
      // the upper pane when the keyboard covers the deck.
      const card = layout.deck.panel.rect;
      const base: ViewStyle = {
        position: "absolute",
        left: card.x,
        width: card.width,
        maxHeight: card.height,
      };
      // Above the capsule the card grows up from its trigger; a top anchor
      // would leave a short list floating far from the control it belongs to.
      return layout.deck.panel.placement === "above"
        ? { ...base, bottom: height - (card.y + card.height) }
        : { ...base, top: card.y };
    }
    // Clamp to the space above the capsule anchor so a long list never
    // extends past the safe top, in landscape or with the keyboard up. The
    // anchor uses the measured height, so a wrapped capsule at large type
    // never sits under the open card.
    if (popoverSlot === null) {
      // The mount gate refuses this opening, so this style is never drawn.
      return { position: "absolute", left: 0, width: 0, maxHeight: 0 };
    }
    if (popoverSlot.kind === "sheet") {
      const sheet = popoverSlot.rect;
      return {
        position: "absolute",
        left: sheet.x,
        top: sheet.y,
        width: sheet.width,
        maxHeight: sheet.height,
      };
    }
    // The card is anchored to the same rail rect the controls draw in, so it
    // cannot drift from its trigger, and it never grows past the safe top.
    const slot = popoverSlot.rect;
    const slotWidth = Math.min(360, Math.max(0, slot.width - 32));
    const left = Math.max(slot.x + 16, slot.x + (slot.width - slotWidth) / 2);
    if (popoverSlot.placement === "above") {
      return {
        position: "absolute",
        left,
        width: slotWidth,
        bottom: height - (slot.y + slot.height),
        maxHeight: slot.height,
      };
    }
    if (popoverSlot.placement === "below") {
      return { position: "absolute", left, width: slotWidth, top: slot.y, maxHeight: slot.height };
    }
    const columnHeight = Math.min(slot.height, 520);
    return {
      position: "absolute",
      left: slot.x + 16,
      width: slotWidth,
      top: slot.y + Math.max(0, (slot.height - columnHeight) / 2),
      maxHeight: columnHeight,
    };
  }, [layout, height, insets, controlsRect, popoverSlot, trackpadDeck]);

  // The capsule shortcut keeps the conservative R1 policy (labels shown,
  // normal type scale) AND must prove from this pane's own width that the
  // extra control does not crowd Disconnect, Display or the zoom switch. The
  // model is the single stage decision, so a test covers the policy, not just
  // arithmetic.
  const spacesOwnership = session.sources.screen.spacesOwnership;
  const canSelectSpaces =
    session.sources.screen.canSelectSpaces === true &&
    props.onSelectSpace !== undefined &&
    isSpaceOwnership(spacesOwnership);
  const capsuleSpaces =
    capsuleSpacesModel({
      spaces: session.sources.screen.spaces,
      canSelect: session.sources.screen.canSelectSpaces,
      ownership: spacesOwnership,
      receiver: props.onSelectSpace !== undefined,
      availableWidth: layout.capsule.maxWidth,
      labels: layout.capsule.labels,
      fontScale,
      zoomSwitch: capsuleSlotFree,
      inputMode: inputModeControl !== undefined,
    }) ?? undefined;
  const capsuleSpacesControl =
    capsuleSpaces === undefined
      ? undefined
      : {
          ...capsuleSpaces,
          onOpen: () => {
            interact();
            openPopover();
          },
        };

  const opening = openingRef.current;
  /**
   * The opening this render belongs to. Every closure below is bound to it:
   * at delivery it may act only while this record still holds authority.
   * An unreachable panel is never held: the card it belongs to cannot draw.
   */
  const held = popoverOpen && showChrome && panelReachable ? opening : null;
  /** The live opening this render can no longer draw; retired before paint. */
  const unreachableOpening = popoverOpen && showChrome && !panelReachable ? opening : null;
  // A held opening whose card the current layout can no longer draw is retired
  // in the same commit, before paint: no scrim, no card, no focus restore and
  // no notice. Only the exact live record is retired; a newer opening or a
  // person's dismissal is left alone.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retires the exact opening the layout can no longer draw; refs cannot change during render
  useLayoutEffect(() => {
    const retired = retireHeldOpening(openingRef.current, unreachableOpening);
    if (retired === null) return;
    openingRef.current = retired;
    pendingFocusRef.current = null;
    setPopoverOpen(false);
  }, [unreachableOpening]);
  const toggleDisplay = makeToggle(() => openingRef.current, held);
  const canDispatch = makeDispatchGate(() => openingRef.current, held);
  const isOpeningLive = makeOpeningLive({
    getCurrent: () => openingRef.current,
    held,
    isRouteActive: props.isRouteActive,
    captureToken: () => sessionRef.current.captureToken(),
  });
  /** One Display handler for both capsule instances, so they cannot drift. */
  const onOpenDisplay = () => {
    interact();
    const decision = toggleDisplay();
    if (decision.close !== null) {
      closePopover(decision.close);
      return;
    }
    // Only an opening that was actually admitted owns the shared slot.
    if (decision.open) openPopover();
  };

  /**
   * One switch press. Fit returns to the whole picture, Fill grows to cover;
   * the hook re-checks the mount, ownership and route at delivery, so a press
   * retained past a remount is a no-op rather than a command on its successor.
   */
  const selectZoomMode = (mode: MirrorZoomMode) => {
    if (!props.isRouteActive()) return;
    interact();
    void zoom.run(mode);
  };

  /**
   * One definition for both capsule placements: the Fit/Fill switch folds
   * into the capsule row, so there is no second zoom surface to place. It is
   * always in the row while the slot is free, disabled when it cannot act;
   * the Display card owns the same slot, so it yields while open.
   */
  const zoomSwitch = capsuleSlotFree ? (
    <MirrorZoomSwitch
      mode={zoom.mode}
      fitLabel={zoom.fitLabel}
      fitHint={zoom.fitHint}
      fillHint={zoom.fillHint}
      disabled={session.acting || session.disconnecting || !zoomDrawable || !zoom.available}
      fillDisabled={zoom.mode !== "fill" && (!zoomDrawable || !zoom.fillAvailable)}
      chrome={{
        hold: (key, on, owner) =>
          dispatchChrome({
            event: { type: "hold", key, on, owner },
            env: chromeEnvRef.current,
            now: Date.now(),
          }),
      }}
      onSelect={selectZoomMode}
    />
  ) : null;

  /** The surface's two actions, drawn by the hugging row or the scroll strip. */
  const exitActions = (
    <>
      <Pressable
        ref={exitActionRef}
        accessibilityRole="button"
        accessibilityLabel={disconnectLabel}
        onPress={disconnectFromExit}
        disabled={session.disconnecting}
        className={`items-center justify-center rounded-full bg-danger px-4 min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]`}
      >
        <AppText className="text-sm font-t3-bold text-danger-foreground">{disconnectLabel}</AppText>
      </Pressable>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={backLabel}
        onPress={closeExit}
        className={`flex-row items-center justify-center gap-1.5 rounded-full bg-secondary px-4 min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]`}
      >
        <SymbolView
          name="chevron.left"
          size={14}
          tintColorClassName="accent-secondary-foreground"
        />
        <AppText className="text-sm font-t3-medium text-secondary-foreground">{backLabel}</AppText>
      </Pressable>
    </>
  );

  return (
    <View collapsable={false} pointerEvents="box-none" className="flex-1 bg-black">
      {/* Screen-reader order: capsule first, then the picture. */}
      <View
        collapsable={false}
        pointerEvents="box-none"
        style={{ zIndex: 10 }}
        className="absolute inset-0"
      >
        {showChrome && layout.capsule.mode === "docked" && layout.deck !== null ? (
          <View
            pointerEvents="box-none"
            style={{
              position: "absolute",
              alignItems: "center",
              left: layout.deck.controlsRect.x,
              top: layout.deck.controlsRect.y,
              width: layout.deck.controlsRect.width,
              maxHeight: layout.deck.controlsRect.height,
            }}
          >
            <ScrollView
              collapsable={false}
              style={{
                flexGrow: 0,
                alignSelf: "center",
                maxHeight: layout.deck.controlsRect.height,
                maxWidth: layout.deck.controlsRect.width,
              }}
              contentContainerStyle={{
                alignItems: "center",
                gap: 8,
                paddingTop: MIRROR_DOCKED_TOP_PAD,
              }}
              bounces={false}
              showsVerticalScrollIndicator={false}
              keyboardShouldPersistTaps="always"
            >
              {showCapsule ? (
                <MirrorControlRail
                  displayName={displayName}
                  macName={macName}
                  fontScale={fontScale}
                  maxWidth={layout.capsule.maxWidth}
                  onHeight={onCapsuleHeight}
                  acting={session.acting}
                  disconnecting={session.disconnecting}
                  chrome={{
                    hold: (key, on, owner) =>
                      dispatchChrome({
                        event: { type: "hold", key, on, owner },
                        env: chromeEnvRef.current,
                        now: Date.now(),
                      }),
                  }}
                  displayButtonRef={displayRef}
                  spaces={capsuleSpacesControl}
                  keyboard={keyboardControl}
                  inputMode={inputModeControl}
                  orientation={controlsColumn ? "vertical" : "horizontal"}
                  zoomSlot={zoomSwitch ?? undefined}
                  captureToken={session.captureToken}
                  onOpenDisplay={onOpenDisplay}
                  onDisconnected={exitAfterDisconnect}
                  onDisconnectError={setNotice}
                  disconnect={session.stopAndDisconnect}
                />
              ) : null}
            </ScrollView>
          </View>
        ) : null}

        {showChrome && layout.capsule.mode === "floating" ? (
          <Animated.View
            pointerEvents="box-none"
            style={{
              position: "absolute",
              alignItems: drawColumn ? "stretch" : "center",
              left: drawRect.x,
              top: drawRect.y,
              width: drawRect.width,
              maxHeight: drawRect.height,
              transform: [{ translateY: controlsLift ? keyboardLift : 0 }],
            }}
          >
            <ScrollView
              collapsable={false}
              style={{
                flexGrow: 0,
                alignSelf: "center",
                maxHeight: drawRect.height,
                maxWidth: drawRect.width,
              }}
              contentContainerStyle={{
                alignItems: controlsColumn ? "stretch" : "center",
                justifyContent: controlsColumn ? "flex-start" : "flex-end",
                gap: 8,
              }}
              bounces={false}
              showsVerticalScrollIndicator={false}
              keyboardShouldPersistTaps="always"
            >
              {showCapsule ? (
                <MirrorControlRail
                  displayName={displayName}
                  macName={macName}
                  fontScale={fontScale}
                  maxWidth={layout.capsule.maxWidth}
                  onHeight={onCapsuleHeight}
                  acting={session.acting}
                  disconnecting={session.disconnecting}
                  chrome={{
                    hold: (key, on, owner) =>
                      dispatchChrome({
                        event: { type: "hold", key, on, owner },
                        env: chromeEnvRef.current,
                        now: Date.now(),
                      }),
                  }}
                  displayButtonRef={displayRef}
                  spaces={capsuleSpacesControl}
                  keyboard={keyboardControl}
                  inputMode={inputModeControl}
                  orientation={controlsColumn ? "vertical" : "horizontal"}
                  zoomSlot={zoomSwitch ?? undefined}
                  captureToken={session.captureToken}
                  onOpenDisplay={onOpenDisplay}
                  onDisconnected={exitAfterDisconnect}
                  onDisconnectError={setNotice}
                  disconnect={session.stopAndDisconnect}
                />
              ) : exitOpen ? null : (
                <ExitHandle
                  onShow={() => {
                    interact();
                    if (tucked && !tuckUsable) setCompactOpen(true);
                  }}
                  onExit={() => {
                    setCompactOpen(false);
                    setExitOpen(true);
                  }}
                />
              )}
            </ScrollView>
          </Animated.View>
        ) : null}

        {exitOpen && showChrome ? (
          <>
            {/* Sighted taps dismiss; Back owns the one close in the reading
                order, so the scrim leaves the accessibility tree. */}
            <Pressable
              testID="mirror-exit-scrim"
              accessibilityRole="button"
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
              onPress={closeExit}
              style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
            />
            {exitHugs ? (
              // The menu hugs its row: everything outside the row falls
              // through to the scrim above instead of an empty strip taking
              // the tap.
              <View
                accessibilityRole="menu"
                accessibilityViewIsModal
                style={{
                  position: "absolute",
                  left: exitRowX,
                  top: exitRowY,
                  width: exitRowWidth,
                  height: EXIT_ROW_HEIGHT,
                }}
                className="flex-row items-center justify-center gap-2 rounded-2xl bg-black/80 p-1.5"
              >
                {exitActions}
              </View>
            ) : (
              // The strip cannot hold one row: it becomes the scroll surface
              // so both actions stay reachable at any height.
              <View
                accessibilityRole="menu"
                accessibilityViewIsModal
                style={{
                  position: "absolute",
                  left: exitRect.x,
                  top: exitRect.y,
                  width: exitRect.width,
                  height: exitRect.height,
                }}
              >
                <ScrollView
                  style={{ flex: 1 }}
                  contentContainerStyle={{
                    flexGrow: 1,
                    justifyContent: exitAtEnd ? "flex-end" : "flex-start",
                    alignItems: "center",
                    paddingVertical: 4,
                  }}
                  bounces={false}
                  showsVerticalScrollIndicator={false}
                >
                  <View className="flex-row flex-wrap items-center justify-center gap-2 rounded-2xl bg-black/80 p-1.5">
                    {exitActions}
                  </View>
                </ScrollView>
              </View>
            )}
          </>
        ) : null}

        {notice !== null || bannerError ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{ position: "absolute", left: 16, right: 16, top: insets.top + 8 }}
          >
            <View
              pointerEvents="box-none"
              className="flex-row items-center gap-2 rounded-2xl bg-danger px-3 py-2"
            >
              <AppText
                pointerEvents="none"
                className="min-w-0 flex-1 text-sm font-t3-medium text-danger-foreground"
              >
                {notice ?? session.error}
              </AppText>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="Dismiss notice"
                onPress={() => {
                  setNotice(null);
                  setErrorDismissed(true);
                }}
                className="size-11 items-center justify-center rounded-full"
              >
                <SymbolView name="xmark" size={18} tintColorClassName="accent-danger-foreground" />
              </Pressable>
            </View>
          </View>
        ) : null}

        {popoverOpen && showChrome && panelReachable && opening !== null ? (
          <>
            {/* The card head owns the one close in the reading order; the
                scrim stays for sighted taps but leaves the accessibility tree. */}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel="Close display options"
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
              onPress={() => {
                if (opening !== null) closePopover(opening);
              }}
              style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
            />
            <MirrorDisplayPopover
              key={opening.id}
              cardStyle={popoverCardStyle}
              sources={session.sources}
              windowEpoch={session.windowEpoch}
              getWindowEpoch={session.getWindowEpoch}
              currentDisplayId={session.shownScreen?.id}
              rememberedDisplayId={props.rememberedDisplayId}
              currentWindowLabel={currentWindowLabel}
              unavailableNotice={session.unavailableNotice}
              showSplitToggle={showSplitToggle}
              splitAtFold={splitAtFold}
              onSplitChange={setSplitAtFold}
              disabled={
                session.acting ||
                session.disconnecting ||
                session.control.phase === "requesting" ||
                session.control.phase === "pending" ||
                session.control.phase === "stopping"
              }
              liveOffer={session.sources.window.offer}
              spaces={session.sources.screen.spaces}
              canSelectSpaces={canSelectSpaces && !session.acting && !session.disconnecting}
              spacesOwnership={spacesOwnership}
              onSelectSpace={props.onSelectSpace}
              keys={keyRow}
              quality={{
                ...session.quality,
                remembered: props.rememberedQuality,
                changeField: async (field, value) => {
                  const answer = await session.quality.changeField(field, value);
                  if (answer?.applied && field !== "bitrate") {
                    props.onRememberQuality?.(props.macId, field, value);
                  }
                  return answer;
                },
              }}
              onShareScreen={(displayId, label) => {
                if (session.acting || session.disconnecting) return;
                if (!canDispatch()) return;
                if (displayId && displayId === session.sources.screen.currentDisplayId) {
                  if (held !== null) closePopover(held);
                  return;
                }
                void session.selectDisplay(displayId, label, isOpeningLive).then((result) => {
                  if (!result || !session.isCurrentShareResult(result)) return;
                  // A completion from an older opening must not surface in a
                  // newer one; the same opening keeps its failure notice even
                  // after the person closed the card.
                  if (!result.ok && isSameOpening(openingRef.current, held)) {
                    setNotice(result.message);
                  }
                  // Remember the last successfully shared display for this
                  // Mac: preselection only, never an automatic share.
                  if (result.ok && displayId !== undefined) {
                    props.onRememberDisplay?.(props.macId, displayId);
                  }
                });
              }}
              onRequestWindow={
                session.canRequestWindow
                  ? () => {
                      if (
                        session.acting ||
                        session.disconnecting ||
                        !isOpeningLive() ||
                        session.windowEpoch !== session.getWindowEpoch()
                      )
                        return;
                      retireOpening();
                      setNotice(null);
                      void session.shareRoute({ target: "macWindow" }).then((result) => {
                        if (
                          result &&
                          !result.ok &&
                          session.isCurrentShareResult(result) &&
                          isSameOpening(openingRef.current, held)
                        ) {
                          setNotice(result.message);
                        }
                      });
                    }
                  : null
              }
              onShareWindowId={(windowId) => {
                if (session.acting || session.disconnecting) return;
                if (!canDispatch()) return;
                void session.shareRoute({ target: "windowId", windowId }).then((result) => {
                  if (!result || !session.isCurrentShareResult(result)) return;
                  if (!result.ok && isSameOpening(openingRef.current, held)) {
                    setNotice(result.message);
                  }
                });
              }}
              onShareWindowChoice={({ offerId, choiceId }) => {
                if (session.acting || session.disconnecting) return;
                if (!canDispatch()) return;
                void session
                  .shareRoute({ target: "windowChoice", offerId, choiceId })
                  .then((result) => {
                    if (!result || !session.isCurrentShareResult(result)) return;
                    if (!result.ok) {
                      if (isSameOpening(openingRef.current, held)) setNotice(result.message);
                      return;
                    }
                    // A confirmed choice closes only its own live opening: a
                    // newer opener is never closed and a closed card is not
                    // closed twice.
                    if (held !== null) closePopover(held);
                  });
              }}
              requestWindowChoices={session.requestWindowChoices}
              isOpeningLive={isOpeningLive}
              onClose={() => {
                if (opening !== null) closePopover(opening);
              }}
            />
          </>
        ) : null}
      </View>

      <View
        collapsable={false}
        style={{
          position: "absolute",
          left: railContent.x,
          top: railContent.y,
          width: railContent.width,
          height: railContent.height,
        }}
      >
        {mountPicture && MirrorView ? (
          <MirrorView
            key={zoom.key}
            ref={zoom.ref}
            startAt="fit"
            pinchEnabled
            maxFrameRate={mirrorFrameRateCap(mirrorFrameRate)}
            accessible={!waitingForWindow}
            accessibilityElementsHidden={waitingForWindow}
            importantForAccessibility={waitingForWindow ? "no-hide-descendants" : "auto"}
            accessibilityLabel={
              waitingForWindow
                ? waitingLabel
                : currentWindowLabel
                  ? resolve(msg`Mac window, ${{ title: currentWindowLabel }}`)
                  : shareTitle
                    ? resolve(msg`Mac screen, ${{ shareTitle }}`)
                    : resolve(msg("Mac screen"))
            }
            accessibilityRole="image"
            accessibilityValue={zoom.value}
            accessibilityActions={zoom.actions}
            onAccessibilityAction={(event) => void zoom.run(event.nativeEvent.actionName)}
            onViewportChange={(event) => zoom.record(event.nativeEvent)}
            style={{ flex: 1 }}
          />
        ) : (
          <InactiveMirrorPanel
            title={
              showPicture && MirrorView === null
                ? mirrorStatusCopy.pictureUnavailable()
                : foreignMac || session.displaced === true
                  ? mirrorStatusCopy.foreignMac()
                  : status.title
            }
            guidance={
              foreignMac || session.displaced === true
                ? mirrorStatusCopy.foreignMacGuidance()
                : closeGuidance
            }
            loading={session.loading}
            error={showChrome ? null : session.error}
            foreignMac={foreignMac || session.displaced === true}
            closedReason={closedReasonText}
            recovery={recovery}
            topInset={insets.top}
            problem={problem}
            retrying={retrying}
            canRetry={!actionable}
            onOpenDisplay={showChrome && panelReachable ? onOpenDisplay : undefined}
            onRetry={session.reload}
            onExit={props.onClose}
          />
        )}
        {showPicture && waitingForWindow ? (
          <ScrollView
            className="absolute inset-0 bg-black"
            contentContainerStyle={{
              flexGrow: 1,
              justifyContent: "center",
              alignItems: "center",
              paddingHorizontal: 24,
              paddingTop: insets.top + 12,
              paddingBottom:
                layout.capsule.mode === "floating"
                  ? layout.capsule.bottom + capsuleHeight + 12
                  : 12,
            }}
          >
            <AppText
              accessibilityRole="header"
              accessibilityLiveRegion="polite"
              className="text-center text-lg font-t3-medium text-white"
            >
              {waitingLabel}
            </AppText>
            {!session.choosing && choices && choices.length > 0 ? (
              <View className="mt-4 w-full max-w-[560px] gap-2">
                {choices.map((choice) => (
                  <Pressable
                    key={choice.id}
                    accessibilityRole="button"
                    accessibilityLabel={
                      choice.title && choice.title !== choice.app
                        ? `${choice.app}, ${choice.title}`
                        : choice.app
                    }
                    disabled={session.disconnecting}
                    onPress={() => void session.chooseWindow(choice.id)}
                    className="min-h-[48px] flex-row items-center gap-3 rounded-2xl bg-secondary px-4 py-3 active:opacity-70"
                  >
                    <View className="flex-1 gap-0.5">
                      <AppText
                        numberOfLines={2}
                        className="text-base font-t3-medium text-secondary-foreground"
                      >
                        {choice.title || choice.app}
                      </AppText>
                      {choice.title && choice.title !== choice.app ? (
                        <AppText numberOfLines={1} className="text-sm text-foreground-muted">
                          {choice.app}
                        </AppText>
                      ) : null}
                    </View>
                    <SymbolView
                      name="chevron.right"
                      size={16}
                      tintColorClassName="accent-foreground-muted"
                    />
                  </Pressable>
                ))}
              </View>
            ) : choices?.length === 0 ? null : (
              <ActivityIndicator color="white" style={{ marginTop: 16 }} />
            )}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={cancelLabel}
              accessibilityHint={waitingLabel}
              disabled={session.disconnecting}
              onPress={session.cancelWindow}
              className="mt-4 min-h-[48px] min-w-[48px] items-center justify-center rounded-full bg-secondary px-5 py-2"
            >
              <AppText className="text-base font-t3-medium text-secondary-foreground">
                {cancelLabel}
              </AppText>
            </Pressable>
          </ScrollView>
        ) : showPicture && MirrorView !== null && pendingStatus !== null ? (
          <View pointerEvents="none" className="absolute inset-0 items-center justify-center px-6">
            <GlassSurface
              glassEffectStyle="regular"
              className="max-w-full flex-row items-center px-4 py-2.5"
            >
              <AppText className="text-center text-base font-t3-medium text-foreground">
                {pendingStatus}
              </AppText>
            </GlassSurface>
          </View>
        ) : null}
      </View>

      {/* Posture observers take no touches. Both mount at the stage root, so
          their view-space coordinates are the stage's: the observers never sit
          inside the picture slot that the hinge itself resizes, and a fold
          cannot shift the origin of the next report. The Android observer
          emits only while bent and clears on an empty event; the metrics
          observer stays the iOS path (and the null stub on Android). */}
      <View collapsable={false} pointerEvents="none" className="absolute inset-0">
        <NativeLayoutObserver onChange={setLocalMetrics} />
        <AndroidHingeObserver onChange={(next) => setAndroidHinge(next)} />
      </View>
    </View>
  );
}

function InactiveMirrorPanel(props: {
  readonly title: string;
  /** Action line under the title for foreign routes and guided closes. */
  readonly guidance: string | null;
  readonly loading: boolean;
  readonly error: string | null;
  readonly foreignMac: boolean;
  readonly closedReason: string | null;
  readonly recovery: ReturnType<typeof macRecoveryReason>;
  readonly topInset: number;
  /** Guided diagnosis for the same state, or null when nothing is provable. */
  readonly problem: MirrorProblem | null;
  /** Native owns the retry: its Reconnecting line admits no competing action. */
  readonly retrying: boolean;
  /** Whether a retry can actually run: no live owner holds the connection. */
  readonly canRetry: boolean;
  /** The stage's Display card, when this state can actually open it. */
  readonly onOpenDisplay?: (() => void) | undefined;
  readonly onRetry: () => void;
  readonly onExit: () => void;
}) {
  const gt = useGT();
  const problem = props.problem;
  // Retry keeps its old gates when there is no diagnosis; a diagnosis offers
  // it only where it named that affordance and a retry can actually run.
  const retry =
    !props.foreignMac &&
    !props.loading &&
    !props.retrying &&
    (problem !== null
      ? problem.action === "retry" && props.canRetry
      : props.error !== null || props.closedReason !== null);
  return (
    <View
      collapsable={false}
      className="flex-1 items-center justify-center gap-4 px-8"
      style={{ paddingTop: props.topInset }}
    >
      {props.loading ? (
        <ActivityIndicator accessibilityLabel={gt`Loading the mirror session`} color="#ffffff" />
      ) : null}
      <AppText accessibilityRole="header" className="text-center text-lg text-white">
        {problem?.title ?? props.title}
      </AppText>
      {problem !== null ? (
        <>
          <AppText className="text-center text-sm text-foreground-muted">{problem.detail}</AppText>
          {problem.steps.length > 0 ? (
            <View className="w-full max-w-[360px] gap-2">
              {problem.steps.slice(0, 3).map((step, index) => (
                <View
                  key={`${index}:${step.label}`}
                  accessible
                  accessibilityLabel={step.label}
                  accessibilityValue={{ text: step.state === "done" ? gt`Done` : gt`To do` }}
                  className="flex-row items-start gap-2"
                >
                  <AppText
                    accessibilityElementsHidden
                    importantForAccessibility="no-hide-descendants"
                    className={
                      step.state === "done" ? "text-sm text-foreground-muted" : "text-sm text-white"
                    }
                  >
                    {step.state === "done" ? "✓" : "→"}
                  </AppText>
                  <AppText
                    className={
                      step.state === "done"
                        ? "min-w-0 flex-1 text-sm text-foreground-muted"
                        : "min-w-0 flex-1 text-sm text-white"
                    }
                  >
                    {step.label}
                  </AppText>
                </View>
              ))}
            </View>
          ) : null}
        </>
      ) : props.recovery !== null ? (
        <AppText className="text-center text-sm text-foreground-muted">
          {props.recovery === "macLocked"
            ? gt`After unlocking on the Mac, try connecting again.`
            : gt`Sign in to your account on the Mac, then try connecting again.`}
        </AppText>
      ) : props.guidance !== null ? (
        <AppText className="text-center text-sm text-foreground-muted">{props.guidance}</AppText>
      ) : null}
      {/* Loading always offers an exit: leaving never waits on hung getters,
          and the removal guard confirms owned sessions while letting foreign,
          idle or failed ones go without teardown. */}
      {props.loading ||
      props.foreignMac ||
      props.error !== null ||
      props.closedReason !== null ||
      problem !== null ? (
        <View className="flex-row flex-wrap justify-center gap-3">
          {retry ? (
            <Button label={gt`Retry`} icon="arrow.clockwise" onPress={props.onRetry} />
          ) : null}
          {problem?.action === "openDisplay" && props.onOpenDisplay ? (
            <Button
              label={gt`Display`}
              icon="desktopcomputer"
              tone="secondary"
              onPress={props.onOpenDisplay}
            />
          ) : null}
          <Button
            label={props.recovery === null ? gt`Back` : gt`Cancel`}
            icon={props.recovery === null ? "chevron.left" : "xmark"}
            tone="secondary"
            onPress={props.onExit}
          />
        </View>
      ) : null}
    </View>
  );
}

/**
 * The tucked handle: the capsule handle's look plus the exit long-press, so a
 * collapsed stage can always reach Disconnect. The press is also an
 * accessibility action for assistive users.
 */
function ExitHandle(props: { readonly onShow: () => void; readonly onExit: () => void }) {
  const gt = useGT();
  const label = gt`Show controls`;
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityHint={gt`More actions`}
      accessibilityActions={[{ name: "longpress", label: gt`More actions` }]}
      onAccessibilityAction={(event) => {
        if (event.nativeEvent.actionName === "longpress") props.onExit();
      }}
      onPress={props.onShow}
      onLongPress={props.onExit}
      delayLongPress={500}
      className="min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px] items-center justify-center"
    >
      <GlassSurface
        glassEffectStyle="regular"
        style={{ borderRadius: MOBILE_SHAPE.glass }}
        className="max-w-56 flex-row items-center p-1"
      >
        <View className="shrink flex-row items-center gap-2 rounded-full bg-secondary px-3 py-1.5">
          <View className="h-1 w-5 shrink-0 rounded-full bg-secondary-foreground/80" />
          <AppText
            numberOfLines={1}
            ellipsizeMode="middle"
            className="shrink text-sm font-t3-medium text-secondary-foreground"
          >
            {label}
          </AppText>
        </View>
      </GlassSurface>
    </Pressable>
  );
}
