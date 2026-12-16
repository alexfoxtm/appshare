/**
 * The Mirror stage: full-window letterbox, picture slot, deck slot, control
 * rail, display popover and posture observers — the tree from the design
 * receipt, drawn with AppShare's own tokens.
 *
 * Gesture ownership: the stage is `pointerEvents="box-none"` so only drawn
 * chrome takes touches; everything else goes to the native view, which owns
 * pinch and input (contract §1 rule 7).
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
  AppState,
  BackHandler,
  findNodeHandle,
  Linking,
  Platform,
  Pressable,
  ScrollView,
  View,
  useWindowDimensions,
  type ViewStyle,
} from "react-native";
import type { ElementRef, RefObject } from "react";
import { useNavigation } from "@react-navigation/native";
import Constants from "expo-constants";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AndroidHingeObserver, type Hinge } from "../../native/AndroidHingeObserver";
import { NativeLayoutObserver } from "../../native/NativeLayoutObserver";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { mirrorFrameRateCap } from "../../lib/mirrorFrameRate";
import { DUO_RAIL_BUTTON_SIZE, DUO_RAIL_GAP } from "../../lib/duoRail";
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
} from "./mirrorCapsuleMetrics";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { MirrorWindowChooser } from "./MirrorWindowChooser";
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
  deriveAnchorPane,
  deriveInactivePanelPadding,
  deriveInactivePanelSlot,
  deriveMirrorLayout,
  deriveMirrorMenuRect,
  derivePopoverSlot,
  deriveRailPickerBounds,
  isDeckPanelReachable,
  MIRROR_HINGE_CLEARANCE,
  MIRROR_MENU_MIN_HEIGHT,
  splitAtFoldRenders,
  type MirrorPanelPadding,
  type MirrorRect,
} from "./mirrorLayout.ts";
import {
  deriveMatchRequestRect,
  deriveMirrorChrome,
  duoRailSlots,
  duoRailStackHeight,
  matchRequestSize,
  restingChromeInput,
  type MirrorChrome,
  type MirrorChromeInput,
} from "./mirrorChrome.ts";
import {
  floatingDuoWidth,
  MirrorCornerButtons,
  MirrorDismissLayer,
  MirrorDuoRail,
  MirrorHelpPopover,
  MirrorKeyStrip,
  MirrorTopBar,
} from "./MirrorChromeSurface";
import { MirrorOverflowMenu, type MirrorMenuPage } from "./MirrorOverflowMenu";
import type { MirrorModifierBits } from "./mirrorCommandKeys.ts";
import { MirrorSpacesRow } from "./MirrorSpacesRow";
import {
  capsuleSpacesModel,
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
import { windowListCopy, windowListState } from "./mirrorOffers.ts";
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
import { MirrorZoomChip } from "./MirrorZoomChip";
import { deriveZoomChipRect } from "./mirrorZoomChipLayout.ts";
import { useMirrorDisconnectName } from "./useMirrorDisconnectName";
import { useMirrorSession } from "./useMirrorSession";
import { mirrorGeometryKey } from "./mirrorImmersive.ts";
import { useMirrorImmersiveStatusBar, useMirrorInsetHold } from "./useMirrorImmersive";

/** How long a claimed IME hide gets to move the observed geometry. */
const MIRROR_MENU_IME_RECOVERY_MS = 500;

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

/** Native tag of a mounted control, or null when it cannot resolve. */
function controlTag(control: RefObject<ElementRef<typeof Pressable> | null>): number | null {
  try {
    return findNodeHandle(control.current) ?? null;
  } catch {
    return null;
  }
}

