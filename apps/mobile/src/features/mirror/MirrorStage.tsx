/**
 * The Mirror stage. Only drawn chrome takes touches (`box-none`); the native view owns pinch and
 * input. While a session is live the iOS edge swipe is off, since it would steal one-finger Mac
 * drags, and leaving asks to disconnect. A closed, failed or replaced session never blocks escape.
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
  Dimensions,
  findNodeHandle,
  Linking,
  Platform,
  Pressable,
  ScrollView,
  View,
  useWindowDimensions,
  type NativeSyntheticEvent,
  type ViewStyle,
} from "react-native";
import type { ElementRef, RefObject } from "react";
import { StackActions, useNavigation } from "@react-navigation/native";
import Constants from "expo-constants";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AndroidHingeObserver, type Hinge } from "../../native/AndroidHingeObserver";
import { useAndroidWindowInsets } from "../../native/AndroidWindowInsets";
import { NativeLayoutObserver } from "../../native/NativeLayoutObserver";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { mirrorFrameRateCap } from "../../lib/mirrorFrameRate";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import { useScreenReaderEnabled } from "../../lib/useScreenReaderEnabled";
import { isDevelopmentBuild } from "../../dev-mode";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { Button } from "../../components/ui/Button";
import { GlassSurface } from "../../components/ui/GlassSurface";
import * as Dialog from "../../components/ui/Dialog";
import {
  beginMirrorTextSelection,
  getOptionalAppShareMirrorView,
  isMirrorTextSelectionAvailable,
} from "../../../modules/appshare-mirror/src/index.ts";
import type {
  MirrorDropEvent,
  MirrorInputMode,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { ViewIntent } from "../connection/savedMacs";
import {
  closeHomeFiles,
  discardHomeFileDrop,
  isSendFilesAvailable,
} from "../send-files/sendFilesNative";
import { beginSend } from "../send-files/sendFilesSelection";
import { readLocalNetworkAccess } from "../../connection/homePairing";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { MirrorRegion } from "../layout/MirrorRegion";
import { isConnectionActionable, isDisplayOpeningBlocked } from "./mirrorGuards.ts";
import {
  MIRROR_CAPSULE_HEIGHT,
  MIRROR_CAPSULE_IDLE_MS,
  MIRROR_DOCKED_TOP_PAD,
  MIRROR_RAIL_IDLE_MS,
} from "./mirrorCapsuleMetrics";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { MirrorWindowChooser } from "./MirrorWindowChooser";
import type { MirrorZoomMode } from "./mirrorZoomMode.ts";
import {
  EMPTY_MIRROR_SCREEN_STATE,
  keepMirrorScreenState,
  readMirrorScreenState,
} from "./mirrorScreenState.ts";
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
  galaxyPictureSpansWindow,
  isDeckPanelReachable,
  MIRROR_HINGE_CLEARANCE,
  MIRROR_MENU_MIN_HEIGHT,
  splitAtFoldRenders,
  type MirrorPanelPadding,
  type MirrorRect,
} from "./mirrorLayout.ts";
import {
  deriveChooserPadding,
  deriveChooserSlot,
  deriveMatchRequestRect,
  deriveMirrorChrome,
  foldBarAuditLine,
  matchRequestSize,
  mirrorCompactWindow,
  restingChromeInput,
  windowIsSmallerThanScreen,
  type MirrorChromeInput,
} from "./mirrorChrome.ts";
import {
  MirrorCornerButtons,
  MirrorDismissLayer,
  MirrorHelpPopover,
  MirrorKeyStrip,
  MirrorTopBar,
  type MirrorMicrophoneControl,
} from "./MirrorChromeSurface";
import {
  MICROPHONE_ANSWER_TIMEOUT_MS,
  MICROPHONE_ARM,
  MICROPHONE_IDLE,
  microphoneAnswered,
  microphoneExpired,
  microphonePending,
  microphonePress,
  microphoneRefused,
  microphoneSent,
  microphoneSession,
  type MicrophoneCommand,
  type MicrophoneNotice,
  type MicrophoneState,
} from "./MicrophoneControl.ts";
import { MirrorOverflowMenu, type MirrorMenuPage } from "./MirrorOverflowMenu";
import type { MirrorModifierBits } from "./mirrorCommandKeys.ts";
import { mirrorKeysShown } from "./mirrorKeys.ts";
import { MirrorSpacesRow } from "./MirrorSpacesRow";
import {
  spacesMenuModel,
  type MirrorSpaceAdmission,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";
import {
  describeCloseGuidance,
  describeMicrophoneNotice,
  disconnectConfirmation,
  describeCloseReason,
  describeShareEndReason,
  macRecoveryReason,
  mirrorStatusCopy,
} from "./mirrorCopy";
import { mirrorStatusModel, pendingShareStatus, startingWaitFor } from "./mirrorStatusModel";
import { useStartingWait } from "./useStartingWait";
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
import { FoldFadeView, useFoldTransition } from "./useFoldTransition";
import { useMirrorPosture } from "./useMirrorPosture";
import { MirrorTouchpad } from "./MirrorTouchpad";
import { useMirrorZoomAccess } from "./mirrorZoomAccess.ts";
import { MirrorSystemBar } from "./MirrorSystemBar";
import { MirrorCropMap } from "./MirrorCropMap";
import { MirrorUpdate, useMirrorUpdate } from "./MirrorUpdate";
import {
  cropMapSize,
  cropHiddenEdges,
  deriveCropMapRect,
  isPictureCropped,
} from "./mirrorCropGeometry.ts";
import { useMirrorDisconnectName } from "./useMirrorDisconnectName";
import { useMirrorSession } from "./useMirrorSession";
import { useMirrorKeepAwake } from "./mirrorKeepAwake";
import type { MirrorRouteInactive } from "./mirrorPresence";
import { mirrorFillBounds, mirrorGeometryKey, mirrorPictureRect } from "./mirrorImmersive.ts";
import { mirrorInsetSources, resolveMirrorInsetPlan } from "./mirrorInsets.ts";
import {
  useAndroidSystemBarsHidden,
  useMirrorImmersiveStatusBar,
  useMirrorInsetHold,
} from "./useMirrorImmersive";

/** How long a claimed IME hide gets to move the observed geometry. */
const MIRROR_MENU_IME_RECOVERY_MS = 500;

/** The Mac's virtual display that takes this device's shape. */
const MATCH_DISPLAY_ID = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";
/** One item of the system's vertical bar, for anchoring a card beside it. */
const BAR_SLOT = 44;

/**
 * The device's Local Network answer, read from the existing native getter and
 * refreshed only when the app returns (the person may have changed it in
 * Settings). It never asks for the permission.
 */