function floatingDuoAnchors(panel: MirrorRect, inputMode: boolean, side: boolean) {
  const step = DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP;
  const button = (index: number) => {
    const offset = DUO_RAIL_BUTTON_SIZE + 5 * DUO_RAIL_GAP + index * step;
    return {
      x: panel.x + (side ? DUO_RAIL_GAP : offset),
      y: panel.y + (side ? offset : DUO_RAIL_GAP),
      width: DUO_RAIL_BUTTON_SIZE,
      height: DUO_RAIL_BUTTON_SIZE,
    };
  };
  const helpIndex = inputMode ? 2 : 1;
  return { display: button(0), help: button(helpIndex), overflow: button(helpIndex + 1) };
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
  const {
    isReady: preferencesReady,
    preferencesLoadState,
    retryPreferencesLoad,
    mirrorGatherOnMatch,
    setMirrorGatherOnMatch,
    mirrorFrameRate,
    setMirrorFrameRate,
    mirrorMaxStreamLongEdge,
    setMirrorMaxStreamLongEdge,
  } = useAppearancePreferences();
  const safeArea = useSafeAreaInsets();
  // One accepted keyboard state feeds the layout and the drawn lift together;
  // the reserved height holds the lifted slot until the hide settles.
  const { height: keyboardHeight, reservedHeight: keyboardReservedHeight } = useMirrorKeyboard(
    safeArea.bottom,
  );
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
  // The native hinge flag survives even when no active crease divides the window.
  const sharedMetrics = useNativeLayoutMetrics();
  const reportedMetrics = localMetrics ?? sharedMetrics;
  // The status bar's room is held across its hide (mirrorImmersive.ts), so
  // the picture, the toolbar and the Duo rail lay out exactly as they did
  // with the bar; a new window geometry drops the hold.
  const insetHold = useMirrorInsetHold({
    geometry: mirrorGeometryKey({ width, height, hinge }),
    insets: safeArea,
    metrics: reportedMetrics,
  });
  const insets = insetHold.insets;
  const metrics = insetHold.metrics;
  const duoPhone = Platform.OS === "ios" && !Platform.isPad && metrics?.hasHinge === true;
  /** An ordinary iPhone: the horizontal Neon grammar, never the Duo rail. */
  const iphone = Platform.OS === "ios" && !Platform.isPad;
  const [splitAtFold, setSplitAtFold] = useState(true);
  const [picker, setPicker] = useState<"screens" | "windows" | null>(null);
  const pickerOpen = picker !== null;
  const popoverOpen = picker === "screens";
  const [chrome, dispatchChrome] = useReducer(chromeReducer, INITIAL_CHROME_STATE);
  const gt = useGT();
  const resolve = useMessages();
  const [notice, setNotice] = useState<string | null>(null);
  /** Last measured banner height, tied to the text it was measured for. */
  const [noticeBox, setNoticeBox] = useState<{ text: string; height: number } | null>(null);
  /** The anchored help sheet and overflow menu; never centered. */
  const [helpOpen, setHelpOpen] = useState(false);
  const [overflowOpen, setOverflowOpen] = useState(false);
  /** The overflow's open submenu page, owned here so hardware Back pops it. */
  const [menuPage, setMenuPage] = useState<MirrorMenuPage>("root");
  /** The standalone keys strip, toggled from the overflow menu. */
  const [keysOpen, setKeysOpen] = useState(false);

  const streamPreferences = preferencesReady
    ? {
        maxFrameRate: mirrorFrameRateCap(mirrorFrameRate),
        maxStreamLongEdge: mirrorMaxStreamLongEdge,
      }
    : undefined;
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
    streamPreferences,
    !preferencesReady && preferencesLoadState?.status === "failed"
      ? { retry: preferencesLoadState.canRetry ? retryPreferencesLoad : undefined }
      : undefined,
  );
  /** Getter-failure lines dismiss independently of action notices. */
  const [errorDismissed, setErrorDismissed] = useState(false);
  useEffect(() => {
    setErrorDismissed(false);
  }, [session.error]);
  const displayRef = useRef<ElementRef<typeof Pressable> | null>(null);
  /** The `?` trigger, so dismissing the help sheet can return focus to it. */
  const helpRef = useRef<ElementRef<typeof Pressable> | null>(null);
  /** Which control opened Help; at close it resolves against the live layout. */
  const helpOriginRef = useRef<"help" | "more">("help");
  /** The More trigger; a Window card opened from its menu belongs to it. */
  const overflowRef = useRef<ElementRef<typeof Pressable> | null>(null);
  /** The control that opened the current card: focus returns to this ref. */
  const openingOriginRef = useRef<RefObject<ElementRef<typeof Pressable> | null>>(displayRef);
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
    setPicker(null);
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
        // The deck plans around the control row's nominal height.
        dockedCapsule: { height: MIRROR_CAPSULE_HEIGHT, pad: MIRROR_DOCKED_TOP_PAD },
        inputDeck: trackpadDeck,
      }),
    [width, height, insets, hinge, screenReader, keyboardHeight, splitAtFold, trackpadDeck],
  );
  // A horizontal crease with no angle divides the picture only while the
  // split is on. With it off the picture spans the fold, so the chrome, the
  // menu pane and the Display card plan against no hinge instead of an
  // invisible division.
  const pictureHinge =
    hinge !== null && hinge.orientation === "horizontal" && layout.posture !== "laptop"
      ? null
      : hinge;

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
  // The publication the session actually holds: a waiting line may name a
  // reason only from this, never from the substituted empty catalog.
  const waitingSources = session.sourcePublication;
  // A share that ended on the lock screen recovers the same way a closed one
  // does: the Mac holds no session for Retry to join until it is unlocked.
  // The sources publication names the same person-side wait while a native
  // retry is in flight: a retry cannot succeed on a locked Mac or under
  // another account, so the instruction stays under the Reconnecting line.
  const recovery =
    !foreignMac && !session.displaced
      ? (macRecoveryReason(closedReason) ??
        (shareReason === "macLocked" || waitingSources?.unavailable === "macLocked"
          ? "macLocked"
          : waitingSources?.unavailable === "otherUserOnScreen"
            ? "macSessionUnavailable"
            : null))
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
  const shareActive =
    session.share?.phase === "starting" ||
    session.share?.phase === "sharing" ||
    session.share?.phase === "switching";
  // Keep errors dismissible while an owned connection still has controls.
  const showChrome = props.active && actionable && !session.loading && !foreignMac;
  const bannerError = showChrome && session.error !== null && !errorDismissed;
  /** What the notice banner draws, if anything; its band is reserved. */
  const bannerText =
    session.sources.deniedPermission === "screenRecording"
      ? null
      : (notice ?? (bannerError ? session.error : null));
  const bannerHeight =
    bannerText === null
      ? 0
      : noticeBox !== null && noticeBox.text === bannerText
        ? noticeBox.height
        : Platform.OS === "android"
          ? 52
          : 48;
  const chromeInput: MirrorChromeInput = {
    window: { width, height },
    safeArea: insets,
    platform: Platform.OS === "android" ? "android" : "ios",
    hinge: pictureHinge,
    duo: duoPhone,
    iphone,
    keyboardReservedHeight: keyboardReservedHeight,
    bannerHeight,
    keysOpen,
    // The same metrics every Duo screen resolves its rail with: the stage
    // observer's when it has reported (its safe area, native right-bar limits
    // and active reserved frames are the ones the rail draws in), else the
    // app-level window metrics. deriveMirrorChrome ignores a stale frame size,
    // so a stage that does not fill the window never moves the rail off it.
    metrics,
    // The pinned Keyboard footer exists whenever the rail draws its controls.
    footerSize: showChrome ? DUO_RAIL_BUTTON_SIZE : undefined,
  };
  const reservedChrome = deriveMirrorChrome(chromeInput);
  // What the picture slot is with the temporary bands gone: the size a Match
  // request asks for, never the IME-reduced one. Input keeps the live chrome.
  const restChrome = deriveMirrorChrome(restingChromeInput(chromeInput));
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
  // A menu belongs to a live picture: when the share, route or connection
  // retires it, the anchored surfaces close with it before paint instead of
  // sitting over the error panel (the owner's "Can't reach this Mac" with
  // Scaling open).
  /* oxlint-disable react/set-state-in-effect -- closing before paint is the point: the overlay must not flash over the error panel */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the picture and route lifetime are external sources for menu state
  useLayoutEffect(() => {
    if (mountPicture && props.active) return;
    setOverflowOpen(false);
    setMenuPage("root");
    setHelpOpen(false);
    retireOpening();
  }, [mountPicture, props.active, retireOpening]);
  /* oxlint-enable react/set-state-in-effect */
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
   * The bar owns its controls whenever chrome shows: opening a picker or menu
   * never hides or collapses them (rail spec §4). The set never changes with
   * the grant or the fold; only the disabled state does.
   */
  const capsuleSlotFree = showChrome;
  // The Keyboard switch folds into the rail. It draws whenever the slot is
  // free and is disabled - never removed - while no live grant can act.
  // Hiding is local, so a drawn IME stays dismissible after the grant ends.
  const keyboardDrawn = session.control.keyboardVisible || keyboardVisible;
  const keyboardControl = capsuleSlotFree
    ? {
        checked: keyboardDrawn,
        disabled:
          !showPicture ||
          MirrorView === null ||
          !zoom.mounted ||
          (!keyboardDrawn &&
            (session.control.phase !== "active" || !session.control.canToggleKeyboard)),
        onToggle: () => {
          if (!mayBeginOpening(openingRef.current) || !props.isRouteActive()) return;
          if (
            !keyboardDrawn &&
            (session.control.phase !== "active" || !session.control.canToggleKeyboard)
          )
            return;
          // The label and this intent come from one drawn visibility.
          void session.control.setKeyboard(!keyboardDrawn).then((message) => {
            if (message !== null) setNotice(message);
          });
        },
      }
    : undefined;
  // Before consent, the switch changes only this viewer's preference.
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
          // The promise is the strip's no-queue signal: the next repeat starts
          // only after this send settled, and a failure message ends the hold.
          onPress: (usage: number, modifiers: MirrorModifierBits) => {
            if (!props.isRouteActive()) return;
            return keyControl.send(usage, modifiers).then((message) => {
              if (message !== null) setNotice(message);
              return message;
            });
          },
        };
  const duoButtons = {
    inputMode: capsuleSlotFree,
    help: true,
    keyboard: capsuleSlotFree,
  };
  // The unfolded landscape window can still report a compact size class.
  // Keep the reserved rail until the whole toolbar and its menus have a clear pane.
  const [dockRight, setDockRight] = useState(false);
  const toolbarHeight = DUO_RAIL_BUTTON_SIZE + 2 * DUO_RAIL_GAP;
  const dockLength = floatingDuoWidth({ ...duoButtons, handle: true });
  const toolbarY =
    height - Math.max(insets.bottom + 8, metrics?.bottomBarInset ?? 0) - toolbarHeight;
  /**
   * The Duo's floating toolbar for one chrome reading and one moment: the
   * rail's confirmed hit lane decides the side panel, the picture's free room
   * the bottom one. The resting Match request asks the slot this share will
   * have, so it reads the same conditions with the IME and the key row gone.
   */
  const floatingRailAt = (
    chrome: MirrorChrome,
    moment: {
      readonly keyboard: number;
      readonly ime: boolean;
      readonly keys: boolean;
      readonly sharing: boolean;
    },
  ) => {
    const lane = chrome.duoRailLayout;
    // Use the same confirmed hit lane as the edge rail, without reserving its
    // column in the picture. An obstructed right edge leaves the bottom usable.
    const side =
      lane !== null &&
      !lane.fallback &&
      lane.first.height > 0 &&
      lane.viewport.height >= dockLength + 16 &&
      width - insets.left - insets.right >= dockLength + 24
        ? {
            x: lane.centerX - toolbarHeight / 2,
            y: lane.viewport.y + 8,
            width: toolbarHeight,
            height: dockLength,
          }
        : null;
    const barWidth = side !== null ? dockLength : floatingDuoWidth(duoButtons);
    const bottom =
      duoPhone &&
      moment.sharing &&
      MirrorView !== null &&
      Math.min(width, height) >= 600 &&
      Math.abs(metrics.width - width) <= 0.5 &&
      Math.abs(metrics.height - height) <= 0.5 &&
      pictureHinge === null &&
      trackpadDeck === null &&
      moment.keyboard === 0 &&
      !moment.ime &&
      !moment.keys &&
      width - insets.left - insets.right >= barWidth + 24 &&
      toolbarY - chrome.content.y >= 256 &&
      !metrics.reservedRegions.some(
        (region) =>
          region.kind === "occlusion" &&
          region.x < width - insets.right &&
          region.x + region.width > insets.left &&
          region.y < height - insets.bottom &&
          region.y + region.height > insets.top,
      )
        ? {
            x: Math.max(
              insets.left + 12,
              Math.min((width - barWidth) / 2, width - insets.right - 12 - barWidth),
            ),
            y: toolbarY,
            width: barWidth,
            height: toolbarHeight,
          }
        : null;
    return { side, bottom };
  };
  const liveRail = floatingRailAt(reservedChrome, {
    keyboard: keyboardReservedHeight,
    ime: keyboardVisible,
    keys: keysOpen,
    sharing: showPicture && mountPicture && MirrorView !== null && !waitingForWindow,
  });
  const sidePanel = liveRail.side;
  const bottomPanel = liveRail.bottom;
  const restFloating = floatingRailAt(restChrome, {
    keyboard: 0,
    ime: false,
    keys: false,
    sharing: showPicture && mountPicture && MirrorView !== null && !waitingForWindow,
  });
  const floatingSide = bottomPanel !== null && dockRight && sidePanel !== null;
  const floatingPanel = floatingSide ? sidePanel : bottomPanel;
  const railChrome =
    floatingPanel !== null && reservedChrome.duoRailLayout !== null
      ? {
          ...reservedChrome,
          duoRail: floatingSide ? sidePanel : null,
          duoRailItems: null,
          duoRailLayout: { ...reservedChrome.duoRailLayout, panel: floatingPanel },
          content: { x: 0, y: 0, width, height },
        }
      : reservedChrome;
  const duoItems = railChrome.duoRailItems;
  const helpButtonVisible =
    duoItems !== null ? duoItems.height >= duoRailStackHeight(duoButtons) : railChrome.topBarHelp;
  const inputButtonVisible = railChrome.topBarInput;
  /**
   * Drop the IME through the live grant, resolving with the failure line when
   * the platform refused it. The session fences the request on the exact
   * control presentation, so a lost grant sends nothing to the Mac.
   */
  const dismissIme = (): Promise<string | null> => {
    if (!keyboardVisible && !session.control.keyboardVisible) return Promise.resolve(null);
    return session.control.setKeyboard(false).then((message) => {
      if (message !== null) setNotice(message);
      return message;
    });
  };
  const closeKeys = () => {
    // The checked state is the union of the IME and the standalone row:
    // turning it off must drop both, or the row would read On over an
    // empty screen.
    void dismissIme();
    setKeysOpen(false);
  };
  // The Duo keeps every control on its rail: the Keyboard item stays put
  // while the software keyboard is up, and it also closes the key row, so
  // the strip draws no Hide button of its own there.
  const railKeyboard =
    keyboardControl === undefined || keyboardControl === null
      ? null
      : keyboardVisible || keysOpen
        ? {
            // The same act the strip's Hide button had: drop the IME if it
            // is up, and close the key row either way.
            checked: true,
            disabled: false,
            keysOnly: !keyboardVisible,
            onToggle: closeKeys,
          }
        : keyboardControl;
  // The upper column scrolls when it is cramped: anchor menus to where each
  // control is drawn now, kept inside the shared scroller.
  const [railScroll, setRailScroll] = useState(0);
  const duoSlots =
    floatingPanel !== null
      ? floatingDuoAnchors(floatingPanel, duoButtons.inputMode, floatingSide)
      : railChrome.duoRailLayout !== null
        ? duoRailSlots(
            railChrome.duoRailLayout,
            { ...duoButtons, help: helpButtonVisible },
            railScroll,
          )
        : null;
  // The top bar draws its trailing round targets at the platform's round
  // size, with the bar's own gap and edge inset. The anchors read that same
  // geometry instead of guessing from the bar's right edge: index 0 is More,
  // index 1 is the `?` to its left.
  const roundChromeSize = Platform.OS === "android" ? 48 : 44;
  const barInset = Platform.OS === "android" ? 12 : 16;
  const chromeGap = 4;
  const topBarTrailing = (index: number): MirrorRect | null =>
    railChrome.topBar === null
      ? null
      : {
          x:
            railChrome.topBar.x +
            railChrome.topBar.width -
            barInset -
            roundChromeSize * (index + 1) -
            chromeGap * index,
          y: railChrome.topBar.y,
          width: roundChromeSize,
          height: railChrome.topBar.height,
        };
  const displayAnchor: MirrorRect =
    duoSlots !== null
      ? duoSlots.display
      : railChrome.topBar !== null
        ? {
            x: railChrome.topBar.x + barInset + roundChromeSize + chromeGap,
            y: railChrome.topBar.y,
            width:
              Platform.OS === "android"
                ? roundChromeSize
                : Math.min(240, Math.max(0, railChrome.topBar.width - 200)),
            height: railChrome.topBar.height,
          }
        : { x: insets.left, y: insets.top, width: 0, height: 0 };
  const overflowAnchor: MirrorRect =
    duoSlots !== null
      ? duoSlots.overflow
      : (topBarTrailing(0) ?? { x: insets.left, y: insets.top, width: 0, height: 0 });
  // Help anchors to its own button, or to More when the bar folded it there.
  const helpAnchor: MirrorRect =
    duoSlots !== null
      ? (duoSlots.help ?? duoSlots.overflow)
      : !helpButtonVisible
        ? overflowAnchor
        : (topBarTrailing(1) ?? { x: insets.left, y: insets.top, width: 0, height: 0 });
  // The rail's own edge is the one exclusion for menus too: with a wider
  // native band than the safe inset, the right bound is the panel's left
  // edge; off the Duo it stays the safe inset. Counted once.
  const railEdge = floatingSide
    ? Math.min(sidePanel.x, width - insets.right)
    : (railChrome.duoRail?.x ?? width - insets.right);
  const railViewport = railChrome.duoRailItems;
  // A rail-anchored menu stays on the rail's side of a vertical crease; the
  // layout's own popover area wins everywhere else (book half, tabletop deck).
  const menuBounds = layout.popoverBounds;
  const creaseRight =
    hinge?.orientation === "vertical"
      ? hinge.rect.x + hinge.rect.width + MIRROR_HINGE_CLEARANCE
      : null;
  const menuRegion =
    creaseRight !== null && railEdge > creaseRight
      ? { ...menuBounds, x: creaseRight, width: railEdge - creaseRight }
      : menuBounds;
  const menuLeft = Math.max(insets.left, menuRegion.x) + 12;
  const menuRight = Math.min(railEdge, menuRegion.x + menuRegion.width) - 12;
  const menuWidth = Math.min(432, Math.max(0, menuRight - menuLeft));
  const menuLimit = width >= 600 ? 536 : 440;
  // Anchored menus never extend behind the IME, its accessory strip, the
  // rail's resolved viewport or the layout's own bounds.
  const chromeBottom = Math.min(
    floatingSide ? height : (bottomPanel?.y ?? height),
    railViewport !== null ? railViewport.y + railViewport.height : height - insets.bottom,
    railChrome.keysStrip !== null
      ? railChrome.keysStrip.y - 8
      : height - Math.max(0, keyboardReservedHeight),
    menuRegion.y + menuRegion.height,
  );
  const chromeTop = Math.max(railViewport !== null ? railViewport.y : insets.top, menuRegion.y);
  // A tabletop or book fold is a hard edge for the menu too: it opens wholly on
  // the trigger's pane, so its last action scrolls instead of crossing the
  // hinge. The pane re-resolves on every fold change with the rest of the plan.
  const foldPane =
    pictureHinge !== null
      ? deriveAnchorPane({
          window: { width, height },
          safeArea: insets,
          anchor: overflowAnchor,
          hinge: pictureHinge,
        })
      : undefined;
  // The Duo menu is planned inward of its rail and inside that free area, so
  // its height is the room on the side it actually uses. Every other grammar
  // keeps the anchored top-bar card below.
  const duoMenu =
    railChrome.duoRail !== null
      ? deriveMirrorMenuRect({
          safeArea: insets,
          anchor: overflowAnchor,
          railX: railEdge,
          bottom: chromeBottom,
          bounds: foldPane,
          maxWidth: menuWidth,
          maxHeight: menuLimit,
        })
      : null;
  const foldMenu =
    duoMenu === null && foldPane !== undefined
      ? deriveMirrorMenuRect({
          safeArea: insets,
          anchor: overflowAnchor,
          railX: width - insets.right,
          bottom: chromeBottom,
          bounds: foldPane,
          maxWidth: menuWidth,
          maxHeight: menuLimit,
        })
      : null;
  // The iPhone menu hangs from the bar's own bottom edge, right-aligned to
  // More, and never taller than the room the IME leaves.
  const iphoneMenuTop =
    railChrome.topBar !== null
      ? railChrome.topBar.y + railChrome.topBar.height + 8
      : insets.top + 8;
  const iphoneMenuHeight = Math.max(0, Math.min(menuLimit, chromeBottom - iphoneMenuTop - 8));
  // Below the trigger when it is roomy enough, otherwise above it when that
  // side is roomier: a cramped Duo never gets an 8 pt menu.
  const menuBelow = overflowAnchor.y + overflowAnchor.height + 8;
  const menuRoomBelow = Math.max(0, chromeBottom - menuBelow - 16);
  const menuRoomAbove = Math.max(0, overflowAnchor.y - 8 - (chromeTop + 8) - 16);
  const menuHeight = Math.max(0, Math.min(menuLimit, Math.max(menuRoomBelow, menuRoomAbove)));
  const menuBelowFirst =
    menuRoomBelow >= Math.min(menuHeight, 160) || menuRoomBelow >= menuRoomAbove;
  // Right-aligned to More, clamped to the usable content on both sides.
  const menuX = Math.max(
    menuLeft,
    Math.min(overflowAnchor.x + overflowAnchor.width - menuWidth, menuRight - menuWidth),
  );
  const overflowRect: MirrorRect & { readonly bottom?: number } =
    duoMenu !== null
      ? floatingSide
        ? {
            ...duoMenu.rect,
            y: Math.max(
              chromeTop + 8,
              Math.min(
                sidePanel.y + (sidePanel.height - duoMenu.rect.height) / 2,
                chromeBottom - duoMenu.rect.height,
              ),
            ),
          }
        : duoMenu.rect
      : foldMenu !== null
        ? foldMenu.rect
        : iphone && railChrome.topBar !== null
          ? { x: menuX, y: iphoneMenuTop, width: menuWidth, height: iphoneMenuHeight }
          : {
              x: menuX,
              ...(floatingPanel !== null ? { bottom: height - floatingPanel.y + 8 } : {}),
              y: menuBelowFirst
                ? menuBelow
                : Math.max(chromeTop + 8, overflowAnchor.y - 8 - menuHeight),
              width: menuWidth,
              height: menuHeight,
            };
  // One way into the menu: when the IME leaves less than a row under the bar,
  // drop the IME instead of drawing a sliver of menu.
  const openOverflow = () => {
    if (railChrome.topBar !== null && keyboardVisible && overflowRect.height < 112)
      void dismissIme();
    setMenuPage("root");
    setOverflowOpen(true);
  };
  // A mounted menu re-plans through rotation, fold and IME changes on every
  // grammar. If it still cannot show a header and one row, ask the IME to leave
  // once per cramped interval; if that settles unusable, close it and return
  // focus to More. A successful resize keeps the page.
  const menuCramped =
    overflowOpen &&
    (duoMenu !== null ? duoMenu.cramped : overflowRect.height < MIRROR_MENU_MIN_HEIGHT);
  // The continuous cramped interval owns the one recovery deadline. An effect
  // run can end without ending the interval: geometry jitter, a page change or
  // a hide settling must neither cancel the wait nor start another.
  const crampedIntervalRef = useRef(0);
  const crampedIntervalSeq = useRef(0);
  /** Whether this interval already asked the IME to leave. */
  const crampedHideAskedRef = useRef(false);
  /** The one bounded wait for a claimed IME hide to show in the geometry. */
  const crampedRecoveryRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  /** Hand accessibility focus back to the trigger that owns the menu. */
  const focusOverflow = (interval: number) => {
    requestAnimationFrame(() => {
      // A newer cramped interval owns the menu: this restore is stale.
      if (crampedIntervalRef.current !== 0 && crampedIntervalRef.current !== interval) return;
      let tag: number | null = null;
      try {
        tag = findNodeHandle(overflowRef.current) ?? null;
      } catch {
        tag = null;
      }
      if (tag === null) return;
      try {
        AccessibilityInfo.setAccessibilityFocus(tag);
      } catch {
        // Best effort: no focus API, no trap.
      }
    });
  };
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- dismissIme reads the live grant; the interval keys on its external inputs
  useEffect(() => {
    const endInterval = () => {
      crampedIntervalRef.current = 0;
      crampedHideAskedRef.current = false;
      if (crampedRecoveryRef.current === null) return;
      clearTimeout(crampedRecoveryRef.current);
      crampedRecoveryRef.current = null;
    };
    /** Close the trapped page and return focus, once, for this interval. */
    const recover = (id: number) => {
      if (crampedIntervalRef.current !== id) return;
      endInterval();
      setOverflowOpen(false);
      focusOverflow(id);
    };
    if (!menuCramped) {
      endInterval();
      return;
    }
    if (crampedIntervalRef.current === 0) {
      const id = ++crampedIntervalSeq.current;
      crampedIntervalRef.current = id;
      crampedHideAskedRef.current = false;
      // One deadline from the first cramped observation, whatever the hide
      // answer says later and however the reported geometry jitters.
      crampedRecoveryRef.current = setTimeout(() => recover(id), MIRROR_MENU_IME_RECOVERY_MS);
    }
    const interval = crampedIntervalRef.current;
    if (keyboardVisible) {
      if (crampedHideAskedRef.current) return;
      crampedHideAskedRef.current = true;
      // oxlint-disable-next-line react/exhaustive-effect-dependencies -- dismissIme is a per-render closure over the live grant; the interval keys on its external inputs
      void dismissIme().then((message) => {
        // A recovery or a newer interval owns the menu now: a stale answer
        // must neither close it nor pull focus.
        if (crampedIntervalRef.current !== interval) return;
        // A refused hide cannot grow the menu. Leave the header-only sliver
        // with the page it trapped: close it, show the failure line and put
        // focus back on More. The closed menu clears the interval, so a
        // refusal is asked once, never retried in a loop.
        if (message !== null) recover(interval);
        // A success answer is not proof the IME left: Android can report the
        // hide while the panel stays up after a rotation. The interval's
        // deadline is already armed; only a real recovery ends it, so a
        // recovered menu keeps its page.
      });
      return;
    }
    // Keep the old reservation while a hide settles: only a settled state
    // proves the IME cannot give the menu more room. The interval deadline
    // already covers a reservation that never settles.
    if (keyboardReservedHeight > keyboardHeight) return;
    recover(interval);
  }, [menuCramped, keyboardVisible, keyboardReservedHeight, keyboardHeight, menuPage]);
  // The interval outlives no stage: a deadline still pending at unmount would
  // otherwise close and focus a tree that is gone, or the next screen's.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the IME recovery deadline is a timer tied to this stage's lifetime
  useEffect(
    () => () => {
      crampedIntervalRef.current = 0;
      if (crampedRecoveryRef.current === null) return;
      clearTimeout(crampedRecoveryRef.current);
      crampedRecoveryRef.current = null;
    },
    [],
  );
  const pictureRect: MirrorRect = railChrome.content;
  // The rail draws only with the chrome. While it is hidden the inactive page
  // takes its column back; an actionable recovery keeps chrome, so it keeps
  // the rail reserved.
  const inactiveRail = showChrome ? railChrome.duoRail : null;
  const inactiveSlot = deriveInactivePanelSlot({
    slot: pictureRect,
    window: { width },
    safeRight: insets.right,
    rail: inactiveRail,
  });
  // The inactive panel shares that slot but must still clear what the slot
  // can reach: the safe edges, the input deck, a drawn rail and the crease.
  // The retired floating capsule draws nothing, so it reserves nothing. It
  // centres inside this padding and scrolls when it overflows.
  const inactivePanelPadding = deriveInactivePanelPadding({
    window: { width, height },
    safeArea: insets,
    slot: inactiveSlot,
    hinge,
    inputDeck: trackpadDeck,
    rail: inactiveRail,
  });
  // The live view keeps its planned frame through a transient interruption;
  // only the inactive page takes the recovered slot.
  // Fit and Fill need the same viewport. Matching the displayed aspect can
  // make them identical, so resizing on zoom mode would toggle the layout.
  const overlayGalaxyAt = (
    chrome: MirrorChrome,
    moment: { readonly ime: boolean; readonly keyboard: number; readonly keys: boolean },
  ) =>
    Platform.OS === "android" &&
    pictureHinge === null &&
    trackpadDeck === null &&
    !moment.ime &&
    moment.keyboard === 0 &&
    !moment.keys &&
    chrome.banner === null &&
    !screenReader;
  const overlayGalaxy = overlayGalaxyAt(railChrome, {
    ime: keyboardVisible,
    keyboard: keyboardReservedHeight,
    keys: keysOpen,
  });
  const pageRect =
    mountPicture && MirrorView
      ? overlayGalaxy
        ? { x: 0, y: 0, width, height }
        : pictureRect
      : inactiveSlot;
  // The Match request asks for the picture slot as it will rest: the IME, the
  // key row and a notice gone, and the full-window overrides (the floating Duo
  // toolbar, the Android overlay grammar) read at rest too. Input keeps the
  // live pageRect above; only the virtual display is sized from this.
  const matchSize = matchRequestSize(
    deriveMatchRequestRect(
      restChrome,
      { width, height },
      {
        // The rail draws only with a layout; the picture goes full window exactly then.
        floating: restFloating.bottom !== null && restChrome.duoRailLayout !== null,
        overlay: overlayGalaxyAt(restChrome, { ime: false, keyboard: 0, keys: false }),
      },
    ),
  );
  // Any open dropdown owns the screen: the mirrored view must not see a touch
  // even if a platform draws a native surface above the dismiss layer.
  const dropdownOpen = pickerOpen || overflowOpen || helpOpen;
  // Menus and dialogs leave it hidden, so the bar never blinks over a live picture.
  useMirrorImmersiveStatusBar(mountPicture && props.active && props.foreground);
  // A capped notice band still keeps its text and dismissal: the action goes
  // compact before the picture does.
  const noticeCompact = (railChrome.banner?.height ?? 0) < 44;
  const controlsColumn = railChrome.vertical;
  // The chip rides the picture slot's first free corner: the slot already
  // clears the rail, bars and key row, and the planner adds the deck, fold and floating toolbar.
  const zoomChipRect =
    // Below 1.05 it would read 1.0× while offering to fit.
    showPicture && zoom.scale >= 1.05
      ? deriveZoomChipRect({
          picture: pictureRect,
          hinge,
          avoid: [trackpadDeck, floatingPanel].filter((rect) => rect !== null),
        })
      : null;

  // Comes and goes by itself, so it takes a free corner like the zoom chip and
  // no touch: a band here would move the picture and cancel a drag under way.
  const slowLinkRect =
    session.slowLink && showPicture && session.share?.phase === "sharing" && !dropdownOpen
      ? deriveZoomChipRect({
          picture: pictureRect,
          hinge,
          avoid: [trackpadDeck, floatingPanel, zoomChipRect].filter((rect) => rect !== null),
          size: { width: 260, height: 44 },
        })
      : null;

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
  // The remembered pick is a preselection for starting a share; once one is
  // in flight, native's current display is the identity the picker marks.
  const rememberedDisplayId =
    session.share === null || session.share.phase === "none" || session.share.phase === "ended"
      ? props.rememberedDisplayId
      : undefined;
  const choices = session.pendingOffer?.phase === "ready" ? session.pendingOffer.choices : null;
  /**
   * The window list was live once for this opening: its later absence is a
   * close, not an eternal wait. Reset when the opening retires.
   */
  const [windowOfferSeen, setWindowOfferSeen] = useState(false);
  if (session.pendingWindow === null) {
    if (windowOfferSeen) setWindowOfferSeen(false);
  } else if (session.pendingOffer !== undefined && !windowOfferSeen) {
    setWindowOfferSeen(true);
  }
  /**
   * The window list's one state while the chooser waits. A list that was live
   * and is gone is closed; a held error is a failure; the offer's own phase
   * names the rest.
   */
  const chooserState = windowListState(session.pendingOffer, {
    closed:
      windowOfferSeen && session.sourcePublication !== null && session.pendingOffer === undefined,
    failed: session.error !== null,
  });
  const waitingLabel = session.choosing
    ? windowListCopy.choosing()
    : chooserState === "failed"
      ? (session.error ?? windowListCopy.failed())
      : chooserState === "choices"
        ? windowListCopy.choices()
        : windowListCopy[chooserState]();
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

  const onlyDisplay =
    session.control.phase === "active" &&
    session.share?.phase === "sharing" &&
    session.share.target === "screen" &&
    session.share.displayId === session.sources.screen.currentDisplayId
      ? session.sources.screen.onlyDisplay
      : undefined;
  // Match gathering is a per-attachment default with a per-route opt-out: a
  // reconnect applies the saved preference again, while an explicit restore
  // survives it. A confirmed physical display starts over, because the user
  // left Match for a real screen. A Mac takeback within one attachment does
  // not rearm anything.
  const gather = useRef({ generation: session.generation, handled: false, optedOut: false });
  const physical =
    session.share?.phase === "sharing" &&
    session.share.target === "screen" &&
    session.share.displayId &&
    session.share.displayId !== "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a reconnect is a fresh attachment: rearm the Match default unless the user opted out
  useLayoutEffect(() => {
    if (gather.current.generation === session.generation) return;
    gather.current.generation = session.generation;
    if (!gather.current.optedOut) gather.current.handled = false;
  }, [session.generation]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- rearm the Match default when the Mac confirms a physical display
  useLayoutEffect(() => {
    if (!physical) return;
    gather.current.handled = false;
    gather.current.optedOut = false;
  }, [physical]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- apply the saved default when the Mac first confirms Match control
  useEffect(() => {
    const state = gather.current;
    if (state.handled || onlyDisplay === undefined) return;
    if (!onlyDisplay && !preferencesReady) return;
    state.handled = true;
    if (onlyDisplay || !mirrorGatherOnMatch || state.optedOut) return;
    const current = sessionRef.current;
    void current.setOnlyDisplay(true).then((error) => {
      if (error && sessionRef.current.control.presentationKey === current.control.presentationKey) {
        setNotice(error);
      }
    });
  }, [onlyDisplay, preferencesReady, mirrorGatherOnMatch, session.generation]);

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
      setPicker(null);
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
      event: { type: "hold", key: "popover", on: pickerOpen || waitingForWindow },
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
  }, [pickerOpen, waitingForWindow, screenReader, session.disconnecting]);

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
  // actions hold it through the controls' own chrome hold.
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
  const pickerAnchor = picker === "windows" ? overflowAnchor : displayAnchor;
  // The Duo rail is a full-height column: across a horizontal fold the card may
  // use either clear pane, the trigger's own side first, so a keyboard over the
  // lower pane no longer hides Display and Window from the upper one.
  const pickerBounds =
    controlsColumn && railChrome.duoRail !== null
      ? deriveRailPickerBounds({
          window: { width, height },
          safeArea: insets,
          hinge: pictureHinge,
          keyboardHeight,
          trigger: pickerAnchor,
          rail: railChrome.duoRail,
          fallback: layout.popoverBounds,
        })
      : layout.popoverBounds;
  const popoverSlot = derivePopoverSlot({
    window: { width, height },
    safeArea: insets,
    rail: pickerAnchor,
    bounds: pickerBounds,
    inputDeck: trackpadDeck,
    keyboardHeight,
  });
  // One reachability gate for every real Display action, not only the docked dock.
  // The Duo rail owns its card: it never docks into the tabletop deck.
  const deckDocked = !controlsColumn && layout.capsule.mode === "docked";
  const panelReachable = deckDocked ? isDeckPanelReachable(layout.deck) : popoverSlot !== null;

  const openPopover = (
    origin: RefObject<ElementRef<typeof Pressable> | null> = displayRef,
    kind: "screens" | "windows" = "screens",
  ): boolean => {
    if (waitingForWindow) return false;
    // A held Spaces shortcut or closed-state toggle must not orphan a newer
    // opening: only begin while nothing is live.
    if (!mayBeginOpening(openingRef.current)) return false;
    // A pane with no room for the card would open an unreachable card; the
    // deck plan and the rail slot both refuse it, before any side effect.
    if (!panelReachable) return false;
    openingOriginRef.current = origin;
    openingRef.current = beginOpening(session.captureToken(), controlTag(origin));
    pendingFocusRef.current = null;
    setPicker(kind);
    return true;
  };

  /**
   * One dismissal path: the trigger, the scrim, Android back and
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
    setPicker(null);
  }, []);

  // The restore waits one frame: by then the overlay host has rendered the
  // removed entry, so focus never targets a card that is still present. Every
  // condition is rechecked at delivery; the frame is harmless otherwise.
  useEffect(() => {
    if (pickerOpen) return;
    const pending = pendingFocusRef.current;
    if (pending === null) return;
    pendingFocusRef.current = null;
    const frame = requestAnimationFrame(() => {
      if (openingRef.current !== pending) return;
      if (!props.isRouteActive()) return;
      if (!sameToken(sessionRef.current.captureToken(), pending.token)) return;
      const originTag = controlTag(openingOriginRef.current);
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
    // A stage that unmounts (or reopens) before the frame must not leave the
    // restore scheduled against a tree that no longer draws the button.
    return () => cancelAnimationFrame(frame);
  }, [pickerOpen, props.isRouteActive]);

  // The menu was the one anchored surface that dropped focus on close: its
  // Close, escape and scrim all just unmounted it. When it closes and no
  // other anchored surface took over, hand focus back to the More trigger.
  const overflowWasOpen = useRef(false);
  useEffect(() => {
    const wasOpen = overflowWasOpen.current;
    overflowWasOpen.current = overflowOpen;
    if (!wasOpen || overflowOpen || pickerOpen || helpOpen) return;
    const frame = requestAnimationFrame(() => {
      let tag: number | null = null;
      try {
        tag = findNodeHandle(overflowRef.current) ?? null;
      } catch {
        tag = null;
      }
      if (tag === null) return;
      try {
        AccessibilityInfo.setAccessibilityFocus(tag);
      } catch {
        // Best effort: no focus API, no trap.
      }
    });
    return () => cancelAnimationFrame(frame);
  }, [overflowOpen, pickerOpen, helpOpen]);

  // Android's live region on the banner speaks a new notice; iOS ignores live
  // regions, so announce it once there. session.error keeps its own session
  // announcement and is not repeated here.
  const lastNotice = useRef<string | null>(null);
  useEffect(() => {
    if (notice === null) {
      lastNotice.current = null;
      return;
    }
    if (lastNotice.current === notice) return;
    lastNotice.current = notice;
    if (Platform.OS !== "ios" || !props.isRouteActive() || AppState.currentState !== "active")
      return;
    AccessibilityInfo.announceForAccessibility(notice);
  }, [notice, props.isRouteActive]);

  // Android hardware back closes the popover; the route itself is guarded by
  // beforeRemove above. A listener left over from a blurred or hidden opening
  // must not swallow Back, so consumption is decided at delivery against the
  // opening that registered it. The window chooser is a separate native dialog
  // window, so its Back never reaches this listener.
  useEffect(() => {
    if (!pickerOpen || !showChrome) return;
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
  }, [pickerOpen, showChrome, props.isRouteActive, closePopover]);

  /** Outside tap and Back share one rule: pop a submenu, then close. */
  const dismissOverflow = () => {
    if (menuPage !== "root") setMenuPage("root");
    else setOverflowOpen(false);
  };

  /**
   * Help's one dismissal: focus returns to the control that opened it,
   * resolved against the layout at close time, so a folded `?` hands focus
   * to More instead of a trigger that is no longer drawn.
   */
  const closeHelp = useCallback(() => {
    setHelpOpen(false);
    const origin = helpOriginRef.current;
    requestAnimationFrame(() => {
      const target = origin === "help" && helpButtonVisible ? helpRef : overflowRef;
      let tag: number | null = null;
      try {
        tag = findNodeHandle(target.current) ?? null;
      } catch {
        tag = null;
      }
      if (tag === null) return;
      try {
        AccessibilityInfo.setAccessibilityFocus(tag);
      } catch {
        // Best effort: no focus API, no trap.
      }
    });
  }, [helpButtonVisible]);

  /** Open Help and remember which control did it, for the focus restore. */
  const openHelp = (origin: "help" | "more") => {
    helpOriginRef.current = origin;
    setHelpOpen(true);
  };

  // Android hardware Back pops one overflow submenu level before closing the
  // anchored surface, and closes the help sheet first. A listener left from a
  // blurred route must not swallow Back, so delivery re-checks the live route
  // even though the menu closes when the route goes inactive.
  const isRouteActive = props.isRouteActive;
  useEffect(() => {
    if ((!overflowOpen && !helpOpen) || !showChrome) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      if (!isRouteActive()) return false;
      if (helpOpen) {
        closeHelp();
        return true;
      }
      if (menuPage !== "root") {
        setMenuPage("root");
        return true;
      }
      setOverflowOpen(false);
      return true;
    });
    return () => subscription.remove();
  }, [overflowOpen, helpOpen, menuPage, showChrome, isRouteActive, closeHelp]);

  const interact = () => {
    dispatchChrome({ event: { type: "interact" }, env: chromeEnvRef.current, now: Date.now() });
  };

  const exitAfterDisconnect = () => {
    leavingRef.current = true;
    props.onClose();
  };

  /**
   * The exit's Disconnect keeps the controls' one confirmation: the token is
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

  // The switch is offered only while the split actually leaves a deck to
  // control: with the keyboard over the lower pane, on and off draw the same
  // picture, so "Split at fold" would promise a split that never renders.
  const showSplitToggle =
    Platform.OS === "ios" &&
    hinge?.orientation === "horizontal" &&
    hinge.bent === null &&
    splitAtFoldRenders({
      window: { width, height },
      safeArea: insets,
      hinge,
      screenReader,
      keyboardHeight,
    });

  const popoverCardStyle: ViewStyle = useMemo(() => {
    const cardPosition = (slot: MirrorRect, margin: number) => {
      const width = Math.min(288, slot.width - 2 * margin);
      const start =
        picker === "windows" ? pickerAnchor.x + pickerAnchor.width - width : pickerAnchor.x;
      const left = Math.max(slot.x + margin, Math.min(start, slot.x + slot.width - margin - width));
      return { left, width };
    };
    if (floatingSide) {
      const top = Math.max(chromeTop + 8, Math.min(pickerAnchor.y, chromeBottom - 272));
      const cardWidth = Math.min(360, menuWidth);
      return {
        position: "absolute",
        top,
        left: railEdge - 8 - cardWidth,
        width: cardWidth,
        maxHeight: chromeBottom - top - 8,
      };
    }
    if (deckDocked && layout.deck !== null) {
      // The deck plan owns the docked card: inline under the rail when
      // the deck holds it, beside the rail on a wide short deck, or in
      // the upper pane when the keyboard covers the deck.
      const card = layout.deck.panel.rect;
      const base: ViewStyle = {
        position: "absolute",
        ...cardPosition(card, 0),
        maxHeight: card.height,
      };
      // Above the rail the card grows up from its trigger; a top anchor
      // would leave a short list floating far from the control it belongs to.
      return layout.deck.panel.placement === "above"
        ? { ...base, bottom: height - (card.y + card.height) }
        : { ...base, top: card.y };
    }
    // Clamp to the space above the control anchor so a long list never
    // extends past the safe top, in landscape or with the keyboard up.
    if (popoverSlot === null) {
      // The mount gate refuses this opening, so this style is never drawn.
      return { position: "absolute", left: 0, width: 0, maxHeight: 0 };
    }
    if (popoverSlot.kind === "sheet") {
      const sheet = popoverSlot.rect;
      return {
        position: "absolute",
        ...cardPosition(sheet, 0),
        top: sheet.y,
        maxHeight: sheet.height,
      };
    }
    // The card is anchored to the same rail rect the controls draw in, so it
    // cannot drift from its trigger, and it never grows past the safe top.
    const slot = popoverSlot.rect;
    const { left, width: slotWidth } = cardPosition(slot, barInset);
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
      left,
      width: slotWidth,
      top: slot.y + Math.max(0, (slot.height - columnHeight) / 2),
      maxHeight: columnHeight,
    };
  }, [
    layout,
    deckDocked,
    height,
    popoverSlot,
    picker,
    pickerAnchor,
    barInset,
    floatingSide,
    chromeBottom,
    railEdge,
    menuWidth,
    chromeTop,
  ]);

  // The capsule shortcut keeps the conservative R1 policy (labels shown,
  // normal type scale) AND must prove from this pane's own width that the
  // extra control does not crowd Disconnect, Display or the zoom switch. The
  // model is the single stage decision, so a test covers the policy, not just
  // arithmetic.
  const spacesOwnership = session.sources.screen.spacesOwnership;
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
  const held = pickerOpen && showChrome && panelReachable ? opening : null;
  /** The live opening this render can no longer draw; retired before paint. */
  const unreachableOpening = pickerOpen && showChrome && !panelReachable ? opening : null;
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
    setPicker(null);
  }, [unreachableOpening]);
  const toggleDisplay = makeToggle(() => openingRef.current, held);
  const menuOwner = useRef<symbol | null>(null);
  const menuToken = overflowOpen ? session.captureToken() : null;
  const menuRender = useMemo(() => (overflowOpen ? Symbol() : null), [overflowOpen]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the per-open symbol is a lifetime registry: the ref names the render that owns the menu until it unmounts
  useLayoutEffect(() => {
    menuOwner.current = menuRender;
    return () => {
      menuOwner.current = null;
    };
  }, [menuRender]);
  const canDispatchMenu = () =>
    menuRender !== null &&
    menuOwner.current === menuRender &&
    menuToken !== null &&
    props.isRouteActive() &&
    sameToken(sessionRef.current.captureToken(), menuToken);
  const requestControl = () => {
    void session.requestMirrorControl().then((error) => {
      if (error && sessionRef.current.sources === session.sources) setNotice(error);
    });
  };
  // Short landscape moves Keyboard to the top bar. A key strip owns the bottom
  // band, so keep the request above it and leave its dismissal reachable.
  const corner = railChrome.keyboardInTopBar ? null : railChrome.keyboardButton;
  const requestRight = corner ? width - corner.x + 8 : insets.right + barInset;
  const requestBottom = corner ? corner.y + corner.height : pictureRect.y + pictureRect.height;
  const requestWidth = width - requestRight - insets.left - barInset;
  const canDispatch = makeDispatchGate(() => openingRef.current, held);
  const isOpeningLive = makeOpeningLive({
    getCurrent: () => openingRef.current,
    held,
    isRouteActive: props.isRouteActive,
    captureToken: () => sessionRef.current.captureToken(),
  });
  const onOpenDisplay = () => {
    interact();
    const decision = toggleDisplay();
    if (decision.close !== null) {
      closePopover(decision.close);
      return;
    }
    // Only an opening that was actually admitted owns the shared slot.
    if (decision.open) openPopover(displayRef);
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

  return (
    <View collapsable={false} pointerEvents="box-none" className="flex-1 bg-black">
      {/* Screen-reader order: controls first, then the picture. */}
      <View
        collapsable={false}
        pointerEvents="box-none"
        style={{ zIndex: 10 }}
        className="absolute inset-0"
      >
        {/* One group for the controls a dropdown covers. accessibilityViewIsModal
            only isolates siblings on iOS; Android traversal follows
            importantForAccessibility, so the whole background leaves the tree
            while a dropdown is open and comes back when it closes. */}
        <View
          testID="mirror-background-controls"
          collapsable={false}
          pointerEvents="box-none"
          className="absolute inset-0"
          accessibilityElementsHidden={dropdownOpen}
          importantForAccessibility={dropdownOpen ? "no-hide-descendants" : "auto"}
        >
          {showChrome ? (
            railChrome.vertical && railChrome.duoRailLayout !== null ? (
              <MirrorDuoRail
                layout={railChrome.duoRailLayout}
                floating={floatingPanel !== null}
                floatingSide={floatingSide}
                {...(floatingPanel !== null && sidePanel !== null
                  ? { onDockChange: setDockRight }
                  : {})}
                displayButtonRef={displayRef}
                helpButtonRef={helpRef}
                overflowButtonRef={overflowRef}
                displayName={displayName}
                displayDisabled={session.acting || session.disconnecting}
                displayOpen={popoverOpen}
                onOpenDisplay={onOpenDisplay}
                onDisconnect={disconnectFromExit}
                onHelp={() => openHelp("help")}
                onOverflow={openOverflow}
                helpVisible={helpButtonVisible}
                helpOpen={helpOpen}
                overflowOpen={overflowOpen}
                keyboard={railKeyboard}
                inputMode={inputModeControl ?? null}
                onScrollOffset={setRailScroll}
              />
            ) : railChrome.topBar !== null ? (
              <MirrorTopBar
                rect={railChrome.topBar}
                displayButtonRef={displayRef}
                helpButtonRef={helpRef}
                overflowButtonRef={overflowRef}
                displayName={displayName}
                displayDisabled={session.acting || session.disconnecting}
                displayOpen={popoverOpen}
                onOpenDisplay={onOpenDisplay}
                onDisconnect={disconnectFromExit}
                onHelp={() => openHelp("help")}
                onOverflow={openOverflow}
                helpVisible={helpButtonVisible}
                helpOpen={helpOpen}
                overflowOpen={overflowOpen}
                keyboard={railChrome.keyboardInTopBar ? (keyboardControl ?? null) : null}
                inputMode={inputButtonVisible ? (inputModeControl ?? null) : null}
              />
            ) : null
          ) : null}

          {showChrome ? (
            <MirrorCornerButtons
              keyboardRect={
                railChrome.vertical || railChrome.keyboardInTopBar
                  ? null
                  : railChrome.keyboardButton
              }
              clipboardRect={railChrome.clipboardButton}
              keyboard={keyboardControl ?? null}
            />
          ) : null}

          {zoomChipRect !== null ? (
            <MirrorZoomChip
              rect={zoomChipRect}
              scale={zoom.scale}
              onFit={() => selectZoomMode("fit")}
            />
          ) : null}
          {slowLinkRect !== null ? (
            <View
              testID="mirror-slow-link"
              pointerEvents="none"
              style={{
                position: "absolute",
                left: slowLinkRect.x,
                top: slowLinkRect.y,
                width: slowLinkRect.width,
                height: slowLinkRect.height,
              }}
              className="items-center justify-center rounded-full border border-white/15 bg-black/60 px-3"
            >
              <AppText
                accessibilityLiveRegion="polite"
                numberOfLines={2}
                adjustsFontSizeToFit
                className="text-center text-xs font-t3-medium text-[#F5F5F5]"
              >
                {mirrorStatusCopy.slowLink()}
              </AppText>
            </View>
          ) : null}

          {railChrome.device === "galaxy" &&
          showPicture &&
          session.canRequestMirrorControl &&
          !dropdownOpen &&
          requestBottom - pictureRect.y >= roundChromeSize &&
          requestWidth >= roundChromeSize ? (
            <View
              style={{
                position: "absolute",
                right: requestRight,
                bottom: height - requestBottom,
                maxWidth: requestWidth,
              }}
            >
              <Button
                tone="primary"
                label={gt`Request control`}
                onPress={() => {
                  if (!props.isRouteActive() || !mayBeginOpening(openingRef.current)) return;
                  requestControl();
                }}
              />
            </View>
          ) : null}

          {railChrome.keysStrip !== null ? (
            <MirrorKeyStrip
              rect={railChrome.keysStrip}
              disabled={keyRow?.disabled ?? true}
              onPress={keyRow?.onPress ?? (() => {})}
              screenReader={screenReader}
              {...(railChrome.vertical
                ? {}
                : {
                    onHide: closeKeys,
                    hideLabel: keyboardVisible ? gt`Hide keyboard` : gt`Close keys`,
                    hideIcon: keyboardVisible
                      ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                      : { ios: "xmark", android: "close" },
                  })}
            />
          ) : null}
        </View>

        {helpOpen ? (
          <MirrorHelpPopover
            anchor={helpAnchor}
            mode={inputModeControl?.mode ?? "directTouch"}
            window={{ width, height }}
            safeArea={floatingSide ? { ...insets, right: width - railEdge } : insets}
            bottomBound={chromeBottom}
            imeVisible={keyboardVisible}
            onDismissIme={dismissIme}
            fontScale={fontScale}
            onClose={closeHelp}
          />
        ) : null}

        {overflowOpen ? (
          <>
            {/* Sighted taps dismiss one level; Back pops the same way. */}
            <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={dismissOverflow} />
            <MirrorOverflowMenu
              rect={overflowRect}
              fontScale={fontScale}
              onRequestControl={
                session.canRequestMirrorControl
                  ? () => {
                      if (!canDispatchMenu()) return;
                      setOverflowOpen(false);
                      requestControl();
                    }
                  : undefined
              }
              page={menuPage}
              onPage={setMenuPage}
              onClose={() => setOverflowOpen(false)}
              onEscape={dismissOverflow}
              onOpenWindow={
                panelReachable &&
                (session.canRequestWindow ||
                  currentWindowLabel !== null ||
                  session.sources.window.offered ||
                  session.sources.window.offer !== undefined)
                  ? () => openPopover(overflowRef, "windows")
                  : null
              }
              input={
                !railChrome.vertical && !inputButtonVisible && inputModeControl
                  ? {
                      mode: inputModeControl.mode,
                      enabled: !inputModeControl.disabled,
                      onChange: inputModeControl.onSelect,
                    }
                  : undefined
              }
              scaling={{
                mode: zoom.mode,
                fitLabel: zoom.fitLabel,
                fillDisabled: !zoom.fillAvailable,
                enabled: zoom.available,
                onSelect: selectZoomMode,
                onReset:
                  zoom.mode === "fit" && zoom.fitAvailable && zoom.scale > 1
                    ? () => void zoom.run("fit")
                    : undefined,
              }}
              quality={{
                settings: session.quality.settings,
                busy: session.quality.busy,
                disabled: session.acting || session.disconnecting,
                note: session.quality.note,
                onChange: session.quality.change,
                fields: session.quality.fields,
                changeField: async (field, value) => {
                  const answer = await session.quality.changeField(field, value);
                  if (answer?.applied && field !== "bitrate") {
                    props.onRememberQuality?.(props.macId, field, value);
                  }
                },
                remembered: props.rememberedQuality,
              }}
              gatherOnMatch={
                preferencesReady && session.sources.screen.offered
                  ? { value: mirrorGatherOnMatch, onChange: setMirrorGatherOnMatch }
                  : null
              }
              resolution={
                preferencesReady &&
                (session.share?.phase === "starting" || session.share?.phase === "sharing") &&
                session.share.target === "screen"
                  ? { value: mirrorMaxStreamLongEdge, onChange: setMirrorMaxStreamLongEdge }
                  : undefined
              }
              frameRate={
                preferencesReady
                  ? {
                      value: mirrorFrameRate,
                      disabled:
                        session.share?.phase === "sharing" && session.share.target === "window",
                      onChange: setMirrorFrameRate,
                    }
                  : null
              }
              audio={
                session.sources.screen.mirrorAudio &&
                session.share?.phase === "sharing" &&
                session.share.target === "screen"
                  ? {
                      state: session.sources.screen.mirrorAudio,
                      onChange: (feature, enabled) => {
                        const revision = session.sources.screen.mirrorAudio?.revision;
                        const current = () =>
                          sessionRef.current.sources.screen.mirrorAudio?.revision === revision;
                        if (!revision || !current() || !canDispatchMenu()) return;
                        setNotice(null);
                        void session.setMirrorAudio(feature, enabled).then((error) => {
                          if (error && current()) setNotice(error);
                        });
                      },
                    }
                  : undefined
              }
              keys={{
                open: keysOpen || keyboardVisible,
                available: keyControl !== null,
                onToggle: () => {
                  if (keysOpen || keyboardVisible) {
                    closeKeys();
                  } else {
                    setKeysOpen(true);
                  }
                  // Spec §5.2: a direct toggle row dismisses the menu.
                  setOverflowOpen(false);
                },
              }}
              spaces={
                capsuleSpacesControl
                  ? {
                      value: `${capsuleSpacesControl.current} / ${capsuleSpacesControl.count}`,
                      row: (
                        <MirrorSpacesRow
                          spaces={session.sources.screen.spaces}
                          canSelect={session.sources.screen.canSelectSpaces}
                          ownership={spacesOwnership}
                          onSelect={props.onSelectSpace}
                          availableWidth={Math.max(0, menuWidth - 24)}
                        />
                      ),
                    }
                  : null
              }
              split={
                showSplitToggle && railChrome.device !== "iphone"
                  ? { value: splitAtFold, onChange: setSplitAtFold }
                  : null
              }
              help={helpButtonVisible ? null : () => openHelp("more")}
            />
          </>
        ) : null}

        {bannerText !== null && railChrome.banner !== null ? (
          <View
            testID="mirror-notice"
            collapsable={false}
            // A panel owns the screen while it is open: the notice keeps its
            // measured band and text, but its paint, touches and accessibility
            // leave together so it can neither cover Close nor take its tap.
            pointerEvents={dropdownOpen ? "none" : "box-none"}
            accessibilityElementsHidden={dropdownOpen}
            importantForAccessibility={dropdownOpen ? "no-hide-descendants" : "auto"}
            style={{
              position: "absolute",
              left: railChrome.banner.x,
              top: railChrome.banner.y,
              width: railChrome.banner.width,
              maxHeight: railChrome.banner.height,
              opacity: dropdownOpen ? 0 : 1,
            }}
          >
            <View
              pointerEvents="box-none"
              onLayout={(event) => {
                // Keep the full measurement so the Duo can expand the notice when the IME leaves.
                if (bannerText === null || (railChrome.vertical && noticeCompact)) return;
                const measured = event.nativeEvent.layout.height;
                if (!(measured > 0)) return;
                setNoticeBox((current) =>
                  current !== null &&
                  current.text === bannerText &&
                  Math.abs(current.height - measured) < 0.5
                    ? current
                    : { text: bannerText, height: measured },
                );
              }}
              className={`flex-row items-center gap-2 rounded-2xl bg-danger px-3 ${noticeCompact ? "py-0" : "py-2"}`}
            >
              {noticeCompact ? (
                <ScrollView
                  horizontal
                  bounces={false}
                  showsHorizontalScrollIndicator={false}
                  style={{ flexShrink: 1 }}
                >
                  <AppText
                    pointerEvents="none"
                    accessibilityLiveRegion="polite"
                    className="text-xs font-t3-medium text-danger-foreground"
                  >
                    {bannerText}
                  </AppText>
                </ScrollView>
              ) : (
                <AppText
                  pointerEvents="none"
                  accessibilityLiveRegion="polite"
                  className="min-w-0 flex-1 text-sm font-t3-medium text-danger-foreground"
                >
                  {bannerText}
                </AppText>
              )}
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="Dismiss notice"
                hitSlop={noticeCompact ? 12 : undefined}
                onPress={() => {
                  setNotice(null);
                  setErrorDismissed(true);
                }}
                className={`${noticeCompact ? "size-6" : "size-11"} items-center justify-center rounded-full`}
              >
                <SymbolView
                  name="xmark"
                  size={noticeCompact ? 14 : 18}
                  tintColorClassName="accent-danger-foreground"
                />
              </Pressable>
            </View>
          </View>
        ) : null}

        {pickerOpen && showChrome && panelReachable && opening !== null ? (
          <>
            <MirrorDismissLayer
              testID="mirror-display-scrim"
              onDismiss={() => {
                if (opening !== null) closePopover(opening);
              }}
            />
            <MirrorDisplayPopover
              key={opening.id}
              picker={picker}
              cardStyle={popoverCardStyle}
              sources={session.sources}
              windowEpoch={session.windowEpoch}
              getWindowEpoch={session.getWindowEpoch}
              currentDisplayId={session.shownScreen?.id}
              rememberedDisplayId={rememberedDisplayId}
              currentWindowLabel={currentWindowLabel}
              unavailableNotice={
                problem?.kind === "permissionDenied" && session.sources.deniedPermission
                  ? (problem.steps[0]?.label ?? null)
                  : session.unavailableNotice
              }
              displayNotice={bannerText}
              onlyDisplay={onlyDisplay}
              onOnlyDisplay={async (enabled: boolean) => {
                const current = () =>
                  isOpeningLive() &&
                  sessionRef.current.control.phase === "active" &&
                  sessionRef.current.sources.screen.controlRevision ===
                    session.sources.screen.controlRevision;
                if (!canDispatch() || !current() || sessionRef.current.sources !== session.sources)
                  return;
                setNotice(null);
                // The user's own answer outranks the default for the rest of
                // the route: a restore stays restored across a reconnect.
                gather.current.handled = true;
                gather.current.optedOut = !enabled;
                const error = await session.setOnlyDisplay(enabled);
                if (!current()) return;
                if (error) setNotice(error);
                else if (held !== null) closePopover(held);
              }}
              disabled={
                session.acting ||
                session.disconnecting ||
                session.control.phase === "requesting" ||
                session.control.phase === "pending" ||
                session.control.phase === "stopping"
              }
              liveOffer={session.sources.window.offer}
              onShareScreen={(displayId, label) => {
                if (session.acting || session.disconnecting) return;
                if (!canDispatch()) return;
                if (displayId && displayId === session.sources.screen.currentDisplayId) {
                  if (held !== null) closePopover(held);
                  return;
                }
                setNotice(null);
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
                    if (held !== null && session.share?.phase === "sharing") closePopover(held);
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
        testID="mirror-picture"
        style={{
          position: "absolute",
          left: pageRect.x,
          top: pageRect.y,
          width: pageRect.width,
          height: pageRect.height,
        }}
      >
        {mountPicture && MirrorView ? (
          <MirrorView
            key={zoom.key}
            ref={zoom.ref}
            startAt="fit"
            pointerEvents={dropdownOpen ? "none" : "auto"}
            pinchEnabled
            {...streamPreferences}
            matchRequestSize={matchSize ?? undefined}
            accessible={!waitingForWindow && !dropdownOpen}
            accessibilityElementsHidden={waitingForWindow || dropdownOpen}
            importantForAccessibility={
              waitingForWindow || dropdownOpen ? "no-hide-descendants" : "auto"
            }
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
            padding={inactivePanelPadding}
            problem={problem}
            retrying={retrying}
            canRetry={!actionable}
            opening={session.openingTo}
            onOpenDisplay={showChrome && panelReachable ? onOpenDisplay : undefined}
            onRetry={session.reload}
            onExit={props.onClose}
          />
        )}
        {showPicture && waitingForWindow ? (
          <MirrorWindowChooser
            state={chooserState}
            label={waitingLabel}
            choosing={session.choosing}
            choices={choices}
            disconnecting={session.disconnecting}
            padding={{
              top: insets.top + 12,
              bottom:
                layout.capsule.mode === "floating"
                  ? layout.capsule.bottom + MIRROR_CAPSULE_HEIGHT + 12
                  : 12,
              left: insets.left,
              right: insets.right,
            }}
            width={width}
            fontScale={fontScale}
            onChoose={(choiceId) => void session.chooseWindow(choiceId)}
            onCancel={session.cancelWindow}
          />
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

export function InactiveMirrorPanel(props: {
  readonly title: string;
  /** Action line under the title for foreign routes and guided closes. */
  readonly guidance: string | null;
  readonly loading: boolean;
  readonly error: string | null;
  readonly foreignMac: boolean;
  readonly closedReason: string | null;
  readonly recovery: ReturnType<typeof macRecoveryReason>;
  /** Free space inside the picture slot: safe edges, controls, rail, hinge. */
  readonly padding: MirrorPanelPadding;
  /** Guided diagnosis for the same state, or null when nothing is provable. */
  readonly problem: MirrorProblem | null;
  /** Native owns the retry: its Reconnecting line admits no competing action. */
  readonly retrying: boolean;
  /** Whether a retry can actually run: no live owner holds the connection. */
  readonly canRetry: boolean;
  /** The display or window this start is opening, from the pick itself. */
  readonly opening: string | null;
  /** The stage's Display card, when this state can actually open it. */
  readonly onOpenDisplay?: (() => void) | undefined;
  readonly onRetry: () => void;
  readonly onExit: () => void;
}) {
  const gt = useGT();
  const problem = props.problem;
  // A diagnosis speaks for the state; an opening name never argues with it and
  // never keeps spinning under it. A native retry owns its own line.
  const opening = problem === null && !props.retrying ? props.opening : null;
  // Retry keeps its old gates when there is no diagnosis; a diagnosis offers
  // it only where it named that affordance and a retry can actually run.
  const retry =
    !props.foreignMac &&
    !props.loading &&
    !props.retrying &&
    (problem !== null
      ? problem.action === "retry" && props.canRetry
      : props.error !== null || props.closedReason !== null);
  // Every state that can outlast a glance keeps an exit: a wait (loading, an
  // opening, a native retry) or a terminal line. The plain connected wait has
  // the chrome's own controls and stays quiet.
  const exit =
    props.loading ||
    opening !== null ||
    props.retrying ||
    props.foreignMac ||
    props.error !== null ||
    props.closedReason !== null ||
    problem !== null;
  const openingLine = opening !== null ? gt`Opening ${{ name: opening }}` : null;
  return (
    <ScrollView
      collapsable={false}
      className="flex-1"
      showsVerticalScrollIndicator={false}
      contentContainerStyle={{
        // Grow to the slot so a short panel centres, and let a tall one
        // overflow into a scroll instead of clipping its steps or buttons.
        flexGrow: 1,
        justifyContent: "center",
        alignItems: "center",
        gap: 16,
        paddingTop: props.padding.top,
        paddingBottom: props.padding.bottom,
        paddingLeft: props.padding.left + 32,
        paddingRight: props.padding.right + 32,
      }}
    >
      {/* The spinner's place is always held, so a wait starting or ending
          never moves the title or the buttons. */}
      <View className="h-8 items-center justify-center">
        {props.loading || openingLine !== null ? (
          <ActivityIndicator
            accessibilityLabel={openingLine ?? gt`Loading the mirror session`}
            color="#ffffff"
          />
        ) : null}
      </View>
      <AppText accessibilityRole="header" className="text-center text-lg text-white">
        {problem?.title ?? openingLine ?? props.title}
      </AppText>
      {problem !== null ? (
        <>
          <AppText className="text-center text-sm text-[#BFC1C7]">{problem.detail}</AppText>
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
                      step.state === "done" ? "text-sm text-[#BFC1C7]" : "text-sm text-white"
                    }
                  >
                    {step.state === "done" ? "✓" : "→"}
                  </AppText>
                  <AppText
                    className={
                      step.state === "done"
                        ? "min-w-0 flex-1 text-sm text-[#BFC1C7]"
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
        <AppText className="text-center text-sm text-[#BFC1C7]">
          {props.recovery === "macLocked"
            ? gt`After unlocking on the Mac, try connecting again.`
            : gt`Sign in to your account on the Mac, then try connecting again.`}
        </AppText>
      ) : props.guidance !== null ? (
        <AppText className="text-center text-sm text-[#BFC1C7]">{props.guidance}</AppText>
      ) : null}
      {/* A wait or a terminal line always offers an exit: leaving never waits
          on hung getters, and the removal guard confirms owned sessions while
          letting foreign, idle or failed ones go without teardown. */}
      {exit ? (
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
          {problem?.action === "openPermissions" ? (
            <Button
              label={gt`Open Settings`}
              icon="gearshape"
              tone="secondary"
              onPress={() => void Linking.openSettings()}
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
    </ScrollView>
  );
}