function useLocalNetworkAccess() {
  const [access, setAccess] = useState(readLocalNetworkAccess);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the permission can change in Settings while the app is away, so it is read again on return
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

/** What the Mac published about the phone microphone. */
type MicAudioState = "off" | "pending" | "on" | "denied" | "unavailable";

/** The Mac's reason an off microphone is not plain off: only "replaced" exists. */
type MicNotice = "replaced";

function readMicNotice(audio: unknown): MicNotice | null {
  return (audio as { readonly micNotice?: unknown } | undefined)?.micNotice === "replaced"
    ? "replaced"
    : null;
}

/**
 * Fold one Mac publication into the button's state. The Mac's answer is the
 * state, and MicrophoneControl names the fallback each answer leaves.
 */
function foldMicrophone(
  state: MicrophoneState,
  inSession: boolean,
  mic: MicAudioState,
  notice: MicNotice | null,
): MicrophoneState {
  const next = microphoneSession(state, inSession);
  if (!inSession) return next;
  switch (mic) {
    case "on":
      return microphoneAnswered(
        next.phase === "arming" ? next : microphoneSent(next, MICROPHONE_ARM),
        "microphone.armed",
      );
    case "pending":
      return microphonePending(next);
    case "denied":
      return microphoneRefused(next);
    case "off":
      // While an arm awaits its first answer, an off is the publication from
      // before the tap, not a stop - also after the local wait expired, so a
      // late denial can still name the trust question. Once the Mac named a
      // state, off is its answer and the button goes idle.
      if (next.phase === "arming" && next.waiting !== "mac") return next;
      return microphoneAnswered(
        next,
        notice === "replaced" ? "microphone.replaced" : "microphone.stopped",
      );
    case "unavailable":
      return microphoneSession(next, false);
  }
}

/**
 * The session microphone: MicrophoneControl owns the state and the command,
 * the Mac's publication answers it, and the stage owns the wire call.
 */
function buildMicrophoneControl(input: {
  readonly previous: MicrophoneState;
  readonly inSession: boolean;
  readonly mic: MicAudioState;
  readonly notice: MicNotice | null;
  readonly onCommand: (command: MicrophoneCommand, sent: MicrophoneState) => void;
}): MirrorMicrophoneControl {
  const state = foldMicrophone(input.previous, input.inSession, input.mic, input.notice);
  // One press per closure: the second tap of a double tap reads the first
  // tap's in-flight state instead of the last publication.
  let current = state;
  return {
    state,
    onPress: () => {
      const press = microphonePress(current);
      current = press.state;
      if (press.command !== null) input.onCommand(press.command, press.state);
    },
  };
}

export function MirrorStage(props: {
  readonly macId: string;
  readonly revision: string;
  /** The saved-Mac press asked for this target; absent opens manual selection. */
  readonly intent?: ViewIntent | undefined;
  /**
   * This press's identity, the same one the route keys the stage with. The
   * screen's kept choices are filed under it, so a recreation restores them
   * and a new press does not inherit them. Absent keeps nothing.
   */
  readonly screenKey?: string;
  /** This press was already admitted once and is returning from a background. */
  readonly resuming?: boolean;
  /** The app and route are in front; a session connects only then. */
  readonly active: boolean;
  /**
   * The route may keep its authorized session mounted. True through a
   * foreground interruption (`inactive`), false only on a real leave.
   */
  readonly foreground: boolean;
  readonly isRouteActive: () => boolean;
  readonly subscribeToRouteInactive: (retire: (reason: MirrorRouteInactive) => void) => () => void;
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
   * This Mac's remembered Fit or Fill, applied once when the share's first
   * settled viewport arrives. Only the mode is restored: the native command
   * makes Fill the live cover, never a stored scale.
   */
  readonly rememberedZoomMode?: MirrorZoomMode;
  /** Keep a Fit or Fill the person chose for this Mac. */
  readonly onRememberZoomMode?: (macId: string, mode: MirrorZoomMode) => void;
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
  const androidWindowInsets = useAndroidWindowInsets();
  // The window's sources, resolved edge by edge: the cutout stays on the side
  // it sits on and the IME only raises the bottom. Without a native split
  // report the merged safe-area hook is the bars.
  const insetPlan = resolveMirrorInsetPlan({
    windowHeight: height,
    ...mirrorInsetSources({
      native: androidWindowInsets.insets,
      safeArea,
      keyboardHeight: keyboardReservedHeight,
    }),
  });
  const readerEnabled = useScreenReaderEnabled();
  const screenReader = readerEnabled === true;
  const localNetworkAccess = useLocalNetworkAccess();
  const navigation = useNavigation();
  /**
   * The route identity is the one key the kept record can be filed under.
   * Without it (a bare stage) nothing is kept or restored.
   */
  const screenKey = props.screenKey ?? "";
  const keepScreen = Platform.OS === "android" && screenKey !== "";
  /**
   * What this screen had before it was recreated. Samsung's guidance says
   * folding or unfolding recreates the activity, while the native session is
   * handed on; these choices come back with the screen instead of starting
   * over. iOS never reads the kept record.
   */
  const [keptScreen] = useState(() =>
    keepScreen ? readMirrorScreenState(screenKey) : EMPTY_MIRROR_SCREEN_STATE,
  );

  const [localMetrics, setLocalMetrics] = useState<NativeLayoutMetrics | null>(null);
  /** Stage-space Android crease; null after a clear event, never stale. */
  const [androidHinge, setAndroidHinge] = useState<Hinge | null>(null);
  const hinge = useMirrorPosture(localMetrics, androidHinge);
  // The native hinge flag survives even when no active crease divides the window.
  const sharedMetrics = useNativeLayoutMetrics();
  const reportedMetrics = localMetrics ?? sharedMetrics;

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
    props.resuming === true,
  );
  const actionable =
    session.connection !== null &&
    "owner" in session.connection &&
    session.connection.owner !== undefined &&
    isConnectionActionable(session.connection, props.macId);
  const foreignMac =
    session.connection !== null &&
    session.connection.phase !== "idle" &&
    session.connection.macId !== props.macId;
  const shareActive = session.share?.phase === "starting" || session.share?.phase === "sharing";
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
  // The one fact that hides the system bars below: a live picture in front owns
  // the screen. The glass extension follows it rather than an inset change: a
  // notched iPhone keeps its top inset while the bar is hidden, and a rotation
  // starts a fresh hold. iOS hides the status bar; Android hides both bars.
  const barsHidden = mountPicture && props.active && props.foreground;

  // The system bars' room is held across their hide (mirrorImmersive.ts), so
  // the picture, the toolbar and the vertical side bar lay out exactly as they did
  // with the bars; a new window geometry starts the hold over, keeping the
  // hidden fact. The IME's reserved slot still owns the bottom edge.
  const insetHold = useMirrorInsetHold({
    geometry: mirrorGeometryKey({ width, height, hinge }),
    insets: insetPlan.safeArea,
    metrics: reportedMetrics,
    barsHidden,
    keyboardOwnsBottom: keyboardReservedHeight > 0,
  });
  const insets = insetHold.insets;
  const metrics = insetHold.metrics;
  // The hinge and the window's traits pick the grammar, never iPad versus iPhone.
  const duoPhone = Platform.OS === "ios" && metrics?.hasHinge === true;
  // A window smaller than its screen (Slide Over, Split View, Stage Manager)
  // shares the top edge with the system's window buttons. Only iPadOS compares
  // window to screen; Android lays out from useWindowDimensions alone.
  const windowed =
    Platform.OS === "ios" &&
    !duoPhone &&
    windowIsSmallerThanScreen({ width, height }, Dimensions.get("screen"));
  /** The phone's top bar: a full-screen window compact in either axis. */
  const iphone =
    Platform.OS === "ios" &&
    !duoPhone &&
    !windowed &&
    mirrorCompactWindow({ window: { width, height }, metrics });
  const [splitAtFold, setSplitAtFold] = useState(true);
  const [picker, setPicker] = useState<"screens" | "windows" | null>(null);
  const pickerOpen = picker !== null;
  const popoverOpen = picker === "screens";
  const [chrome, dispatchChrome] = useReducer(chromeReducer, INITIAL_CHROME_STATE);
  const gt = useGT();
  const resolve = useMessages();
  const [notice, setNotice] = useState<string | null>(null);
  /** The anchored help sheet and overflow menu; never centered. */
  const [helpOpen, setHelpOpen] = useState(false);
  const [overflowOpen, setOverflowOpen] = useState(false);
  /** The overflow's open submenu page, owned here so hardware Back pops it. */
  const [menuPage, setMenuPage] = useState<MirrorMenuPage>("root");
  /** The standalone keys strip, toggled from the overflow menu. */
  const [keysOpen, setKeysOpen] = useState(false);
  /** The native Select text still is up: no Mac input is offered while it is. */
  const [textSelecting, setTextSelecting] = useState(false);
  /** The chooser's local search owns the IME: the Mac key row is not attached to it. */
  const [chooserSearching, setChooserSearching] = useState(false);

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
  /** One dropped file set at a time: a second drop during the leave is closed. */
  const dropInFlightRef = useRef(false);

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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- subscribes to the route leaving or going to the background
  useLayoutEffect(
    () =>
      // oxlint-disable-next-line react/exhaustive-effect-dependencies -- props is a new object every render and would resubscribe each time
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

  /** Current native owner: an opening captured under another one is retired. */
  const connectionOwner =
    session.connection !== null && "owner" in session.connection
      ? session.connection.owner
      : undefined;
  // A native retry in flight is not a terminal close: its reason would read as
  // final and wake the manual Retry the retry owner already owns. Only an
  // explicit native fact counts, never a retryable-looking reason.
  const retrying = session.connection?.phase === "reconnecting";
  const closedReason =
    session.connection?.phase === "closed" && !retrying
      ? (session.connection.reason ?? "closed")
      : null;
  // The publication the session actually holds: a waiting line may name a
  // reason only from this, never from the substituted empty catalog.
  const waitingSources = session.sourcePublication;
  // Retry cannot join a locked Mac or one under another account. So a share that ended there and
  // a sources publication that says so both name the step a person must take on the Mac, also
  // while a native retry shows its Reconnecting line.
  const recovery =
    !session.leaving && !foreignMac && !session.displaced
      ? (macRecoveryReason(closedReason) ??
        (waitingSources?.unavailable === "macLocked"
          ? "macLocked"
          : waitingSources?.unavailable === "otherUserOnScreen"
            ? "macSessionUnavailable"
            : null))
      : null;
  // One next step under the title for closes that name one; foreign routes
  // get their own action line instead, and recovery keeps its own hint.
  const closeGuidance =
    !session.leaving && !foreignMac && !session.displaced
      ? describeCloseGuidance(closedReason)
      : null;
  // A waiting live route names its reason only from the publication the session holds.
  // An inactive scene stays on screen: chrome may not act, and only a real leave ends it.
  const chromeInForeground = props.foreground && actionable && !session.loading && !foreignMac;
  const showChrome = props.active && chromeInForeground;
  // The phone microphone is offered only while the Mac publishes one; the
  // button keeps its slot and is disabled when no live picture can send.
  const micAudio = session.sources.screen.mirrorAudio;
  const microphoneOffered = showChrome && micAudio !== undefined && micAudio.mic !== "unavailable";
  const chromeInput: MirrorChromeInput = {
    window: { width, height },
    safeArea: insets,
    platform: Platform.OS === "android" ? "android" : "ios",
    hinge: pictureHinge,
    duo: duoPhone,
    iphone,
    keyboardReservedHeight: keyboardReservedHeight,
    keysOpen,
    windowed,
    microphone: microphoneOffered,
    // The stage observer's metrics once it reports, else the window's: the rail must use the safe
    // area and native limits it draws in. deriveMirrorChrome ignores a stale frame size.
    metrics,
  };
  const reservedChrome = deriveMirrorChrome(chromeInput);
  const foldPosture = reservedChrome.fold?.posture ?? null;
  const foldOpacity = useFoldTransition(foldPosture);
  // A fold page is geometry, not proof: a development build prints the crease
  // and the bar it must miss, so a device pass reads both rects from logcat.
  const foldBarAudit =
    pictureHinge !== null && reservedChrome.topBar !== null
      ? foldBarAuditLine(pictureHinge, reservedChrome.topBar)
      : null;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a dev-only log of measured fold geometry, an external sink
  useEffect(() => {
    if (foldBarAudit !== null && isDevelopmentBuild()) console.debug(foldBarAudit);
  }, [foldBarAudit]);
  // Full screen in every grammar: the tuck policy has hidden the chrome, so
  // nothing is reserved and the picture takes the window. The Duo rail floats
  // over the picture, so it tucks like the top strip; its reveal handle is the
  // way back.
  const chromeTucked = showChrome && mountPicture && !chrome.visible;
  // What the picture slot is with the temporary bands gone: the size a Match
  // request asks for, never the IME-reduced one. Input keeps the live chrome.
  const restChrome = deriveMirrorChrome(restingChromeInput(chromeInput));
  const showPicture = showChrome && shareActive && session.sources.unavailable === undefined;
  // What stays drawn through a foreground interruption: the window chooser,
  // the update line and the inline app grid are sheets, not gestures.
  const showPictureInForeground =
    chromeInForeground && shareActive && session.sources.unavailable === undefined;
  // A menu belongs to a live picture: when the share, route or connection
  // retires it, the anchored surfaces close with it before paint instead of
  // sitting over the error panel (the owner's "Can't reach this Mac" with
  // Scaling open).
  /* oxlint-disable react/set-state-in-effect -- closing before paint is the point: the overlay must not flash over the error panel */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the picture and route lifetime are external sources for menu state
  useLayoutEffect(() => {
    if (mountPicture && props.active) return;
    // Menus and the help sheet are gestures: they reset when the scene leaves
    // `.active` or the picture goes. The Display/App Windows card is a sheet:
    // it is retired by the route leaving, the connection changing or the
    // person dismissing it, not by a foreground interruption.
    setOverflowOpen(false);
    setMenuPage("root");
    setHelpOpen(false);
  }, [mountPicture, props.active]);
  /* oxlint-enable react/set-state-in-effect */
  // A single Mac window fixes input to Direct Touch: the hand toggle, the key
  // strip and the device frame-rate cap all belong to whole-display shares.
  const windowShareLive = session.share?.phase === "sharing" && session.share.target === "window";
  /** The window's size class and fold: a display change for the zoom and the keyboard. */
  const displayKey = `${metrics?.horizontalSizeClass ?? "unknown"} ${hinge === null ? "none" : "crease"}`;
  const zoom = useMirrorZoomAccess({
    macId: props.macId,
    owner: connectionOwner,
    generation: session.generation,
    busy: session.acting || session.disconnecting,
    windowShare: windowShareLive,
    display: displayKey,
    galaxy: Platform.OS === "android",
    // The Galaxy keeps the mode across a fold and a recreation; iOS picks
    // again for the new pane, as before.
    initialMode: keepScreen ? (keptScreen.zoom ?? undefined) : undefined,
    keepMode: Platform.OS === "android",
    onModeChange: keepScreen
      ? (mode) => keepMirrorScreenState(screenKey, { zoom: mode })
      : undefined,
    captureToken: session.captureToken,
    isRouteActive: props.isRouteActive,
    subscribeToRouteInactive: props.subscribeToRouteInactive,
    setNotice,
    rememberedMode: props.rememberedZoomMode,
    onRememberMode: (mode) => props.onRememberZoomMode?.(props.macId, mode),
  });
  const showFit = showPicture && zoom.fitAvailable;
  const waitingForWindow = !!session.pendingWindow;
  const chooserShowing = waitingForWindow || session.windowRestart !== null;
  // The chooser's field unmounts with it without a guaranteed blur: drop its
  // local-keyboard claim so the Mac key row comes back for the next screen.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the chooser is an external owner of this claim
  useEffect(() => {
    // oxlint-disable-next-line react/set-state-in-effect -- the chooser closing is the event that ends its keyboard claim
    if (!chooserShowing) setChooserSearching(false);
  }, [chooserShowing]);
  const MirrorView = useMemo(getOptionalAppShareMirrorView, []);
  // Select text is a native still on iOS only; elsewhere the row never exists.
  const textSelectionSupported = useMemo(() => isMirrorTextSelectionAvailable(), []);
  /**
   * The bar owns its controls whenever chrome shows: opening a picker or menu
   * never hides or collapses them (rail spec §4). The set never changes with
   * the grant or the fold; only the disabled state does.
   */
  const capsuleSlotFree = showChrome;
  /** The last publication's answer: a stop is a change from on, not fresh idle. */
  const microphoneState = useRef<MicrophoneState>(MICROPHONE_IDLE);
  // A tap is a local fact before the Mac's next publication: this re-render
  // records it as pending and starts its timeout.
  const [, refreshMicrophone] = useReducer((tick: number) => tick + 1, 0);
  /** The timeout's one act: free the button and draw the result. */
  const expireMicrophone = useCallback(() => {
    microphoneState.current = microphoneExpired(microphoneState.current);
    refreshMicrophone();
  }, []);
  const sessionMicrophone = buildMicrophoneControl({
    // oxlint-disable-next-line react/refs -- the previous publication is the fold's input; nothing else keeps that history
    previous: microphoneState.current,
    inSession: microphoneOffered && mountPicture,
    mic: micAudio?.mic ?? "unavailable",
    notice: readMicNotice(micAudio),
    onCommand: (command, sent) => {
      microphoneState.current = sent;
      refreshMicrophone();
      void session.setMirrorAudio(command, command === MICROPHONE_ARM).then((message) => {
        if (message === null) return;
        // The mic's own fallback names the refusal; the generic bridge line
        // ("This Mac is not offering that.") would replace it with less.
        if (microphoneState.current.notice !== null) return;
        setNotice(message);
      });
    },
  });
  // oxlint-disable-next-line react/refs -- records this publication for the next fold
  microphoneState.current = sessionMicrophone.state;
  const microphone = microphoneOffered ? sessionMicrophone : null;
  const microphonePhase = sessionMicrophone.state.phase;
  const microphoneWaiting = sessionMicrophone.state.waiting;
  // An unanswered command frees the button after a short wait. Once the Mac
  // names a state for it, its permission or trust sheet may stay open, so the
  // Mac owns the wait from then on; an expired wait is not timed again.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the timeout is a timer for the in-flight wire command
  useEffect(() => {
    if (microphonePhase !== "arming" && microphonePhase !== "disarming") return;
    if (microphoneWaiting !== null) return;
    const timer = setTimeout(expireMicrophone, MICROPHONE_ANSWER_TIMEOUT_MS);
    return () => clearTimeout(timer);
  }, [microphonePhase, microphoneWaiting, expireMicrophone]);
  const microphoneNotice = sessionMicrophone.state.notice;
  const shownMicrophoneNotice = useRef<MicrophoneNotice>(null);
  // The Mac's fallback notice reaches the stage's visible notice line; a held
  // notice is drawn once, and a cleared one may speak again later.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the Mac's published notice is an external source for the notice line
  useEffect(() => {
    if (microphoneNotice === shownMicrophoneNotice.current) return;
    shownMicrophoneNotice.current = microphoneNotice;
    if (microphoneNotice === null) return;
    // oxlint-disable-next-line react/set-state-in-effect -- the notice line must follow the Mac's publication
    setNotice(describeMicrophoneNotice(microphoneNotice));
  }, [microphoneNotice]);
  // The Keyboard switch folds into the rail. It draws whenever the slot is
  // free and is disabled - never removed - while no live grant can act.
  // Hiding is local, so a drawn IME stays dismissible after the grant ends.
  const keyboardDrawn = session.control.keyboardVisible || keyboardVisible;
  // The key row's one drawn state: the menu's Keys row and the bar's toggle
  // read this same value, so they never disagree with the strip.
  const keysShown = mirrorKeysShown({ keysOpen, keyboardReservedHeight });
  /**
   * The IME was up before the screen was recreated: ask it back once the new
   * control presentation can take it. A ref, not a drawn state - the toggle
   * follows the real IME, never an intention.
   */
  const keyboardRestore = useRef(keepScreen && keptScreen.keyboard === true);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- asks the native control presentation to bring the IME back
  useEffect(() => {
    if (!keyboardRestore.current) return;
    if (session.control.phase !== "active" || !session.control.canToggleKeyboard) return;
    keyboardRestore.current = false;
    void session.control.setKeyboard(true).then((message) => {
      if (message !== null) setNotice(message);
    });
  }, [session.control]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the screen's record in step with the drawn keyboard
  useEffect(() => {
    if (keepScreen) keepMirrorScreenState(screenKey, { keyboard: keyboardDrawn });
  }, [keepScreen, keyboardDrawn, screenKey]);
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
          // The person's answer outranks a restore still waiting for the grant.
          keyboardRestore.current = false;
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

  // Before consent, the switch changes only this viewer's preference. The rail
  // keeps the same controls in every mode: a window share draws the switch
  // disabled, because native interprets Touchpad only on a full-display grant
  // (the More menu says a window share uses Direct Touch).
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
  /** The input mode a recreated screen had, put back once the grant can take it. */
  const restoredInput = useRef<MirrorInputMode | null>(keepScreen ? keptScreen.input : null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the kept choice is restored through the native control presentation, which arrives after mount
  useEffect(() => {
    if (!keepScreen || inputModeControlState === null) return;
    const wanted = restoredInput.current;
    if (wanted !== null) {
      if (inputModeControlState.mode === wanted) {
        restoredInput.current = null;
      } else if (inputModeControlState.canSelect) {
        // One attempt: a refusal leaves the native mode on screen, never a loop.
        restoredInput.current = null;
        void inputModeControlState.select(wanted).then((message) => {
          if (message !== null) setNotice(message);
        });
      }
      return;
    }
    if (readMirrorScreenState(screenKey).input !== inputModeControlState.mode) {
      keepMirrorScreenState(screenKey, { input: inputModeControlState.mode });
    }
  }, [inputModeControlState, keepScreen, screenKey]);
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
          onPress: (usage: number, modifiers: MirrorModifierBits, repeat?: AbortSignal) => {
            if (!props.isRouteActive()) return;
            return keyControl.send(usage, modifiers, repeat).then((message) => {
              if (message !== null) setNotice(message);
              return message;
            });
          },
        };
  const pasteText = session.control.pasteText;
  const onPasteText =
    pasteText === null
      ? undefined
      : (text: string) => {
          void pasteText(text).then((message) => {
            if (message !== null) setNotice(message);
          });
        };
  // Where the system stands its bar on an edge, that bar is the one control set and it is
  // never tucked away or replaced by a floating toolbar.
  const railChrome = chromeTucked
    ? deriveMirrorChrome({ ...chromeInput, tucked: true })
    : reservedChrome;
  // The Flex control surface's touchpad: the lower page above the action row.
  const flexTouchpad = railChrome.fold?.posture === "flex" ? railChrome.fold.touchpad : null;
  // The system bar folds items into its own overflow; it never drops Help.
  // The Duo's system bar draws Help no more: it belongs in More there.
  const helpButtonVisible = railChrome.vertical ? false : railChrome.topBarHelp;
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
    // oxlint-disable-next-line react/refs -- the refs are read when the rail's Keyboard button is pressed, not here
    keyboardControl === undefined || keyboardControl === null
      ? null
      : keysShown
        ? {
            // The same act the strip's Hide button had: drop the IME if it
            // is up, and close the key row either way.
            checked: true,
            disabled: false,
            keysOnly: !keyboardVisible,
            onToggle: closeKeys,
          }
        : keyboardControl;
  // UIKit owns the system bar's item frames, so its menus and cards anchor to the bar's lane:
  // Display just under Disconnect at the top, More and Help at the foot where overflow grows.
  const railSide = (metrics?.verticalBarEdge ?? "none") === "left" ? "left" : "right";
  const barLane = railChrome.sideBarItems;
  const barSlot = (from: "top" | "bottom"): MirrorRect | null =>
    barLane === null
      ? null
      : {
          x: barLane.x,
          y:
            from === "top"
              ? barLane.y + BAR_SLOT
              : Math.max(barLane.y, barLane.y + barLane.height - BAR_SLOT),
          width: barLane.width,
          height: BAR_SLOT,
        };
  // The top bar draws its trailing round targets at the platform's round
  // size, with the bar's own gap and edge inset. The anchors read that same
  // geometry instead of guessing from the bar's right edge: index 0 is More,
  // index 1 is the `?` to its left.
  const roundChromeSize = Platform.OS === "android" ? 48 : 44;
  // A scoped bar rect already ends at the window's trailing margin.
  const barInset = railChrome.topBarScoped ? 0 : Platform.OS === "android" ? 12 : 16;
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
    barSlot("top") ??
    (railChrome.topBar !== null
      ? {
          x: railChrome.topBar.x + barInset + roundChromeSize + chromeGap,
          y: railChrome.topBar.y,
          width:
            Platform.OS === "android"
              ? roundChromeSize
              : Math.min(240, Math.max(0, railChrome.topBar.width - 200)),
          height: railChrome.topBar.height,
        }
      : { x: insets.left, y: insets.top, width: 0, height: 0 });
  const overflowAnchor: MirrorRect = barSlot("bottom") ??
    topBarTrailing(0) ?? { x: insets.left, y: insets.top, width: 0, height: 0 };
  // Help anchors to its own button, or to More when the bar folded it there.
  const helpAnchor: MirrorRect =
    barSlot("bottom") ??
    (!helpButtonVisible
      ? overflowAnchor
      : (topBarTrailing(1) ?? { x: insets.left, y: insets.top, width: 0, height: 0 }));
  // The rail's inward edge is the one exclusion for menus too: with a wider
  // native band than the safe inset, the bound is the panel's inner edge;
  // off the Duo it stays the safe inset. Counted once.
  const railEdge =
    railChrome.sideBar !== null
      ? railSide === "left"
        ? railChrome.sideBar.x + railChrome.sideBar.width
        : railChrome.sideBar.x
      : width - insets.right;
  const railViewport = railChrome.sideBarItems;
  // A rail-anchored menu stays on the rail's side of a vertical crease; the
  // layout's own popover area wins everywhere else (book half, tabletop deck).
  const menuBounds = layout.popoverBounds;
  const creaseRight =
    hinge?.orientation === "vertical"
      ? hinge.rect.x + hinge.rect.width + MIRROR_HINGE_CLEARANCE
      : null;
  const menuRegion =
    creaseRight === null
      ? menuBounds
      : railSide === "left"
        ? railEdge < creaseRight
          ? { ...menuBounds, x: railEdge, width: creaseRight - railEdge }
          : menuBounds
        : railEdge > creaseRight
          ? { ...menuBounds, x: creaseRight, width: railEdge - creaseRight }
          : menuBounds;
  const menuLeft = Math.max(railSide === "left" ? railEdge : insets.left, menuRegion.x) + 12;
  const menuRight =
    Math.min(
      railSide === "left" ? width - insets.right : railEdge,
      menuRegion.x + menuRegion.width,
    ) - 12;
  const menuWidth = Math.min(432, Math.max(0, menuRight - menuLeft));
  // Anchored menus never extend behind the IME, its accessory strip, the
  // rail's resolved viewport or the layout's own bounds.
  const chromeBottom = Math.min(
    height,
    railViewport !== null ? railViewport.y + railViewport.height : height - insets.bottom,
    railChrome.keysStrip !== null
      ? railChrome.keysStrip.y - 8
      : height - Math.max(0, keyboardReservedHeight),
    menuRegion.y + menuRegion.height,
  );
  const chromeTop = Math.max(railViewport !== null ? railViewport.y : insets.top, menuRegion.y);
  // The sheet is bounded by its pane, not a fixed height: it may use every
  // point the pane offers, and hugs its rows when they need less.
  const menuLimit = Math.max(0, chromeBottom - chromeTop);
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
  // The Duo menu is planned inward of its rail, so its height is the room on
  // the side it uses. Every other grammar keeps the anchored top-bar card.
  // `deriveMirrorMenuRect` plans inward of a right rail; a left rail keeps the
  // general card, clamped between the rail and the safe edge.
  const duoMenu =
    railChrome.sideBar !== null && railSide === "right"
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
    duoMenu === null && railChrome.sideBar === null && foldPane !== undefined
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
      ? duoMenu.rect
      : foldMenu !== null
        ? foldMenu.rect
        : railChrome.device === "iphone" && railChrome.topBar !== null
          ? { x: menuX, y: iphoneMenuTop, width: menuWidth, height: iphoneMenuHeight }
          : {
              x: menuX,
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
  const inactiveRail = showChrome ? railChrome.sideBar : null;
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
  // The picture keeps one frame through an interruption; only the inactive
  // page takes the recovered slot. Fit and Fill share it (a matching aspect
  // makes them identical). The Galaxy overlay spans the window - bar, key
  // strip and IME float over it - unless a screen reader needs the slot.
  const overlayGalaxy = galaxyPictureSpansWindow({
    platform: Platform.OS === "android" ? "android" : "ios",
    hinge: pictureHinge,
    inputDeck: trackpadDeck,
    screenReader,
  });
  // While the bars are away Fill reaches the glass, cleared only by the IME
  // or a laptop hinge; Fit keeps its planned slot. The Duo's system bar floats
  // over the picture, so nothing reserves its column: Fill takes the whole
  // window under it, and the top strip draws over the picture elsewhere.
  const fillBoundsFor = (chrome: typeof railChrome, picture: MirrorRect) =>
    chrome.vertical
      ? mirrorFillBounds({
          picture,
          window: { width, height },
          rail: null,
          hinge: pictureHinge,
        })
      : chrome.device === "duo"
        ? mirrorFillBounds({
            picture,
            window: { width, height },
            rail: chrome.sideBar,
            hinge: pictureHinge,
          })
        : (chrome.fold?.glass ?? undefined);
  const pageRect =
    mountPicture && MirrorView
      ? overlayGalaxy
        ? { x: 0, y: 0, width, height }
        : mirrorPictureRect({
            picture: pictureRect,
            windowWidth: width,
            windowHeight: height,
            keyboardHeight,
            keyboardReservedHeight,
            hinge: pictureHinge,
            posture: layout.posture,
            fill: zoom.mode === "fill",
            barsAway: insetHold.barsAway,
            bounds: fillBoundsFor(railChrome, pictureRect),
            topStrip: !railChrome.vertical,
          })
      : inactiveSlot;
  // The window chooser may use the free lower page under a laptop fold, which
  // the picture slot itself stops short of.
  const chooserSlot = deriveChooserSlot({
    window: { width, height },
    slot: pageRect,
    hinge: pictureHinge,
    keyboardHeight,
  });
  // The Match request asks for the picture slot as it will rest: the IME, the
  // key row gone, and the Android overlay grammar read at rest too. The same
  // glass extension applies, so at rest the request still equals the drawn
  // picture; input keeps the live pageRect above.
  const restingPicture = deriveMatchRequestRect(
    restChrome,
    { width, height },
    {
      overlay: overlayGalaxy,
      // The Duo's bar floats over the picture, so Match takes the whole window
      // and its display takes the Duo's aspect with no bands and no crop.
      floating: restChrome.vertical,
    },
  );
  const matchSize = matchRequestSize(
    mirrorPictureRect({
      picture: restingPicture,
      windowWidth: width,
      windowHeight: height,
      keyboardHeight: 0,
      keyboardReservedHeight: 0,
      hinge: pictureHinge,
      posture: layout.posture,
      fill: zoom.mode === "fill",
      barsAway: insetHold.barsAway,
      bounds: fillBoundsFor(restChrome, restingPicture),
      topStrip: !railChrome.vertical,
    }),
  );
  // Any open dropdown owns the screen: the mirrored view must not see a touch
  // even if a platform draws a native surface above the dismiss layer.
  const dropdownOpen = pickerOpen || overflowOpen || helpOpen;
  // Menus and dialogs leave it hidden, so the bar never blinks over a live picture.
  useMirrorImmersiveStatusBar(barsHidden);
  // Android's bars come back under an open sheet, whose own layout may need
  // them, and the hook follows the app state so a background and return never
  // leaves them stuck hidden.
  useAndroidSystemBarsHidden(barsHidden && !dropdownOpen);
  const controlsColumn = railChrome.vertical;
  // A crop with no way to see the rest is the defect this hint answers:
  // the map names what is off screen and the drag that reaches it.
  const cropMapRect =
    showPicture &&
    !chromeTucked &&
    !waitingForWindow &&
    !dropdownOpen &&
    zoom.visible !== null &&
    isPictureCropped(zoom.visible)
      ? deriveCropMapRect({
          picture: pictureRect,
          size: cropMapSize(zoom.picture ?? { width: 16, height: 10 }),
          hinge,
          avoid: trackpadDeck !== null ? [trackpadDeck] : [],
        })
      : null;
  // What Fill hides, for the sheet: the live viewport decides the edges, so a
  // taller Mac reads top and bottom instead, and the sentence keeps the exact
  // crop factor (1.25 never rounds to 1.3).
  const crop =
    zoom.mode === "fill" && zoom.visible !== null && isPictureCropped(zoom.visible)
      ? {
          scale: zoom.scale,
          edges: cropHiddenEdges(zoom.visible),
          dragPans:
            Platform.OS === "ios" &&
            (inputModeControlState?.mode ?? "directTouch") === "directTouch",
        }
      : null;
  // Match is the one mode that fills the Duo with no crop and no bands: offer
  // it only when the Mac's shape is far enough from the stage's (over 10%).
  const matchDisplay =
    session.sources.screen.displays.find((display) => display.id === MATCH_DISPLAY_ID) ?? null;
  const stageAspect = height > 0 ? width / height : 1;
  const pictureAspect =
    zoom.picture !== null && zoom.picture.height > 0
      ? zoom.picture.width / zoom.picture.height
      : stageAspect;
  const matchOffered =
    matchDisplay !== null &&
    Math.max(stageAspect, pictureAspect) / Math.min(stageAspect, pictureAspect) > 1.1 &&
    (session.share?.phase !== "sharing" || session.share.target !== "window") &&
    (session.share?.phase !== "sharing" || session.share.displayId !== MATCH_DISPLAY_ID) &&
    session.control.phase === "active" &&
    !session.acting &&
    !session.disconnecting;

  /** The gates the pure tuck policy reads; a ref keeps hold callbacks current. */
  // A fold page holds the controls: tucking would hand the crease to the picture.
  // The Duo's system rail is not a page: it floats over a picture that already
  // keeps off the fold, so a reported hinge alone must not pin it.
  const tuckBlocked =
    layout.posture === "laptop" ||
    foldPosture !== null ||
    (layout.posture === "book" && !reservedChrome.vertical);
  // The Duo rail is a column of targets, not a glance: it keeps a longer wait
  // than the top strip, and every rail press restarts it.
  const railIdle = reservedChrome.vertical;
  const chromeEnv = useMemo<ChromeEnv>(
    () => ({
      active: showChrome,
      floating: layout.capsule.mode === "floating",
      laptop: tuckBlocked,
      idleMs: railIdle ? MIRROR_RAIL_IDLE_MS : MIRROR_CAPSULE_IDLE_MS,
    }),
    [showChrome, layout.capsule.mode, tuckBlocked, railIdle],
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
    ? // oxlint-disable-next-line t3code/no-em-dash-copy -- joins two Mac-supplied names, as the session's own window label does
      [windowShare.app.trim(), windowShare.title.trim()].filter(Boolean).join(" — ") ||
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
   * names the rest. A manual retry owns the state while it runs or after it
   * failed, so the old owner's answer never paints over it.
   */
  const windowRestart = session.windowRestart;
  const chooserState =
    windowRestart?.phase === "failed"
      ? "failed"
      : windowRestart?.phase === "running"
        ? "pending"
        : windowListState(session.pendingOffer, {
            closed:
              windowOfferSeen &&
              session.sourcePublication !== null &&
              session.pendingOffer === undefined,
            failed: session.error !== null,
          });
  const waitingLabel =
    windowRestart?.phase === "failed"
      ? windowRestart.message
      : windowRestart?.phase === "running"
        ? windowListCopy.pending()
        : session.choosing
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
  // Files and Mirror share one Home route, so sending leaves Mirror first.
  // The row exists only on a connected session, which the route's beforeRemove
  // guard refuses to leave: ask here, keep the menu up, and open Send Files
  // only after the Mirror token is released.
  const openSendFiles = () => {
    if (macName === null || !isSendFilesAvailable()) return;
    const token = session.captureToken();
    const owner = ++routeConfirmOwner.current;
    const hold = (on: boolean) =>
      dispatchChrome({
        event: { type: "hold", key: "routeConfirm", on, owner },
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
            leavingRef.current = true;
            const selection = beginSend({
              macId: props.macId,
              revision: props.revision,
              name: macName.name,
            });
            setOverflowOpen(false);
            navigation.dispatch(StackActions.replace("SendFiles", { selection }));
          })
          .finally(() => hold(false));
      },
    });
  };
  // A file dropped on the Mirror. Native already copied it into a fresh send
  // run (its owner arrives with the event); one Home route means Mirror must
  // leave before that run can open, so the hand-off asks to disconnect exactly
  // like Send File, and a cancelled or failed one discards the copied files.
  const sendDroppedFiles = (drop: { owner: number; added: number; refused: number }) => {
    const discard = () => {
      try {
        closeHomeFiles(drop.owner);
      } catch {
        // A build without the module has nothing to close.
      }
    };
    if (drop.added === 0 || macName === null || !isSendFilesAvailable()) {
      discard();
      if (drop.added === 0 && macName !== null) setNotice(gt`Those files can’t be sent.`);
      return;
    }
    const token = session.captureToken();
    const owner = ++routeConfirmOwner.current;
    const hold = (on: boolean) =>
      dispatchChrome({
        event: { type: "hold", key: "routeConfirm", on, owner },
        env: chromeEnvRef.current,
        now: Date.now(),
      });
    hold(true);
    Dialog.confirm({
      title: gt`Send files to ${{ name: macName.name }}?`,
      message: gt`Mirror stops on this device. The files open on the next screen.`,
      confirmText: gt`Send Files`,
      cancelText: gt`Cancel`,
      onCancel: () => {
        hold(false);
        discard();
      },
      onConfirm: () => {
        void session
          .stopAndDisconnect(token)
          .then((message) => {
            if (message !== null) {
              setNotice(message);
              discard();
              return;
            }
            leavingRef.current = true;
            const selection = beginSend(
              { macId: props.macId, revision: props.revision, name: macName.name },
              drop.owner,
            );
            setOverflowOpen(false);
            navigation.dispatch(StackActions.replace("SendFiles", { selection }));
          })
          .finally(() => hold(false));
      },
    });
  };

  /**
   * A file dropped on the Mirror is a send: the send run shares the one Home
   * route, so Mirror leaves first, without a question - the drop was the
   * intent. The staged drop is adopted and sent by the send screen.
   */
  const onDropFiles = (event: NativeSyntheticEvent<MirrorDropEvent>) => {
    const drop = event.nativeEvent;
    if ("failed" in drop) {
      Dialog.alert(gt`Files not sent`, gt`The dropped files could not be opened.`);
      return;
    }
    if (!("token" in drop)) return;
    const { token } = drop;
    if (dropInFlightRef.current) {
      discardHomeFileDrop(token);
      return;
    }
    if (macName === null || !isSendFilesAvailable()) {
      discardHomeFileDrop(token);
      setNotice(
        macName === null
          ? gt`Connect to a Mac to send dropped files.`
          : gt`Sending files isn’t available in this build.`,
      );
      return;
    }
    dropInFlightRef.current = true;
    const action = session.captureToken();
    void session
      .stopAndDisconnect(action)
      .then(
        (message) => {
          if (message !== null) {
            setNotice(message);
            discardHomeFileDrop(token);
            return;
          }
          // The stage may be gone while the Mirror settled: the drop is
          // closed here rather than opened on a route nobody sees.
          if (!props.isRouteActive()) {
            discardHomeFileDrop(token);
            return;
          }
          leavingRef.current = true;
          const selection = beginSend({
            macId: props.macId,
            revision: props.revision,
            name: macName.name,
            dropToken: token,
          });
          navigation.dispatch(StackActions.replace("SendFiles", { selection }));
        },
        () => discardHomeFileDrop(token),
      )
      .finally(() => {
        dropInFlightRef.current = false;
      });
  };
  const closedReasonText = describeCloseReason(closedReason);
  const shareEndedReason = describeShareEndReason(
    session.share?.phase === "ended" ? (session.share.reason ?? "ended") : null,
  );
  // The first-picture wait's age, ticked while a start is pending. It says
  // nothing about the Mac; the line only stops sounding like a fresh start.
  const startingForMs = useStartingWait(session.share);
  const startWait =
    session.connection?.phase === "connected" ? startingWaitFor(startingForMs) : "starting";
  const startStalled = session.share?.phase === "starting" && startWait === "noPicture";
  // Not memoized: the copy resolves in the language on screen at call time.
  const status = mirrorStatusModel({
    loading: session.loading,
    connection: session.connection,
    share: session.share,
    // The update line carries the error whenever the sheets can draw, not
    // only while the chrome can act: an inactive scene must keep the start
    // title instead of surfacing a spent error as it.
    error: chromeInForeground || recovery !== null ? null : session.error,
    foreignMac,
    closedReason: closedReasonText,
    shareEndedReason,
    sources: waitingSources,
    startingForMs,
    windowWait: session.windowWait,
  });
  // A named window wait owns both ways out: retry the same window, or pick
  // another. The native start deadline outlives the stage only for a window;
  // a screen start closes at its own deadline first, leaving the plain Retry.
  const windowWaiting = status.kind === "windowWaiting";
  const startRetry = windowWaiting
    ? session.retryWindow
    : startStalled && session.share?.phase === "starting" && session.share.target === "window"
      ? session.restartWindow
      : null;

  // Reads only state already on this route: saved Macs and discovery stay null instead of being
  // probed, and Local Network is never requested. A native retry in flight keeps its own
  // Reconnecting line, so it is not diagnosed.
  const problem =
    session.loading || retrying || foreignMac || session.displaced === true || session.leaving
      ? null
      : classifyMirrorProblem({
          connection: session.connection,
          // No held publication is no reason: the substituted empty catalog
          // would read as a Mac offering nothing.
          sources: waitingSources,
          share: session.share,
          control: session.control.phase,
          savedMac: null,
          discovery: null,
          permissions: { localNetwork: localNetworkAccess },
          macVersion: session.sources.hostVersion ?? null,
          clientVersion: Constants.expoConfig?.version ?? null,
          windowIntent: props.intent === "window",
        });

  // The shared window's wait is why the frozen picture stopped moving. It
  // rides the existing update note, and the Mac's back message or the next
  // frame clears it.
  const windowWaitNote = problem?.kind === "windowWaiting" ? problem.title : null;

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
  // Match gathering is a per-attachment default with a per-route opt-out: a reconnect applies
  // the preference again unless the person restored displays. A confirmed physical display
  // starts over; a Mac takeback within one attachment rearms nothing.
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
    // oxlint-disable-next-line react/exhaustive-effect-dependencies -- a new generation is a reconnect, which must apply the saved default again
  }, [onlyDisplay, preferencesReady, mirrorGatherOnMatch, session.generation]);

  // Leaving a live session asks to disconnect first; the navigation after that disconnect passes
  // without asking again, even before React updates. Connecting or reconnecting cleans up
  // quietly. An idle, foreign, failed or closed session never blocks escape or starts teardown.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- guards the navigator's beforeRemove event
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native connection's owner and lifetime retire the card opened under them
  useEffect(() => {
    if (!actionable) {
      openingRef.current = null;
      pendingFocusRef.current = null;
      // oxlint-disable-next-line react/set-state-in-effect -- the connection ended outside React; the refs and the card must retire together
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
      // Every anchored dropdown holds the bar, not just the Display picker:
      // More and Help would otherwise lose their anchor to the idle tuck.
      event: { type: "hold", key: "popover", on: dropdownOpen || waitingForWindow },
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
  }, [dropdownOpen, waitingForWindow, screenReader, session.disconnecting]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a new share or Fit availability restarts the wait, as it did before
  useEffect(() => {
    dispatchChrome({ event: { type: "interact" }, env: chromeEnvRef.current, now: Date.now() });
    // oxlint-disable-next-line react/exhaustive-effect-dependencies -- these two are the triggers: each change restarts the idle wait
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
  // The vertical side bar is a full-height column: across a horizontal fold the card may
  // use either clear pane, the trigger's own side first, so a keyboard over the
  // lower pane no longer hides Display and Window from the upper one.
  const pickerBounds =
    controlsColumn && railChrome.sideBar !== null
      ? deriveRailPickerBounds({
          window: { width, height },
          safeArea: insets,
          hinge: pictureHinge,
          keyboardHeight,
          trigger: pickerAnchor,
          rail: railChrome.sideBar,
          edge: railSide,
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
  // The vertical side bar owns its card: it never docks into the tabletop deck.
  const deckDocked = !controlsColumn && layout.capsule.mode === "docked";
  const panelReachable = deckDocked ? isDeckPanelReachable(layout.deck) : popoverSlot !== null;
  // The exact reasons the opening guard below refuses: a pending window share
  // and a pane with no room for the card. The Display button reads the same
  // condition, so it is never announced enabled while a press can do nothing.
  const displayOpeningBlocked = isDisplayOpeningBlocked(waitingForWindow, panelReachable);

  const openPopover = (
    origin: RefObject<ElementRef<typeof Pressable> | null> = displayRef,
    kind: "screens" | "windows" = "screens",
  ): boolean => {
    // A pending window share, or a pane with no room for the card, would
    // orphan or hide it; the deck plan and the rail slot both refuse it,
    // before any side effect.
    if (displayOpeningBlocked) return false;
    // A held Spaces shortcut or closed-state toggle must not orphan a newer
    // opening: only begin while nothing is live.
    if (!mayBeginOpening(openingRef.current)) return false;
    openingOriginRef.current = origin;
    openingRef.current = beginOpening(session.captureToken(), controlTag(origin));
    pendingFocusRef.current = null;
    setPicker(kind);
    return true;
  };

  /**
   * Every dismissal lands here with its own opening: each is dismissed at most once, and an older
   * one can neither dismiss nor focus a newer one. Focus returns only after the card is gone, to
   * the same opening, while its connection and Display button still hold.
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- returns native screen reader focus after the card has left the screen
  useEffect(() => {
    if (pickerOpen) return;
    const pending = pendingFocusRef.current;
    if (pending === null) return;
    pendingFocusRef.current = null;
    const frame = requestAnimationFrame(() => {
      if (openingRef.current !== pending) return;
      // oxlint-disable-next-line react/exhaustive-effect-dependencies -- props is a new object every render and would cancel the pending frame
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- returns native screen reader focus after the menu has left the screen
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

  // The update line and the Display card's notice are sheets, not gestures:
  // they keep their sentence through `inactive` and act on nothing.
  // The window problem panel already carries the reason, so the session error
  // is not repeated as a notice under it.
  const windowProblemShown = props.intent === "window" && problem?.kind === "windowNotOffered";
  const actionLine =
    chromeInForeground && session.sources.deniedPermission !== "screenRecording"
      ? // A person leaving owns no failure line; an explicit notice still shows.
        (notice ?? (session.leaving || windowProblemShown ? null : session.error))
      : null;
  const livePicture = showPicture && MirrorView !== null && !waitingForWindow;
  // The update line is a sheet: it keeps its text through `inactive` and is
  // dismissed only by a real background or by the panel that covers it.
  const livePictureInForeground =
    showPictureInForeground && MirrorView !== null && !waitingForWindow;
  // Awake only for a live, in-front Mirror: connecting, failed, ended, blurred
  // and backgrounded states let the phone sleep, and any touch on the stage
  // re-arms the ten-minute limit without a render (mirrorKeepAwake.ts).
  const noteMirrorActivity = useMirrorKeepAwake(livePicture && props.active);
  // The Display card keeps the error; over the picture it has had its say.
  const [spentError, setSpentError] = useState<string | null>(null);
  if (spentError !== null && spentError !== session.error) setSpentError(null);
  const controlLine =
    session.control.hold === "taken"
      ? mirrorStatusCopy.controlTaken()
      : session.control.hold === "stopped"
        ? mirrorStatusCopy.controlStopped()
        : session.sources.deniedPermission === "accessibility"
          ? (problem?.steps[0]?.label ?? null)
          : null;
  // The settled chip keeps the control state short; the banner and the
  // announcement keep the full sentence.
  const controlChip =
    session.control.hold === "taken"
      ? mirrorStatusCopy.controlTakenChip()
      : session.control.hold === "stopped"
        ? mirrorStatusCopy.controlStoppedChip()
        : null;
  const update = useMirrorUpdate({
    // Without a picture the panel shows the error and the session speaks it.
    action:
      notice === null && (!livePictureInForeground || actionLine === spentError)
        ? null
        : actionLine,
    wait: livePictureInForeground ? windowWaitNote : null,
    pending: livePictureInForeground ? pendingStatus : null,
    control: livePictureInForeground ? controlLine : null,
    slow: livePictureInForeground && session.slowLink && session.share?.phase === "sharing",
    hidden: dropdownOpen || waitingForWindow || !props.foreground,
    isRouteActive: props.isRouteActive,
  });
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- restart the expiry timer when a covering panel closes
  useEffect(() => {
    if (actionLine === null || dropdownOpen || (notice === null && !livePicture)) return;
    const timer = setTimeout(
      () => {
        if (notice === null) setSpentError(session.error);
        else setNotice(null);
      },
      screenReader ? 16000 : 8000,
    );
    return () => clearTimeout(timer);
  }, [actionLine, notice, session.error, dropdownOpen, livePicture, screenReader]);

  // Android Back closes the popover; beforeRemove above guards the route. A listener left from a
  // blurred or hidden opening must not swallow Back, so delivery checks the opening that
  // registered it. The window chooser is its own native dialog and never reaches this.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- listens for Android's hardware Back while the card is open
  useEffect(() => {
    if (!pickerOpen || !showChrome) return;
    const opening = openingRef.current;
    if (opening === null) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      const current = openingRef.current;
      if (current !== opening || current.dismissed) return false;
      // oxlint-disable-next-line react/exhaustive-effect-dependencies -- props is a new object every render and would re-add the Back listener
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
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- listens for Android's hardware Back while the menu or help is open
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
  }, [layout, deckDocked, height, popoverSlot, picker, pickerAnchor, barInset]);

  const spacesOwnership = session.sources.screen.spacesOwnership;
  const onSelectSpace = props.onSelectSpace ?? session.control.spaces?.select;
  // The menu row is not the capsule shortcut: it has its own page and scrolls
  // there, so it shows whenever the Mac offers it, at every width, and keeps
  // showing while a switch runs (canSelect is false then).
  const spacesMenu =
    spacesMenuModel({
      spaces: session.sources.screen.spaces,
      canSelect: session.sources.screen.canSelectSpaces,
      ownership: spacesOwnership,
      receiver: onSelectSpace !== undefined,
      switching: session.sources.screen.switchingSpace,
    }) ?? undefined;

  /* oxlint-disable react/refs -- every write to openingRef comes with a state change that redraws, and each callback below must be bound to the opening this render drew; the other refs are only read when a control is pressed */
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
  // Same condition as the opening guard, except that an open card can always be
  // closed from the button that opened it.
  const displayDisabled =
    session.acting || session.disconnecting || (displayOpeningBlocked && !popoverOpen);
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

  /**
   * The sheet's Match row does what the display list's entry does: share the
   * Mac's virtual display that takes this device's shape. The token captured
   * now fences the answer, so a closed menu cannot surface it.
   */
  const matchDevice = () => {
    if (!matchOffered || matchDisplay === null) return;
    const token = session.captureToken();
    setNotice(null);
    setOverflowOpen(false);
    void session
      .selectDisplay(
        matchDisplay.id,
        matchDisplay.name,
        () => props.isRouteActive() && sameToken(sessionRef.current.captureToken(), token),
      )
      .then((result) => {
        if (result && !result.ok && session.isCurrentShareResult(result)) {
          setNotice(result.message);
        }
      });
  };

  return (
    <View
      collapsable={false}
      pointerEvents="box-none"
      className="flex-1 bg-black"
      onTouchStartCapture={noteMirrorActivity}
    >
      {Platform.OS === "ios" ? (
        <MirrorSystemBar
          shown={showChrome && railChrome.vertical}
          inert={overflowOpen || helpOpen}
          displayDisabled={displayDisabled}
          onOpenDisplay={onOpenDisplay}
          onDisconnect={disconnectFromExit}
          onOverflow={openOverflow}
          keyboard={railKeyboard}
          inputMode={inputModeControl ?? null}
          match={matchOffered ? { onPress: matchDevice } : null}
          onInteract={interact}
        />
      ) : null}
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
          {flexTouchpad !== null && showPicture ? (
            <MirrorTouchpad
              rect={flexTouchpad}
              forward={zoom.trackpadEvent}
              disabled={dropdownOpen}
            />
          ) : null}

          {showChrome ? (
            <MirrorRegion region="toolbar">
              <FoldFadeView
                pointerEvents="box-none"
                style={{
                  position: "absolute",
                  top: 0,
                  right: 0,
                  bottom: 0,
                  left: 0,
                  opacity: foldOpacity,
                }}
              >
                {railChrome.topBar !== null ? (
                  <MirrorTopBar
                    rect={railChrome.topBar}
                    scoped={railChrome.topBarScoped}
                    displayButtonRef={displayRef}
                    helpButtonRef={helpRef}
                    overflowButtonRef={overflowRef}
                    displayName={displayName}
                    displayDisabled={displayDisabled}
                    displayOpen={popoverOpen}
                    onOpenDisplay={onOpenDisplay}
                    onDisconnect={disconnectFromExit}
                    onHelp={() => openHelp("help")}
                    onOverflow={openOverflow}
                    helpVisible={helpButtonVisible}
                    helpOpen={helpOpen}
                    overflowOpen={overflowOpen}
                    keyboard={railChrome.keyboardInTopBar ? railKeyboard : null}
                    inputMode={inputButtonVisible ? (inputModeControl ?? null) : null}
                    microphone={microphone}
                  />
                ) : null}
              </FoldFadeView>
            </MirrorRegion>
          ) : null}

          {chromeTucked && reservedChrome.sideBar !== null ? (
            // The rail just left: a tap where its buttons were is the person
            // still aiming at them. Swallow it and bring the rail back instead
            // of letting the Mac take it as a click.
            <Pressable
              testID="mirror-rail-tap-guard"
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
              onPress={interact}
              style={{
                position: "absolute",
                left: reservedChrome.sideBar.x,
                top: reservedChrome.sideBar.y,
                width: reservedChrome.sideBar.width,
                height: reservedChrome.sideBar.height,
              }}
            />
          ) : null}

          {chromeTucked ? (
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={gt`Show controls`}
              accessibilityHint={gt`Brings the Mirror controls back`}
              onPress={interact}
              style={{
                position: "absolute",
                // The handle appears where the controls left: the top bar's
                // corner, or the Duo rail's own edge.
                ...(reservedChrome.vertical
                  ? railSide === "left"
                    ? { left: 8, top: insets.top + 8 }
                    : { right: 8, top: insets.top + 8 }
                  : { left: insets.left + 8, top: insets.top + 8 }),
              }}
              className="min-h-[44px] min-w-[44px] items-center justify-center active:opacity-70 focus:border-2 focus:border-[#0A84FF]"
            >
              {/* Native glass, not a bare glyph: the way back is one clear
                  labelled button in the rail's own material. */}
              <GlassSurface
                chrome="none"
                tintColor="rgba(20, 21, 23, 0.68)"
                fallbackColor="rgba(20, 21, 23, 0.76)"
                style={{ borderRadius: 22 }}
              >
                <View className="min-h-[44px] flex-row items-center gap-2 px-4">
                  <SymbolView
                    name={
                      reservedChrome.vertical
                        ? railSide === "left"
                          ? "sidebar.left"
                          : "sidebar.right"
                        : "chevron.down"
                    }
                    size={16}
                    tintColorClassName="accent-[#F5F5F5]"
                  />
                  <AppText className="text-[15px] font-t3-medium text-[#F5F5F5]">
                    {gt`Show controls`}
                  </AppText>
                </View>
              </GlassSurface>
            </Pressable>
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

          {cropMapRect !== null && zoom.visible !== null ? (
            <MirrorCropMap
              rect={cropMapRect}
              visible={zoom.visible}
              inputMode={inputModeControlState?.mode ?? "directTouch"}
            />
          ) : null}

          {railChrome.keysStrip !== null && !textSelecting && !chooserSearching ? (
            <MirrorRegion region="modifierKeys">
              <MirrorKeyStrip
                rect={railChrome.keysStrip}
                disabled={keyRow?.disabled ?? true}
                onPress={keyRow?.onPress ?? (() => {})}
                onPasteText={onPasteText}
                screenReader={screenReader}
                {...(railChrome.vertical || railChrome.keyboardInTopBar
                  ? {}
                  : {
                      onHide: closeKeys,
                      hideLabel: keyboardVisible ? gt`Hide keyboard` : gt`Close keys`,
                      hideIcon: keyboardVisible
                        ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                        : { ios: "xmark", android: "close" },
                    })}
              />
            </MirrorRegion>
          ) : null}
        </View>

        {helpOpen ? (
          <MirrorHelpPopover
            anchor={helpAnchor}
            mode={inputModeControl?.mode ?? "directTouch"}
            window={{ width, height }}
            safeArea={insets}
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
            <MirrorDismissLayer testID="mirror-menu-scrim" dim onDismiss={dismissOverflow} />
            <MirrorOverflowMenu
              rect={overflowRect}
              fontScale={fontScale}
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
                scale: zoom.scale,
                fitLabel: zoom.fitLabel,
                fillDisabled: !zoom.fillAvailable,
                enabled: zoom.available,
                onSelect: selectZoomMode,
                crop,
                onReset:
                  zoom.mode === "fit" && zoom.fitAvailable && zoom.scale > 1
                    ? () => void zoom.run("fit")
                    : undefined,
              }}
              match={matchOffered ? { onPress: matchDevice } : null}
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
              sendFiles={
                macName !== null && isSendFilesAvailable() ? { onPress: openSendFiles } : null
              }
              keys={
                textSelecting || windowShareLive
                  ? null
                  : {
                      open: keysShown,
                      available: keyControl !== null,
                      onToggle: () => {
                        if (keysShown) {
                          closeKeys();
                        } else {
                          setKeysOpen(true);
                        }
                        // Spec §5.2: a direct toggle row dismisses the menu.
                        setOverflowOpen(false);
                      },
                    }
              }
              selectText={
                textSelectionSupported && livePicture && !textSelecting
                  ? {
                      // A still needs a settled picture, and none is opened
                      // while the stage is busy with another action.
                      enabled: zoom.available && !session.acting && !session.disconnecting,
                      onSelect: () => {
                        closeKeys();
                        void beginMirrorTextSelection();
                      },
                    }
                  : null
              }
              spaces={
                spacesMenu
                  ? {
                      value: `${spacesMenu.current} / ${spacesMenu.count}`,
                      row: (
                        <MirrorSpacesRow
                          spaces={session.sources.screen.spaces}
                          canSelect={session.sources.screen.canSelectSpaces}
                          ownership={spacesOwnership}
                          onSelect={onSelectSpace}
                          availableWidth={Math.max(0, menuWidth - 24)}
                          switching={session.sources.screen.switchingSpace}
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
              windowShare={windowShareLive}
            />
          </>
        ) : null}

        {livePictureInForeground && update !== null ? (
          <MirrorUpdate
            update={update}
            hidden={dropdownOpen}
            fontScale={fontScale}
            picture={pictureRect}
            padding={deriveInactivePanelPadding({
              window: { width, height },
              safeArea: insets,
              slot: pictureRect,
              hinge,
              inputDeck: trackpadDeck,
              rail: null,
            })}
            bottom={height}
            chip={update.kind === "control" ? controlChip : null}
            safeTop={insets.top}
            bar={
              railChrome.topBar !== null
                ? { edge: "top", rect: railChrome.topBar }
                : railChrome.sideBar !== null
                  ? { edge: railSide, rect: railChrome.sideBar }
                  : null
            }
          />
        ) : null}

        {pickerOpen && chromeInForeground && panelReachable && opening !== null ? (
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
              currentDisplayId={session.shownScreen?.id}
              rememberedDisplayId={rememberedDisplayId}
              currentWindowLabel={currentWindowLabel}
              unavailableNotice={
                problem?.kind === "permissionDenied" && session.sources.deniedPermission
                  ? (problem.steps[0]?.label ?? null)
                  : session.unavailableNotice
              }
              displayNotice={actionLine}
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
              onClose={() => {
                if (opening !== null) closePopover(opening);
              }}
            />
          </>
        ) : null}
      </View>

      <MirrorRegion
        region="picture"
        pointerEvents={dropdownOpen ? "none" : "auto"}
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
          <FoldFadeView
            pointerEvents="box-none"
            style={{
              position: "absolute",
              top: 0,
              right: 0,
              bottom: 0,
              left: 0,
              opacity: foldOpacity,
            }}
          >
            <MirrorRegion
              region="trackpad"
              pointerEvents={dropdownOpen || waitingForWindow ? "none" : "box-none"}
            >
              {/* oxlint-disable-next-line react/static-components -- getOptionalAppShareMirrorView returns the one native view, memoized for the stage's life */}
              <MirrorView
                key={zoom.key}
                ref={zoom.ref}
                startAt="auto"
                pointerEvents={dropdownOpen || waitingForWindow ? "none" : "auto"}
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
                accessibilityActions={
                  session.control.hold === "taken"
                    ? [
                        ...(zoom.actions ?? []),
                        { name: "takeControl", label: resolve(msg("Take control")) },
                      ]
                    : zoom.actions
                }
                onAccessibilityAction={(event) =>
                  void (event.nativeEvent.actionName === "takeControl"
                    ? session.control.take()
                    : zoom.run(event.nativeEvent.actionName))
                }
                onTakeControl={() => {
                  if (!dropdownOpen) void session.control.take();
                }}
                {...(Platform.OS === "android" ? { onDropFiles } : {})}
                onNotice={(event) => setNotice(event.nativeEvent.message)}
                onTextSelectionChange={(event) => setTextSelecting(event.nativeEvent.selecting)}
                {...(Platform.OS === "ios"
                  ? {
                      onDropFiles: (event) => {
                        const drop = event.nativeEvent;
                        if ("owner" in drop) sendDroppedFiles(drop);
                      },
                    }
                  : {})}
                onViewportChange={(event) => zoom.record(event.nativeEvent)}
                style={{ flex: 1 }}
              />
            </MirrorRegion>
          </FoldFadeView>
        ) : (
          <InactiveMirrorPanel
            notice={dropdownOpen ? null : actionLine}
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
                : (closeGuidance ??
                  (startStalled ? mirrorStatusCopy.startingNoPictureGuidance() : null))
            }
            loading={session.loading}
            error={session.leaving || showChrome ? null : session.error}
            foreignMac={foreignMac || session.displaced === true}
            closedReason={session.leaving ? null : closedReasonText}
            recovery={recovery}
            padding={inactivePanelPadding}
            problem={problem}
            retrying={retrying}
            actionable={actionable}
            canRetry={!actionable || session.windowDeadEnd}
            waitRetry={startRetry ?? undefined}
            onChooseAnother={windowWaiting ? session.chooseAnotherWindow : undefined}
            opening={session.openingTo}
            onOpenDisplay={showChrome && !displayOpeningBlocked ? onOpenDisplay : undefined}
            onRetry={session.windowDeadEnd ? session.restartWindow : session.reload}
            retryLabel={session.windowDeadEnd || startRetry !== null ? gt`Try again` : undefined}
            onExit={props.onClose}
          />
        )}
      </MirrorRegion>

      {(waitingForWindow || windowRestart !== null) &&
      !session.windowResuming &&
      (showPictureInForeground || windowRestart !== null) ? (
        <View
          collapsable={false}
          testID="mirror-window-chooser"
          style={{
            position: "absolute",
            left: chooserSlot.x,
            top: chooserSlot.y,
            width: chooserSlot.width,
            height: chooserSlot.height,
          }}
        >
          <MirrorRegion region="windows">
            <MirrorWindowChooser
              state={chooserState}
              label={waitingLabel}
              note={session.windowResumeNote}
              choosing={session.choosing}
              choices={choices}
              artworkOfferId={
                choices === null || session.choosing
                  ? null
                  : (session.pendingOffer?.offerId ?? null)
              }
              connection={session.connection}
              disconnecting={session.disconnecting}
              restarting={session.restarting}
              onRestart={session.restartWindow}
              padding={deriveChooserPadding({
                window: { width, height },
                safeArea: insets,
                slot: chooserSlot,
                topBar: railChrome.topBar,
                rail: railChrome.sideBar,
                bottom:
                  layout.capsule.mode === "floating"
                    ? layout.capsule.bottom + MIRROR_CAPSULE_HEIGHT + 12
                    : 12,
                hinge: pictureHinge,
                keyboardHeight,
              })}
              width={chooserSlot.width}
              fontScale={fontScale}
              onChoose={(choiceId) => void session.chooseWindow(choiceId)}
              onCancel={session.cancelWindow}
              onSearchFocusChange={setChooserSearching}
            />
          </MirrorRegion>
        </View>
      ) : null}

      {/* Posture observers take no touches. They mount at the stage root, never in the picture
          slot the hinge resizes, so a fold cannot shift the origin of the next report. */}
      <View collapsable={false} pointerEvents="none" className="absolute inset-0">
        <NativeLayoutObserver onChange={setLocalMetrics} />
        <AndroidHingeObserver onChange={(next) => setAndroidHinge(next)} />
        {androidWindowInsets.observer}
      </View>
    </View>
  );
  /* oxlint-enable react/refs */
}

export function InactiveMirrorPanel(props: {
  readonly title: string;
  readonly notice?: string | null;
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
  /** Whether this route can act on the connection at all (the chrome gate). */
  readonly actionable: boolean;
  /** Whether a retry can actually run: no live owner holds the connection. */
  readonly canRetry: boolean;
  /** The display or window this start is opening, from the pick itself. */
  readonly opening: string | null;
  /** The stage's Display card, when this state can actually open it. */
  readonly onOpenDisplay?: (() => void) | undefined;
  readonly onRetry: () => void;
  /** The retry's own name when it reopens the last request, not just the link. */
  readonly retryLabel?: string | undefined;
  /**
   * A retry that is honest only for a specific wait (a stalled window start),
   * with its own fresh-start action. It offers the same row as a close.
   */
  readonly waitRetry?: (() => void) | undefined;
  /** The second way out of a named window wait: back to the window list. */
  readonly onChooseAnother?: (() => void) | undefined;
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
    (props.waitRetry !== undefined ||
      (problem !== null
        ? problem.action === "retry" && props.canRetry
        : props.error !== null || props.closedReason !== null));
  // Every state that can outlast a glance keeps an exit: a wait, a terminal
  // line, or a link no chrome can act on (a stalled connect or retry behind
  // iOS's disabled swipe-back). The plain connected wait has the chrome's own
  // controls and stays quiet.
  const exit =
    props.loading ||
    opening !== null ||
    props.retrying ||
    props.foreignMac ||
    props.error !== null ||
    props.closedReason !== null ||
    problem !== null ||
    props.waitRetry !== undefined ||
    !props.actionable;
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
      {props.notice && props.notice !== props.title ? (
        <AppText className="text-center text-sm text-white">{props.notice}</AppText>
      ) : null}
      {problem !== null ? (
        <>
          <AppText className="text-center text-sm text-[#BFC1C7]">{problem.detail}</AppText>
          {problem.steps.length > 0 ? (
            <View className="w-full max-w-[360px] gap-2">
              {problem.steps.slice(0, 3).map((step, index) => (
                <View
                  // oxlint-disable-next-line react/no-array-index-key -- steps have no id; their place in the fixed list is their identity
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
            <Button
              label={props.retryLabel ?? gt`Retry`}
              icon="arrow.clockwise"
              onPress={props.waitRetry ?? props.onRetry}
            />
          ) : null}
          {props.onChooseAnother ? (
            <Button
              label={gt`Choose another window`}
              icon="macwindow"
              tone="secondary"
              onPress={props.onChooseAnother}
            />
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
