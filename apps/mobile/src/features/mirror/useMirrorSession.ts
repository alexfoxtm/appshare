import { msg } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";

import { m } from "../../i18n/messages";

import {
  getAppShareMirror,
  getOptionalAppShareMirrorView,
  isHostQualityAvailable,
  isHostQualityFieldAvailable,
  isMirrorError,
  isMirrorInputModeAvailable,
  isMirrorKeyRowAvailable,
  isMirrorTextSenderAvailable,
  isRouteControlAvailable,
  type ConnectionState,
  type ControlState,
  type MirrorAudioFeature,
  type MirrorInputMode,
  type HostSettings,
  type MirrorStartOutcome,
  type QualityChange,
  type QualityField,
  type MirrorStreamPreferences,
  type Rect,
  type RouteShareSelection,
  type ShareState,
  type Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { ViewIntent } from "../connection/savedMacs";
import { isConnectionActionable, shouldInvalidatePending } from "./mirrorGuards.ts";
import { clearMacBusy, markMacBusy } from "./macBusy.ts";
import { describeCloseReason, describeMirrorError, macRecoveryReason } from "./mirrorCopy.ts";
import {
  admitsMirrorCommandKey,
  MIRROR_NO_MODIFIERS,
  type MirrorModifierBits,
} from "./mirrorCommandKeys.ts";
import { mirrorKeyRowState } from "./mirrorKeys.ts";
import {
  forgetWindow,
  matchWindow,
  recallWindow,
  rememberWindow,
  type RememberedWindow,
} from "./mirrorWindowMemory.ts";
import {
  INITIAL_INPUT_MODE_STATE,
  beginInputModeChange,
  failInputModeChange,
  inputModeView,
  retireInputModeChange,
  settleInputModeChange,
  type MirrorInputModeFence,
  type MirrorInputModeState,
} from "./mirrorInputMode.ts";
import { qualityChangeNote } from "./mirrorQuality.ts";
import type { MirrorRouteInactive } from "./mirrorPresence.ts";
import type { MirrorSpaceAdmission, MirrorSpaceRequest } from "./mirrorSpaces.ts";
import type { MirrorWindowWait } from "./mirrorStatusModel.ts";
import { useStartingWait } from "./useStartingWait.ts";

export type MirrorSessionSnapshot = {
  readonly connection: ConnectionState | null;
  readonly sources: Sources | null;
  readonly windowEpoch: number;
  readonly share: ShareState | null;
  /** The Mac's host settings (quality); null until it sends one. */
  readonly hostSettings: HostSettings | null;
  /** The native slow-link verdict; false on a build without the event. */
  readonly slowLink: boolean;
  readonly pendingWindow?: MirrorActionToken | null;
  readonly loading: boolean;
  readonly displaced?: boolean;
  /** Safe-to-show line, or null. */
  readonly error: string | null;
  readonly unavailableNotice: string | null;
};

/** The shortest time between two claims, and how long a hold stands before it is named. */
const CONTROL_HOLD_MS = 1_000;

/** Automatic control asks spent on one offer before waiting for a new publication. */
const AUTO_CONTROL_ASKS = 4;

/**
 * Window-list re-asks for a returning press whose request the replaced link
 * retired. The Mac's ready list is the only proof its window is gone, so a
 * lost request is retried; the bound keeps a Mac that never answers from
 * hiding the chooser for ever.
 */
const WINDOW_RESUME_ASKS = 2;

const virtualDisplayId = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";

/** The empty snapshot matches the contract shape (§4.3, incl. canControl). */
const emptySources: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
};

type MirrorActionResult = { readonly ok: true } | { readonly ok: false; readonly message: string };

type ScreenPicture = { owner: string; id: string; label: string };

export type MirrorActionToken = {
  readonly macId: string;
  readonly gen: number;
  readonly owner: string | undefined;
};

/** One window-choice dispatch, fenced so a stale answer cannot clear a newer one. */
type WindowChoiceAttempt = {
  readonly token: MirrorActionToken;
  readonly offerId: string;
  readonly choiceId: string;
};

/** The one synchronous teardown slot: a same-owner press joins its promise. */
type TeardownSlot = {
  readonly owner: string;
  promise: Promise<string | null>;
};

/**
 * A paired display is interactive only after the native view acknowledges
 * the new frame. The stage exposes the keyboard when that happens.
 */
export type MirrorControlPhase =
  | "unavailable"
  | "available"
  | "requesting"
  | "pending"
  | "active"
  | "stopping";

export type MirrorControlSnapshot = {
  readonly presentationKey: string;
  readonly phase: MirrorControlPhase;
  /**
   * Why the live picture has no control, once it has stood for a second: a
   * claim or an ordinary ask in flight never flashes it.
   */
  readonly hold: "taken" | "stopped" | null;
  /** The person used this device: take control back from another one. */
  readonly take: () => Promise<void>;
  readonly keyboardVisible: boolean;
  readonly canToggleKeyboard: boolean;
  /** True while the keyboard up was opened by the Mac's text focus, not the person. */
  readonly keyboardAutoOpened: boolean;
  /** The caret frame that focus reported, in shared-content points; null without one. */
  readonly caretFrame: Rect | null;
  /**
   * The explicit intent for the drawn state: show or hide. Never an inversion
   * of whatever reference happens to be current when the call is delivered.
   * Manual show/hide stays the fallback while the host reports no focus.
   */
  readonly setKeyboard: (visible: boolean) => Promise<string | null>;
  /** A viewer preference until this display has an active control grant. */
  readonly inputMode: {
    readonly mode: MirrorInputMode;
    readonly pending: boolean;
    readonly canSelect: boolean;
    readonly select: (mode: MirrorInputMode) => Promise<string | null>;
  } | null;
  /**
   * The compact key row's send path, or null when it must not exist: no
   * active control grant, no native HID tap path, or no presentation to bind
   * a tap to. The modifier bits are the key event's field; a tap never asks
   * the Mac for control.
   */
  readonly keys: {
    readonly disabled: boolean;
    send: (
      usage: number,
      modifiers?: MirrorModifierBits,
      repeat?: AbortSignal,
    ) => Promise<string | null>;
  } | null;
  /**
   * The key strip's text sender, or null when it must not exist: no active
   * control grant, no native text path, or no presentation to bind to. Paste
   * is then left out, never drawn as a dead key.
   */
  readonly pasteText: ((text: string) => Promise<string | null>) | null;
  /**
   * The Spaces switch under the exact ownership the row displayed, or null
   * without an active control presentation. The native owner admits it: the
   * answer is sent, stale or unavailable, and only a later host offer moves
   * the desktop.
   */
  readonly spaces: {
    readonly select: (request: MirrorSpaceRequest) => Promise<MirrorSpaceAdmission>;
  } | null;
};

/** The Quality section's state: the Mac's own settings plus one change. */
export type MirrorQualitySnapshot = {
  readonly settings: HostSettings | null;
  readonly busy: boolean;
  readonly note: string | null;
  /** Whether this build can change one field at a time (frame rate, resolution). */
  readonly fields: boolean;
  /** A preset, or null for Auto. */
  readonly change: (bitrate: number | null) => Promise<QualityChange | null>;
  /** One row's change; null returns that field to Auto. */
  readonly changeField: (
    field: QualityField,
    value: number | null,
  ) => Promise<QualityChange | null>;
};

/** One press settled at offer intake: fixed before React can batch updates. */
type DirectDecision = {
  readonly owner: string;
  readonly gen: number;
  readonly intent: ViewIntent;
  readonly sources: Sources;
  readonly outcome: "start" | "unsupported";
};

/** The one dispatched direct start, fenced to its owner, generation and request. */
type DirectAttempt = {
  readonly owner: string;
  readonly gen: number;
  request: { dispatched: boolean; silent: boolean } | null;
};

/** One route-bound control ask or stop, fenced to its exact presentation. */
type ControlAttempt = {
  readonly id: number;
  readonly presentation: ControlPresentation;
  readonly kind: "request" | "stop";
  /**
   * Whether this attempt's consent was seen at pending or active. A later
   * return to `available` is then the end of the same ask (denial, timeout or
   * host Stop); before it advances, an identical republish is only a
   * duplicate and the ask stays cancellable.
   */
  advanced: boolean;
};

/**
 * The exact consent presentation an action was drawn for. Owner and focus
 * alone cannot tell two presentations on one link apart: a display switch
 * reuses the route focus, so the native publication, shown display, opaque
 * attachment identity and share identity are part of the fence too.
 */
type ControlPresentation = {
  readonly owner: string;
  readonly focus: string;
  readonly gen: number;
  /** Exact Sources publication this presentation was drawn from. */
  readonly sources: Sources;
  readonly consent: ControlState;
  /** Local presentation revision native validates with the action. */
  readonly revision: string;
  readonly displayId: string | undefined;
  readonly ownership: string | undefined;
  /** Stable value identity of the share this presentation was drawn over. */
  readonly shareKey: string;
};

type ConnectionFeedback = {
  owner?: string;
  phase: "preparing" | "connecting" | "connected" | "failed" | "closed";
  recovery?: NonNullable<ReturnType<typeof macRecoveryReason>>;
  announced?: boolean;
};

/**
 * One manual window retry. `running` owns the teardown and the ask; `failed`
 * keeps the chooser up with the Mac's answer instead of looping by itself.
 */
export type WindowRestart = { phase: "running" } | { phase: "failed"; message: string };

type HomeFailureReader = NonNullable<
  ReturnType<typeof getAppShareMirror>["currentHomeRouteFailure"]
>;
type HomeFailureCode = NonNullable<ReturnType<HomeFailureReader>>;

function isHomeFailure(code: string): code is HomeFailureCode {
  return (
    code === "homeIdentityUnavailable" ||
    code === "homePinMismatch" ||
    code === "homeRouteAmbiguous"
  );
}

type StartReader = ReturnType<typeof getAppShareMirror>["currentMirrorStartOutcome"];
type StartRejection = "superseded" | "homeRouteUnavailable" | "homeProtocolMismatch";

function startMessage(outcome: MirrorStartOutcome): string {
  switch (outcome) {
    case "emptyOffer":
      return m(msg("The Mac is not offering a mirror right now."));
    case "offerTimeout":
      return m(msg("No screen offer arrived in time. Check AppShare on your Mac and try again."));
    case "screenLocked":
      return m(msg("Check that your Mac is unlocked and try again."));
    case "homeRouteUnavailable":
      return describeMirrorError(outcome);
    case "homeProtocolMismatch":
      return m(
        msg("The connection protocol didn’t match. Update AppShare on both devices and try again."),
      );
  }
}

// A notification can prompt a read, but only the dispatched call supplies its identity.
function createHomeDiagnosis() {
  let current: {
    macId: string;
    attempt: string;
    read: HomeFailureReader | undefined;
    readStart: StartReader;
    announced: boolean;
    mayAct: () => boolean;
    refused: boolean;
    rejected?: HomeFailureCode | StartRejection;
  } | null = null;
  let notify: (() => void) | undefined;

  function retire() {
    if (!current) return;
    current = null;
    notify?.();
  }

  return {
    subscribe(listener: () => void) {
      notify = listener;
      return () => {
        notify = undefined;
      };
    },
    retire,
    dispatch(
      macId: string,
      attempt: string,
      read: HomeFailureReader | undefined,
      readStart: StartReader,
      mayAct: () => boolean,
    ) {
      current = { macId, attempt, read, readStart, mayAct, refused: false, announced: false };
    },
    observe(connection: ConnectionState) {
      if (!current) return;
      if (connection.phase === "idle" || connection.macId !== current.macId || !current.mayAct()) {
        retire();
      } else if (
        connection.phase === "closed" &&
        connection.reason === "refused" &&
        ownerOf(connection) === undefined
      ) {
        current.refused = true;
        notify?.();
      } else if (
        connection.phase === "connected" &&
        connection.owner === current.attempt &&
        current.readStart
      ) {
        current.read = undefined;
      } else if (connection.phase !== "connecting" || connection.owner !== current.attempt) {
        retire();
      }
    },
    settle(attempt: string, rejected?: HomeFailureCode | StartRejection, opened = false) {
      if (current?.attempt !== attempt) return;
      if (opened && current.readStart && current.mayAct()) {
        current.read = undefined;
        return;
      }
      if (!rejected || !current.mayAct()) return retire();
      current.rejected = rejected;
      notify?.();
    },
    takeAnnouncement(macId: string, mayAct: () => boolean, outcome: MirrorStartOutcome) {
      if (!current || current.announced || this.snapshot(macId, mayAct) !== outcome) return false;
      current.announced = true;
      return true;
    },
    snapshot(macId: string, mayAct: () => boolean) {
      if (
        !current ||
        current.macId !== macId ||
        current.mayAct !== mayAct ||
        !mayAct() ||
        (!current.refused && !current.rejected)
      ) {
        return null;
      }
      const start = current.readStart?.(macId, current.attempt);
      if (start) {
        const expected =
          start === "homeRouteUnavailable" || start === "homeProtocolMismatch"
            ? start
            : "superseded";
        return current.rejected && current.rejected !== expected ? false : start;
      }
      // Admission can reject before opening, without a matching close or a native record.
      if (current.rejected && !isHomeFailure(current.rejected) && !current.refused) {
        return "connectionFailed" as const;
      }
      const code = current.read?.(macId, current.attempt) ?? null;
      // A rejected call must still wake generic failure feedback when proof is unavailable.
      return current.rejected && current.rejected !== code ? false : code;
    },
  };
}

function ownerOf(connection: ConnectionState | null): string | undefined {
  return connection && "owner" in connection ? connection.owner : undefined;
}

function releaseAttempt(attempt: string): void {
  void getAppShareMirror()
    .releaseRoute(attempt)
    .catch(() => {});
}

function toMessage(value: unknown): string {
  // The code is a stable literal; only the Mac's own note is ever rendered from a message.
  if (isMirrorError(value)) return describeMirrorError(value.code, value.message);
  return m(msg("Something went wrong."));
}

function unavailableLine(sources: Sources): string | null {
  // Lock states read as bare errors in the Display card; each names what to
  // do with facts the publication already holds. No privacy is claimed: the
  // lines describe the Mac, not this app's guarantees.
  if (sources.unavailable === "macLocked")
    return m(msg("Mac is locked. Unlock it on the Mac, then try again."));
  if (sources.unavailable === "otherUserOnScreen")
    return m(msg("Another user is on screen. Try again when the Mac is free."));
  return null;
}

/** Android republishes identical catalogs; content is the only stable identity. */
function sameSources(a: Sources, b: Sources): boolean {
  if (a === b) return true;
  return JSON.stringify(a) === JSON.stringify(b);
}

function isControlState(value: unknown): value is ControlState {
  return value === "available" || value === "pending" || value === "active";
}

function isAudioState(value: unknown): boolean {
  return value === "off" || value === "pending" || value === "on" || value === "denied";
}

/** One direction can be unavailable while the other stays usable: keep the row. */
function isAudioPhase(value: unknown): boolean {
  return value === "unavailable" || isAudioState(value);
}

function withoutMirrorAudio(sources: Sources): Sources {
  return sources.screen.mirrorAudio === undefined
    ? sources
    : { ...sources, screen: { ...sources.screen, mirrorAudio: undefined } };
}

/**
 * The Mac's reason an off microphone is not plain off. Only "replaced" exists;
 * any other value is not a notice this build understands, so it is dropped
 * rather than reaching the button as an unknown state.
 */
function keptMicNotice(sources: Sources): Sources {
  const audio = sources.screen.mirrorAudio;
  if (audio === undefined) return sources;
  const notice = (audio as { readonly micNotice?: unknown }).micNotice;
  if (notice === undefined || notice === "replaced") return sources;
  const kept = { ...audio } as NonNullable<Sources["screen"]["mirrorAudio"]> & {
    micNotice?: unknown;
  };
  delete kept.micNotice;
  return { ...sources, screen: { ...sources.screen, mirrorAudio: kept } };
}

/** An audio permission prompt can retire input consent without ending the picture. */
function withoutControlConsent(sources: Sources): Sources {
  if (
    sources.screen.controlState === undefined &&
    sources.screen.controlRevision === undefined &&
    sources.screen.controlKeyboard === undefined &&
    sources.screen.onlyDisplay === undefined
  ) {
    return sources;
  }
  return {
    ...sources,
    screen: {
      ...sources.screen,
      controlState: undefined,
      controlRevision: undefined,
      controlKeyboard: undefined,
      onlyDisplay: undefined,
    },
  };
}

function isControlRevision(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value)
  );
}

function isWindowPicture(
  share: ShareState | null,
): share is Extract<ShareState, { phase: "sharing"; target: "window" }> {
  return (
    share?.phase === "sharing" &&
    share.target === "window" &&
    typeof share.app === "string" &&
    typeof share.title === "string" &&
    Number.isFinite(share.picture?.width) &&
    Number.isFinite(share.picture?.height) &&
    share.picture.width > 0 &&
    share.picture.height > 0
  );
}

/** A share's stable value identity, from the fields JS can compare. */
function shareKeyOf(share: ShareState | null): string {
  if (share === null) return "none";
  if (share.phase === "starting") return `starting:${share.target}`;
  if (share.phase !== "sharing") return share.phase;
  // A stream resize keeps the same native grant. Switching displays must
  // still withdraw it before the next share can start.
  return share.target === "screen"
    ? `screen:${share.displayId ?? ""}`
    : `window:${share.app}\u0000${share.title}:${share.picture.width}x${share.picture.height}`;
}

/** One presentation's identity, as the stage's snapshot key spells it. */
function presentationKeyOf(
  presentation: Pick<ControlPresentation, "owner" | "focus" | "gen" | "revision">,
): string {
  return JSON.stringify([
    presentation.owner,
    presentation.focus,
    presentation.gen,
    presentation.revision,
  ]);
}

/** Whether two presentations point at the same ask, owner, display and share. */
function sameControlPresentation(a: ControlPresentation, b: ControlPresentation): boolean {
  return (
    a.owner === b.owner &&
    a.focus === b.focus &&
    a.gen === b.gen &&
    a.revision === b.revision &&
    a.displayId === b.displayId &&
    a.ownership === b.ownership &&
    a.shareKey === b.shareKey
  );
}

/**
 * An empty publication is provisional (a closing session or a pre-offer
 * catalog). A real offer, catalog or unavailability is the definitive one.
 */
function isDefinitiveOffer(sources: Sources): boolean {
  return (
    sources.unavailable !== undefined ||
    sources.screen.offered ||
    sources.screen.displays.length > 0 ||
    sources.window.offered ||
    sources.window.offer !== undefined ||
    sources.window.devicePicker === true
  );
}

/** Whether this offer can serve the pressed target without substituting another. */
function hasWindowPicker(sources: Sources): boolean {
  return (
    sources.window.offered === false &&
    sources.window.offer === undefined &&
    sources.window.devicePicker === true
  );
}

function directOfferSupported(intent: ViewIntent, sources: Sources): boolean {
  if (sources.unavailable !== undefined) return false;
  if (intent === "screen") return sources.screen.offered;
  return (
    hasWindowPicker(sources) &&
    sources.screen.canControl === false &&
    sources.screen.canSelectSpaces !== true &&
    sources.screen.spacesOwnership === undefined &&
    getOptionalAppShareMirrorView() !== null
  );
}

function directUnavailableLine(sources: Sources): string {
  return unavailableLine(sources) ?? m(msg("The Mac is not offering a mirror right now."));
}

export function useMirrorSession(
  macId: string,
  revision: string,
  active = true,
  isRouteActive?: () => boolean,
  subscribeToRouteInactive?: (retire: (reason: MirrorRouteInactive) => void) => () => void,
  readerEnabled: boolean | null = false,
  announce?: (text: string) => void,
  directStart?: ViewIntent | undefined,
  foreground: boolean = active,
  streamPreferences?: MirrorStreamPreferences,
  loadFailure?: { retry: (() => void) | undefined },
  /** The admitted press is returning from a background, not a new opening. */
  resuming = false,
  /** The saved Mac's display name; the connection line falls back to its raw id when absent. */
  macName?: string,
  /** The "Show keyboard automatically" setting: the Mac's text focus opens the keyboard. */
  keyboardAutomatically = true,
) {
  const preferencesRef = useRef({ streamPreferences, loadFailure });
  const preferencesError = useCallback(() => {
    const failure = preferencesRef.current.loadFailure;
    if (!failure) return m(msg("Loading settings…"));
    failure.retry?.();
    return m(msg("Couldn't load settings."));
  }, []);
  const [snapshot, setSnapshot] = useState<MirrorSessionSnapshot>({
    connection: null,
    sources: null,
    windowEpoch: 0,
    share: null,
    hostSettings: null,
    slowLink: false,
    loading: true,
    error: null,
    unavailableNotice: null,
  });
  // The saved name labels the connection line; the raw id stands in only
  // when no name is known.
  const macLabel = macName?.trim() || macId;
  const [diagnosis] = useState(createHomeDiagnosis);
  const [directError, setDirectError] = useState<string | null>(null);
  const [acting, setActing] = useState(false);
  const [confirmed, setConfirmed] = useState<ScreenPicture | null>(null);
  const [switchingTo, setSwitchingTo] = useState<string | null>(null);
  // The display or window a start was asked for, named from the pick itself
  // (never from a retained native share): the inactive panel shows what is
  // opening while the request is in flight and drops it when the request
  // settles.
  const [openingTo, setOpeningTo] = useState<string | null>(null);
  const [qualityBusy, setQualityBusy] = useState(false);
  const [qualityNote, setQualityNote] = useState<string | null>(null);
  const shareRef = useRef<{ dispatched: boolean; silent: boolean } | null>(null);
  const macWindowRef = useRef<MirrorActionToken | null>(null);
  const resultRef = useRef<MirrorActionResult | null>(null);
  // One synchronous slot: it is taken before any ownership read, joined by a
  // same-owner press, and released on every exit path.
  const teardownRef = useRef<TeardownSlot | null>(null);
  /**
   * A person asked to leave. Set before any teardown await, so the close and
   * the churn it causes never read as a failure or a recovery, and cleared
   * only when the teardown itself fails (a genuine error still reports).
   */
  const leavingRef = useRef(false);
  const [leaving, setLeaving] = useState(false);
  const [disconnecting, setDisconnecting] = useState(false);
  const [retry, setRetry] = useState<symbol | null>(null);
  const pendingRetryRef = useRef<symbol | null>(null);
  const genRef = useRef(0);
  // React may batch a revoke and reoffer into a single offered render.
  const windowEpochRef = useRef(0);
  const getWindowEpoch = useCallback(() => windowEpochRef.current, []);
  /** Latest connection seen by an event or a getter, across effect runs. */
  const connectionRef = useRef<ConnectionState | null>(null);
  // A default start has no display ID. Bind it to the native snapshot the user saw.
  const sourcesRef = useRef<Sources | null>(null);
  const feedbackRef = useRef<ConnectionFeedback | null>(null);
  const attemptRef = useRef<string | null>(null);
  const routeFocusRef = useRef<string | undefined>(undefined);
  const activeRef = useRef(true);
  /** The interactive gate: an inactive app keeps the session but may not act. */
  const interactiveRef = useRef(active);
  /** Whether the route may keep observing the native session at all. */
  const foregroundRef = useRef(foreground);
  const connectAttemptedRef = useRef(false);
  // A returning press resumes what it shared: the remembered window is its
  // target even when the original opening was manual (no direct intent).
  const rememberedOnReturn = resuming ? recallWindow(macId) : null;
  // One saved-Mac press: settle on the first definitive offer, dispatch once.
  const directStartRef = useRef<ViewIntent | null>(
    directStart ?? (rememberedOnReturn !== null ? "window" : null),
  );
  const directOwnerRef = useRef<string | null>(null);
  const directDecisionRef = useRef<DirectDecision | null>(null);
  const directAttemptRef = useRef<DirectAttempt | null>(null);
  // Set only across the synchronous part of the direct dispatch.
  const directDispatchRef = useRef<DirectAttempt | null>(null);
  // Remote control: the Mac's Sources consent is authoritative. One local
  // attempt fences the ask, stop or keyboard intent in flight, and it carries
  // the exact presentation it was drawn for so a delayed callback cannot act
  // on a successor.
  const [controlRequest, setControlRequest] = useState<ControlAttempt | null>(null);
  const [keyboardBusy, setKeyboardBusy] = useState(false);
  // The keyboard the Mac's text focus opened: presentation key and caret
  // frame. A blur, a manual toggle or a replaced presentation ends it, so a
  // manual keyboard is never closed by a host blur. The ref is what an event
  // reads before React commits.
  const autoKeyboardRef = useRef<{ key: string; frame: Rect | null } | null>(null);
  const [autoKeyboard, setAutoKeyboard] = useState<{ key: string; frame: Rect | null } | null>(
    null,
  );
  // The input-mode switch: the last native snapshot and the one change in
  // flight, both fenced to the presentation that drew them. The ref is the
  // value a press and a late answer read, so a batched render cannot hide a
  // newer call.
  const [inputModeState, setInputModeState] =
    useState<MirrorInputModeState>(INITIAL_INPUT_MODE_STATE);
  const inputModeStateRef = useRef<MirrorInputModeState>(INITIAL_INPUT_MODE_STATE);
  const inputModeOpRef = useRef(0);
  // A viewer can choose Trackpad before consent. A replacement viewer starts
  // with Direct Touch, even if it connects to the same Mac.
  const [trackpadViewer, setTrackpadViewer] = useState<Pick<
    ControlPresentation,
    "owner" | "focus" | "gen"
  > | null>(null);
  const controlAttemptRef = useRef<ControlAttempt | null>(null);
  /**
   * The automatic control ask: one episode per owner, focus and display.
   * `revision`/`consent` name the offer already asked for (or scheduled), so a
   * duplicate republish asks nothing; `step` is the retry backoff, and `asks`
   * bounds it per episode so a failing ask cannot repeat for ever.
   */
  const autoControlRef = useRef<{
    target: { owner: string; focus: string; displayId: string | undefined; gen: number } | null;
    revision: string | null;
    consent: ControlState | null;
    /** Whether the ask for `revision` actually reached native. */
    delivered: boolean;
    step: number;
    /** Asks spent on this episode; a new offer, reconnect or return starts over. */
    asks: number;
    /** When the offer on screen first reached `active`, for the 1 s rule. */
    activeAt: number | null;
    timer: ReturnType<typeof setTimeout> | null;
    /** The wait for this offer is over: ask on the next render. */
    due: boolean;
  }>({
    target: null,
    revision: null,
    consent: null,
    delivered: false,
    step: 0,
    asks: 0,
    activeAt: null,
    timer: null,
    due: false,
  });
  const [autoControlTick, setAutoControlTick] = useState(0);
  const lastClaimRef = useRef(-CONTROL_HOLD_MS);
  const [namedHold, setNamedHold] = useState<"taken" | "stopped" | null>(null);
  const displayStart = useRef<{
    token: MirrorActionToken;
    focus: string;
    displayId?: string;
  } | null>(null);
  const windowChoice = useRef<MirrorActionToken | null>(null);
  // The one choice in flight. windowChoice is only set once it is accepted.
  const choiceRef = useRef<WindowChoiceAttempt | null>(null);
  const [choosing, setChoosing] = useState(false);
  // One manual window retry at a time. The ref is what a second tap reads
  // before React can commit the first; the op fences every late continuation
  // and every event of the owner the retry replaced.
  const [windowRestart, setWindowRestart] = useState<WindowRestart | null>(null);
  const windowRestartRef = useRef<WindowRestart | null>(null);
  const windowRestartOp = useRef(0);
  /** The one window ask waiting for a fresh, connected offer to dispatch. */
  const windowAskRef = useRef<{
    op: number;
    previous: MirrorActionToken | null;
    asked: boolean;
  } | null>(null);
  const [windowAsk, setWindowAsk] = useState<number | null>(null);
  /**
   * The Full Screen target a window chooser replaced. Cancel, an empty list or
   * the bounded timeout restores it instead of stranding the person on a dead
   * window panel. Cleared once a window is actually shared.
   */
  const returnToScreenRef = useRef<{ displayId?: string; label?: string } | null>(null);
  /**
   * The next reopen shares this Full Screen target instead of a window. Empty
   * means the Mac's current display, for a session that has no remembered one.
   */
  const restoreScreenRef = useRef<{ displayId?: string; label?: string } | null>(null);
  /** One switch into the window list, raised from the Share Source press. */
  const [windowSwitchAsk, setWindowSwitchAsk] = useState(0);
  const handledWindowSwitchRef = useRef(0);
  /** A window start that ended without a pick: its dead end keeps Try again. */
  const [windowFailure, setWindowFailure] = useState<string | null>(null);
  const windowFailureRef = useRef<string | null>(null);
  /**
   * The chosen window the person waits on, by app name. Kept across a share
   * publication that retires the window state while the native start is still
   * pending, so the wait can still end in words. A frame, a teardown or a
   * settled start clears it.
   */
  const [windowWait, setWindowWait] = useState<{ app: string } | null>(null);
  // The wait's age on the same clock as a first-picture start: it ticks once
  // a second, stops at the last line, and ends when the wait does.
  const windowWaitAge = useStartingWait(
    windowWait === null ? null : { phase: "starting", target: "window" },
  );
  /** Whether the next manual window restart reattaches the remembered window. */
  const windowAttachRef = useRef(false);
  /**
   * The window this press shared before a background. On the return the stage
   * mounts again and attaches that window instead of opening a silent chooser;
   * `ended` says the Mac no longer offers it.
   */
  const resumeWindowRef = useRef<RememberedWindow | null>(rememberedOnReturn);
  const [windowResume, setWindowResume] = useState<"pending" | "ended" | "ambiguous" | null>(
    resumeWindowRef.current === null ? null : "pending",
  );
  const windowResumeSeenRef = useRef(false);
  /** Window-list re-asks spent since the returning press lost its request. */
  const windowResumeAsksRef = useRef(0);
  /**
   * The return found its window still shared. That satisfies it only while
   * the share lasts: the link the return replaces can drop it, and then the
   * window is armed again for the fresh link instead of a blank stage.
   */
  const windowResumeHeldRef = useRef(false);
  const controlOpSeq = useRef(0);
  /** Fences keyboard settlements: only the newest operation may change state. */
  const keyboardOpRef = useRef(0);
  const onlyDisplayOpRef = useRef(0);
  const audioOps = useRef({ sound: 0, mic: 0 });
  /** The one keyboard call in flight, readable without a stale render. */
  const keyboardInFlightRef = useRef<number | null>(null);
  /** Fences quality settlements: a connection change retires the old change. */
  const qualityOpRef = useRef(0);
  /** The one quality change in flight; a second tap is refused, not stacked. */
  const qualityInFlightRef = useRef(false);
  /** An event already delivered settings: a slower getter must not overwrite it. */
  const hostSettingsSeenRef = useRef(false);
  /** Latest share publication, readable from event and promise continuations. */
  const shareStateRef = useRef<ShareState | null>(null);
  /** Last raw publication, kept to reconcile an offer that beat the share event. */
  const rawSourcesRef = useRef<Sources | null>(null);
  const reconcilePictureRef = useRef<(() => void) | null>(null);

  const mayAct = useCallback(
    () => activeRef.current && interactiveRef.current && (isRouteActive?.() ?? true),
    [isRouteActive],
  );

  /** One write path for the manual window retry: the ref callbacks read, the state the stage paints. */
  const commitWindowRestart = useCallback((next: WindowRestart | null) => {
    windowRestartRef.current = next;
    setWindowRestart(next);
  }, []);

  /** One write path: the ref a callback reads and the state the chip paints. */
  const commitInputModeState = useCallback((next: MirrorInputModeState) => {
    inputModeStateRef.current = next;
    setInputModeState(next);
  }, []);

  /** One write path for the auto-opened keyboard episode (see `autoKeyboardRef`). */
  const commitAutoKeyboard = useCallback((next: { key: string; frame: Rect | null } | null) => {
    autoKeyboardRef.current = next;
    setAutoKeyboard(next);
  }, []);

  const retireControl = useCallback(() => {
    const auto = autoControlRef.current;
    if (auto.timer !== null) {
      clearTimeout(auto.timer);
      auto.timer = null;
    }
    controlAttemptRef.current = null;
    onlyDisplayOpRef.current += 1;
    keyboardInFlightRef.current = null;
    keyboardOpRef.current += 1;
    // A grant that ended owns no keyboard episode: the next one starts fresh.
    commitAutoKeyboard(null);
    // Retire the input-mode snapshot and any answer still in flight: the
    // presentation that drew them is gone.
    inputModeOpRef.current += 1;
    const retiredInputMode = retireInputModeChange(inputModeStateRef.current);
    if (retiredInputMode !== inputModeStateRef.current) {
      inputModeStateRef.current = retiredInputMode;
      setInputModeState(retiredInputMode);
    }
    setControlRequest(null);
    setKeyboardBusy(false);
  }, [commitAutoKeyboard]);

  /** A retired picture loses both its input grant and its audio offer. */
  const clearPictureConsent = useCallback(() => {
    const raw = rawSourcesRef.current;
    if (raw) rawSourcesRef.current = withoutMirrorAudio(withoutControlConsent(raw));
    const current = sourcesRef.current;
    if (!current) return;
    const next = withoutMirrorAudio(withoutControlConsent(current));
    if (next === current) return;
    sourcesRef.current = next;
    setSnapshot((prev) => (prev.sources === current ? { ...prev, sources: next } : prev));
  }, []);

  const retireDirectStart = useCallback(() => {
    directStartRef.current = null;
    directDecisionRef.current = null;
  }, []);

  const retireDirect = useCallback(() => {
    retireDirectStart();
    directAttemptRef.current = null;
    setDirectError(null);
  }, [retireDirectStart]);

  /**
   * One quality pick: the Mac's kind 16 is the state, its answer is the
   * readback. A refusal keeps the previous preset and says which the Mac
   * kept; a connection change retires the change instead of settling it.
   */
  const changeQuality = useCallback(
    async (field: QualityField, value: number | null): Promise<QualityChange | null> => {
      if (!isHostQualityAvailable() && !isHostQualityFieldAvailable()) return null;
      if (field !== "bitrate" && !isHostQualityFieldAvailable()) return null;
      if (qualityInFlightRef.current) return null;
      if (connectionRef.current?.phase !== "connected") return null;
      const api = getAppShareMirror();
      const change =
        isHostQualityFieldAvailable() && api.changeQualityField !== undefined
          ? api.changeQualityField
          : field === "bitrate" && api.changeQuality !== undefined
            ? (_field: QualityField, exact: number | null) => api.changeQuality!(exact)
            : undefined;
      if (change === undefined) return null;
      const op = ++qualityOpRef.current;
      qualityInFlightRef.current = true;
      setQualityBusy(true);
      setQualityNote(null);
      try {
        const answer = await change(field, value);
        if (op !== qualityOpRef.current) return null;
        setSnapshot((prev) => ({ ...prev, hostSettings: answer.settings }));
        setQualityNote(qualityChangeNote(answer));
        return answer;
      } catch (failure) {
        if (op !== qualityOpRef.current) return null;
        setQualityNote(
          isMirrorError(failure)
            ? describeMirrorError(failure.code)
            : m(msg("The quality did not change.")),
        );
        return null;
      } finally {
        if (op === qualityOpRef.current) {
          qualityInFlightRef.current = false;
          setQualityBusy(false);
        }
      }
    },
    [],
  );

  const homeFailure = useSyncExternalStore(diagnosis.subscribe, () =>
    active ? diagnosis.snapshot(macId, mayAct) : null,
  );

  const startOutcome =
    homeFailure && homeFailure !== "connectionFailed" && !isHomeFailure(homeFailure)
      ? homeFailure
      : null;
  const startLine = startOutcome && !snapshot.error ? startMessage(startOutcome) : null;

  // Blur revokes unsent work. A sent request still owns the next native settlement.
  const silenceShare = useCallback(() => {
    resultRef.current = null;
    setSwitchingTo(null);
    if (shareRef.current?.dispatched) {
      shareRef.current.silent = true;
    } else {
      shareRef.current = null;
      setActing(false);
    }
  }, []);

  const retireWindow = useCallback(() => {
    if (!macWindowRef.current) return;
    macWindowRef.current = null;
    windowChoice.current = null;
    choiceRef.current = null;
    rawSourcesRef.current = null;
    setChoosing(false);
    sourcesRef.current = null;
    shareStateRef.current = { phase: "ended", reason: "stopped" };
    setSnapshot((prev) => ({
      ...prev,
      pendingWindow: null,
      share: { phase: "ended", reason: "stopped" },
      sources: null,
    }));
  }, []);

  const retireShare = useCallback(() => {
    displayStart.current = null;
    retireWindow();
    shareRef.current = null;
    shareStateRef.current = null;
    silenceShare();
    setConfirmed(null);
    // The retired request never reaches its own finally (its slot is gone), so
    // it releases the acting gate here: a returning press must be able to ask
    // again on the fresh link.
    setActing(false);
  }, [retireWindow, silenceShare]);

  const retireRouteFocus = useCallback(() => {
    activeRef.current = false;
    // A Full Screen return belongs to the presentation that opened it: a
    // retired route must never restore an old display into the next session.
    returnToScreenRef.current = null;
    restoreScreenRef.current = null;
    // A manual window retry belongs to the route presentation that started
    // it: leaving, backgrounding or a Mac change ends it before any of its
    // continuations can reconnect or ask again.
    windowRestartOp.current += 1;
    setWindowWait(null);
    if (windowAskRef.current !== null) {
      windowAskRef.current = null;
      setWindowAsk(null);
    }
    if (windowRestartRef.current !== null) commitWindowRestart(null);
    if (windowFailureRef.current !== null) {
      windowFailureRef.current = null;
      setWindowFailure(null);
    }
    diagnosis.retire();
    retireShare();
    retireDirect();
    // A withdrawn route owns no consent UI: pending asks, stops and the
    // keyboard intent all die with it, before any asynchronous teardown.
    retireControl();
    clearPictureConsent();
    pendingRetryRef.current = null;
    feedbackRef.current = null;
    genRef.current += 1;
    const focus = routeFocusRef.current;
    routeFocusRef.current = undefined;
    if (focus !== undefined) getAppShareMirror().endRouteFocus(focus);
    const attempt = attemptRef.current;
    attemptRef.current = null;
    if (attempt !== null) releaseAttempt(attempt);
  }, [
    retireShare,
    retireDirect,
    retireControl,
    clearPictureConsent,
    diagnosis,
    commitWindowRestart,
  ]);

  const retire = useCallback(() => {
    retireRouteFocus();
    connectionRef.current = null;
    sourcesRef.current = null;
    shareStateRef.current = null;
    rawSourcesRef.current = null;
    setSnapshot((prev) => ({
      ...prev,
      connection: null,
      sources: null,
      share: null,
      loading: false,
      error: null,
      unavailableNotice: null,
    }));
  }, [retireRouteFocus]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a new selected revision owns a new native attempt
  useLayoutEffect(() => {
    // The route is present until its cleanup retires it. Interactivity is a
    // separate gate, so a foreground interruption neither releases the
    // attempt nor ends the route focus it keeps using.
    activeRef.current = true;
    return retireRouteFocus;
  }, [macId, revision, retireRouteFocus]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the event gates read the latest route props without resubscribing the native session
  useLayoutEffect(() => {
    interactiveRef.current = active;
    foregroundRef.current = foreground;
    // Ownership checks can suspend across a picker change.
    preferencesRef.current = { streamPreferences, loadFailure };
  }, [active, foreground, streamPreferences, loadFailure]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- React can batch a blur and refocus, so also retire at the event
  useLayoutEffect(() => {
    // `foreground` is false only on a real leave: an Android pause stays
    // foreground and retires through the native stop event instead.
    if (!foreground) retire();
  }, [foreground, retire]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- registers the native route-inactive subscription; its identity lives outside React
  useLayoutEffect(() => subscribeToRouteInactive?.(retire), [retire, subscribeToRouteInactive]);

  /**
   * Spend one press on the first definitive offer for the admitted attempt,
   * at the event that carries it. Empty publications are provisional, and a
   * later update can neither rescue nor replace the decision.
   */
  const settleDirectOffer = useCallback(
    (sources: Sources): string | null => {
      const intent = directStartRef.current;
      if (intent === null) return null;
      const connection = connectionRef.current;
      const owner = ownerOf(connection);
      if (
        connection?.phase !== "connected" ||
        connection.macId !== macId ||
        owner === undefined ||
        owner !== attemptRef.current
      ) {
        return null;
      }
      if (directOwnerRef.current === null) directOwnerRef.current = owner;
      else if (directOwnerRef.current !== owner) {
        retireDirectStart();
        return null;
      }
      if (!isDefinitiveOffer(sources)) return null;
      const supported = directOfferSupported(intent, sources);
      directStartRef.current = null;
      directDecisionRef.current = {
        owner,
        gen: genRef.current,
        intent,
        sources,
        outcome: supported ? "start" : "unsupported",
      };
      return supported ? null : directUnavailableLine(sources);
    },
    [macId, retireDirectStart],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native session subscription in step while the route mounts
  useEffect(() => {
    let alive = true;
    let snapshotReady = false;
    genRef.current += 1;
    // A new subscription owns no consent from the previous one.
    retireControl();
    connectAttemptedRef.current = false;
    // Channels that received an event after subscribing; stale getter values
    // for those channels are dropped in favour of the event state.
    let connectionSeen = false;
    let api: ReturnType<typeof getAppShareMirror>;
    try {
      api = getAppShareMirror();
    } catch (value) {
      setSnapshot((prev) => ({ ...prev, loading: false, error: toMessage(value) }));
      return;
    }
    // A native retry keeps this Mac's link alive without a new owner: the
    // Reconnecting payload may carry no owner at all (its owner is optional in
    // the contract), so only a named owner that does not match is foreign
    // there. Every other live phase must name this route's attempt.
    const foreign = (state: ConnectionState) =>
      state.phase !== "idle" &&
      state.phase !== "closed" &&
      (state.macId !== macId ||
        (state.phase === "reconnecting"
          ? state.owner !== undefined && state.owner !== attemptRef.current
          : !state.owner || state.owner !== attemptRef.current));
    const rejectForeign = () => {
      retireRouteFocus();
      connectionRef.current = null;
      sourcesRef.current = null;
      rawSourcesRef.current = null;
      setSnapshot((prev) => ({
        ...prev,
        loading: false,
        connection: null,
        sources: null,
        share: null,
        displaced: true,
        error: describeMirrorError("busy"),
        unavailableNotice: null,
      }));
    };
    const acceptConnection = (connection: ConnectionState) => {
      if (
        connection.phase !== "connected" ||
        ownerOf(connectionRef.current) !== ownerOf(connection)
      ) {
        setDirectError(null);
        directAttemptRef.current = null;
      }
      const lost =
        ownerOf(connectionRef.current) !== ownerOf(connection) ||
        !isConnectionActionable(connection, macId);
      if (lost || (connection.phase !== "connected" && macWindowRef.current !== null)) {
        retireShare();
      }
      if (lost) {
        // Consent belongs to the exact live link and presentation. A close,
        // reconnect or replacement retires the ask, the keyboard intent and
        // the drawn consent before a later event can reuse the old screen.
        retireControl();
        clearPictureConsent();
        rawSourcesRef.current = null;
        setWindowWait(null);
      }
      if (
        connection.phase !== "connected" &&
        (sourcesRef.current?.window.devicePicker || sourcesRef.current?.deniedPermission)
      ) {
        sourcesRef.current = null;
        setSnapshot((prev) => ({ ...prev, sources: null }));
      }
      connectionRef.current = connection;
    };
    /**
     * Consent is only meaningful for a live, mounted whole-display share this
     * route owns. A mixed window/unavailable publication, a missing or
     * unmatched display, a closed link or a value outside the three literals
     * carries none.
     */
    const pictureLive = (candidate: Sources): boolean => {
      if (candidate.window.offered) return false;
      if (candidate.unavailable !== undefined) return false;
      // A window projection and a display offer never describe one consent.
      if (candidate.window.devicePicker !== undefined || candidate.window.offer !== undefined) {
        return false;
      }
      const display = candidate.screen.currentDisplayId;
      if (
        display !== undefined &&
        !candidate.screen.displays.some((entry) => entry.id === display)
      ) {
        return false;
      }
      const live = connectionRef.current;
      if (live?.phase !== "connected" || !isConnectionActionable(live, macId)) return false;
      if (
        !routeFocusRef.current?.trim() ||
        !attemptRef.current ||
        ownerOf(live) !== attemptRef.current
      )
        return false;
      const shared = shareStateRef.current;
      if (shared?.phase !== "sharing") return false;
      if (!(shared.picture.width > 0) || !(shared.picture.height > 0)) return false;
      if (shared.target === "window") {
        const token = macWindowRef.current;
        return (
          token !== null &&
          token === windowChoice.current &&
          token.owner === attemptRef.current &&
          token.gen === genRef.current &&
          candidate.screen.controlState === "active" &&
          !candidate.screen.offered &&
          candidate.screen.displays.length === 0 &&
          display === undefined &&
          candidate.screen.spacesOwnership === undefined &&
          candidate.screen.canSelectSpaces !== true &&
          getOptionalAppShareMirrorView() !== null
        );
      }
      if (!candidate.screen.offered || candidate.screen.displays.length === 0) return false;
      if (display !== undefined && shared.displayId !== undefined && display !== shared.displayId) {
        return false;
      }
      if (
        shared.displayId !== undefined &&
        !candidate.screen.displays.some((entry) => entry.id === shared.displayId)
      ) {
        return false;
      }
      return getOptionalAppShareMirrorView() !== null;
    };
    const consentLive = (candidate: Sources) =>
      isControlState(candidate.screen.controlState) &&
      isControlRevision(candidate.screen.controlRevision) &&
      (candidate.screen.controlKeyboard === undefined ||
        typeof candidate.screen.controlKeyboard === "boolean") &&
      pictureLive(candidate);
    const audioLive = (candidate: Sources) => {
      const audio = candidate.screen.mirrorAudio;
      const share = shareStateRef.current;
      return (
        typeof audio?.revision === "string" &&
        audio.revision.trim() !== "" &&
        isAudioPhase(audio.sound) &&
        isAudioPhase(audio.mic) &&
        share?.phase === "sharing" &&
        share.target === "screen" &&
        pictureLive(candidate)
      );
    };
    const samePresentationTarget = (presentation: ControlPresentation, candidate: Sources) =>
      presentation.owner === ownerOf(connectionRef.current) &&
      presentation.owner === attemptRef.current &&
      presentation.focus === routeFocusRef.current &&
      presentation.gen === genRef.current &&
      presentation.revision === candidate.screen.controlRevision &&
      presentation.displayId === candidate.screen.currentDisplayId &&
      presentation.ownership === candidate.screen.spacesOwnership &&
      presentation.shareKey === shareKeyOf(shareStateRef.current);

    const acceptSources = (incoming: Sources) => {
      // Check the original projection before discarding any malformed window data.
      let sources = consentLive(incoming) ? incoming : withoutControlConsent(incoming);
      if (sources.screen.mirrorAudio !== undefined && !audioLive(incoming)) {
        sources = withoutMirrorAudio(sources);
      }
      sources = keptMicNotice(sources);
      const share = shareStateRef.current;
      if (
        sources.screen.onlyDisplay !== undefined &&
        (typeof sources.screen.onlyDisplay !== "boolean" ||
          sources.screen.controlState !== "active" ||
          sources.screen.currentDisplayId !== virtualDisplayId ||
          share?.phase !== "sharing" ||
          share.target !== "screen" ||
          share.displayId !== virtualDisplayId)
      ) {
        sources = { ...sources, screen: { ...sources.screen, onlyDisplay: undefined } };
      }
      if (
        sources.window.devicePicker !== undefined &&
        (sources.window.devicePicker !== true ||
          sources.window.offered !== false ||
          sources.window.offer !== undefined)
      ) {
        sources = { ...sources, window: { offered: false } };
      }
      const previous = sourcesRef.current;
      // A content-equal catalog is not a change: reuse the held object so
      // identity checks and the children's memoization stay quiet. This was
      // already the rule for an ask or grant (Cancel stays bound to its ask).
      const attempt = controlAttemptRef.current;
      const admitted = previous !== null && sameSources(previous, sources) ? previous : sources;
      const consent = admitted.screen.controlState;
      if (attempt) {
        if (!samePresentationTarget(attempt.presentation, admitted) || consent === undefined) {
          retireControl();
        } else if (consent === "pending" || consent === "active") {
          attempt.advanced = true;
        } else if (attempt.kind === "request" && attempt.advanced) {
          retireControl();
        }
      }
      if (
        admitted.screen.controlRevision !== previous?.screen.controlRevision ||
        consent !== "active"
      ) {
        keyboardInFlightRef.current = null;
        keyboardOpRef.current += 1;
        setKeyboardBusy(false);
        // An auto-opened keyboard belongs to the presentation that opened it.
        commitAutoKeyboard(null);
      }
      sourcesRef.current = admitted;
      if (!admitted.window.offered && admitted !== previous) windowEpochRef.current += 1;
      const windowEpoch = windowEpochRef.current;
      const directNotice = settleDirectOffer(admitted);
      if (directNotice !== null) setDirectError(directNotice);
      const notice = unavailableLine(admitted);
      setSnapshot((prev) => {
        // Native can repeat a publication (Android did on every window list):
        // an equal snapshot is not a state change, so set nothing at all.
        if (
          prev.sources === admitted &&
          prev.windowEpoch === windowEpoch &&
          prev.unavailableNotice === notice
        ) {
          return prev;
        }
        return { ...prev, sources: admitted, windowEpoch, unavailableNotice: notice };
      });
    };
    // Native can publish audio or keyboard state before the picture event.
    const reconcilePicture = () => {
      const raw = rawSourcesRef.current;
      if (
        raw !== null &&
        ((sourcesRef.current?.screen.controlState === undefined && consentLive(raw)) ||
          (sourcesRef.current?.screen.mirrorAudio === undefined && audioLive(raw)))
      ) {
        acceptSources(raw);
      }
    };
    reconcilePictureRef.current = reconcilePicture;
    // Observation outlives interactivity: a notification panel or app-switcher
    // preview must not lose a host goodbye, a revoke or a source change. A
    // blur or a real leave still retires the route (activeRef); an Android
    // pause (split screen, pop-up view, the shade) keeps it in the foreground.
    const mayObserve = () => activeRef.current && foregroundRef.current;
    const listeners = [
      api.addListener("onConnectionStateChanged", (connection) => {
        if (!alive || !mayObserve()) return;
        // A busy goodbye is the Mac refusing a second device. Home's saved-Mac
        // card reads it as In use until this device gets in or the claim goes.
        if (connection.phase === "closed") {
          if (connection.reason === "busy") markMacBusy(connection.macId);
          else clearMacBusy(connection.macId);
        } else if (connection.phase === "connected") {
          clearMacBusy(connection.macId);
        }
        // A retry already fenced the owner it replaced: its late connection
        // events may not displace the fresh attempt. Closes stay observable,
        // because they are how the released link is seen.
        if (
          windowRestartRef.current !== null &&
          connection.phase !== "closed" &&
          connection.phase !== "idle" &&
          "owner" in connection &&
          connection.owner !== undefined &&
          connection.owner !== attemptRef.current
        )
          return;
        const windowClosed = connection.phase === "closed" && connection.reason === "windowClosed";
        if (
          windowClosed &&
          (connection.macId !== macId ||
            !connection.endedOwner ||
            connection.endedOwner !== attemptRef.current ||
            connection.endedOwner !== ownerOf(connectionRef.current))
        )
          return;
        // The new recovery reasons require a close for this Mac; leave generic
        // close handling as it was for older bridges without those reasons.
        if (
          connection.phase === "closed" &&
          macRecoveryReason(connection.reason) !== null &&
          connection.macId !== macId
        )
          return;
        connectionSeen = true;
        if (foreign(connection)) return rejectForeign();
        if (ownerOf(connection) !== undefined) pendingRetryRef.current = null;
        // Leaving connected invalidates consent even when the owner name and
        // the route Mac stay the same (connected → reconnecting → connected):
        // a reconnect is a new link, and the old active or saved handlers must
        // not return without fresh matching evidence.
        const leftConnected =
          connectionRef.current?.phase === "connected" && connection.phase !== "connected";
        if (shouldInvalidatePending(connectionRef.current, connection, macId) || leftConnected) {
          genRef.current += 1;
          retireControl();
          clearPictureConsent();
          rawSourcesRef.current = null;
          // Quality belongs to the connection: a replacement or reconnect
          // starts from the Mac's own next kind 16, and an old change never
          // settles here.
          qualityOpRef.current += 1;
          qualityInFlightRef.current = false;
          hostSettingsSeenRef.current = false;
          setQualityBusy(false);
          setQualityNote(null);
          if (leftConnected) {
            retireShare();
            sourcesRef.current = null;
            setSnapshot((prev) => ({
              ...prev,
              sources: null,
              share: windowClosed ? { phase: "ended", reason: "windowClosed" } : null,
              hostSettings: null,
            }));
          } else {
            setSnapshot((prev) => ({ ...prev, hostSettings: null }));
          }
        }
        if (
          directStartRef.current !== null &&
          (connection.phase === "idle" ||
            connection.phase === "closed" ||
            connection.phase === "reconnecting" ||
            (attemptRef.current !== null &&
              ownerOf(connection) !== undefined &&
              ownerOf(connection) !== attemptRef.current))
        ) {
          retireDirectStart();
        }
        const feedback = feedbackRef.current;
        if (feedback) {
          const previous = connectionRef.current;
          if (connection.phase === "idle" || connection.macId !== macId || !mayAct()) {
            feedbackRef.current = null;
          } else if (connection.phase === "closed") {
            // Close carries no owner. Consume the edge from our live attempt only once.
            if (feedback.phase !== "failed" && feedback.phase !== "closed") {
              const failed =
                !leavingRef.current &&
                feedback.owner &&
                ownerOf(previous) === feedback.owner &&
                connection.reason !== "userDisconnected" &&
                connection.reason !== "cancelled";
              feedbackRef.current = failed
                ? {
                    phase: feedback.phase === "connected" ? "closed" : "failed",
                    recovery: macRecoveryReason(connection.reason) ?? undefined,
                  }
                : null;
            }
          } else if (!feedback.owner || connection.owner !== feedback.owner) {
            feedbackRef.current = null;
          } else if (connection.phase === "connecting" && feedback.phase === "preparing") {
            feedback.phase = "connecting";
          } else if (connection.phase === "connected" && feedback.phase !== "connected") {
            feedbackRef.current = { phase: "connected", owner: feedback.owner };
          }
        }
        diagnosis.observe(connection);
        acceptConnection(connection);
        setSnapshot((prev) => ({
          ...prev,
          connection,
          // A slow note belongs to one live link: a retry, close or
          // replacement clears it even if its own clear event is lost.
          slowLink: connection.phase === "connected" ? prev.slowLink : false,
        }));
        if (connection.phase === "connected") {
          const directNotice = settleDirectOffer(sourcesRef.current ?? emptySources);
          if (directNotice !== null) setDirectError(directNotice);
        }
      }),
      api.addListener("onSourcesChanged", (sources) => {
        if (!alive || !mayObserve() || !attemptRef.current) return;
        if (
          macWindowRef.current &&
          (sources.unavailable || sources.deniedPermission === "screenRecording")
        ) {
          retireShare();
        }
        // A reconnect keeps the route owner but loses the displayed frame.
        // Preserve early screen offers only inside a connected lifetime.
        rawSourcesRef.current = connectionRef.current?.phase === "connected" ? sources : null;
        acceptSources(sources);
      }),
      api.addListener("onShareStateChanged", (share) => {
        if (!alive || !mayObserve() || !attemptRef.current) return;
        // The replaced owner's late ended event may not retire the new list.
        if (
          windowRestartRef.current !== null &&
          share.phase === "ended" &&
          share.endedOwner !== undefined &&
          share.endedOwner !== attemptRef.current
        )
          return;
        if (
          share.phase === "ended" &&
          share.reason === "windowClosed" &&
          (share.endedOwner !== attemptRef.current ||
            share.endedOwner !== ownerOf(connectionRef.current))
        )
          return;
        if (
          share.phase !== "none" &&
          share.phase !== "ended" &&
          (connectionRef.current?.phase !== "connected" ||
            ownerOf(connectionRef.current) !== attemptRef.current ||
            sourcesRef.current?.unavailable !== undefined)
        )
          return;
        const windowOwner = macWindowRef.current;
        if (windowOwner && share.phase !== "none" && share.phase !== "ended") {
          // Only the owned start can establish the picture. Later title and size events
          // must update both the rendered presentation and its keyboard dispatch check.
          if (
            shareRef.current !== null ||
            windowChoice.current !== windowOwner ||
            windowOwner.owner !== attemptRef.current ||
            windowOwner.gen !== genRef.current ||
            !isWindowPicture(share)
          )
            return;
        }
        // A bare `none` is not the end of a chosen window whose native start
        // is still pending: keeping the local start keeps the wait's age and
        // its line, and the start's own settlement ends them.
        if (share.phase === "none" && macWindowRef.current !== null && shareRef.current !== null)
          return;
        // A picture or a real end settles the chosen window's wait.
        if (share.phase === "sharing" || share.phase === "ended") setWindowWait(null);
        const previousShare = shareStateRef.current;
        shareStateRef.current = share;
        // A window that ended in front of the person is not a window to
        // return to. A background retirement keeps it for the resume.
        if (share.phase === "ended" && foregroundRef.current) forgetWindow(macId);
        const sharingScreen = share.phase === "sharing" && share.target === "screen";
        const replacedPresentation =
          previousShare?.phase === "sharing" &&
          sharingScreen &&
          (shareKeyOf(previousShare) !== shareKeyOf(share) ||
            !(share.picture.width > 0 && share.picture.height > 0));
        const sharingWindow =
          share.phase === "sharing" && share.target === "window" && macWindowRef.current !== null;
        if (sharingScreen || sharingWindow) {
          if (replacedPresentation) {
            // A new picture or display is a new presentation: never rebind the
            // consent drawn over the old one, nor re-admit it from the raw offer.
            retireControl();
            clearPictureConsent();
          }
          if (!replacedPresentation) reconcilePicture();
        } else {
          // No live whole-display picture: an ask, stop or keyboard intent has
          // nothing left to address, and a stale consent must not be redrawn.
          retireControl();
          clearPictureConsent();
        }
        if (share.phase === "none" || share.phase === "ended") {
          const attempt = directAttemptRef.current;
          const request = shareRef.current;
          if (
            attempt !== null &&
            request !== null &&
            request === attempt.request &&
            request.dispatched &&
            !request.silent &&
            attempt.owner === ownerOf(connectionRef.current) &&
            attempt.gen === genRef.current
          ) {
            // The terminal event can beat the start's rejection. Keep this
            // request so that rejection owns the one failure line; stale,
            // cancelled or replaced attempts still retire silently.
            retireWindow();
            setConfirmed(null);
          } else {
            retireShare();
          }
        } else if (!windowOwner) {
          if ("target" in share && share.target === "window" && !sourcesRef.current?.window.offered)
            return;
          if (sourcesRef.current?.window.devicePicker) windowEpochRef.current += 1;
        }
        if (share.phase === "sharing" && share.target === "window") setConfirmed(null);
        setSnapshot((prev) => ({
          ...prev,
          share,
          slowLink: share.phase === "none" || share.phase === "ended" ? false : prev.slowLink,
        }));
      }),
    ];
    if (isHostQualityAvailable() || isHostQualityFieldAvailable()) {
      listeners.push(
        api.addListener("onHostSettingsChanged", (settings) => {
          if (!alive || !mayAct()) return;
          // No connection-phase gate: the Mac sends settings right after the
          // window list, which can beat the connected event to JS. Native
          // retires old ones, and leaving connected clears this.
          hostSettingsSeenRef.current = true;
          setSnapshot((prev) => ({ ...prev, hostSettings: settings }));
        }),
      );
    }
    // Native decides from its own ping round trips and publishes one event per
    // change. An older build without the event leaves this a no-op: nothing is
    // inferred from frames here, because a still desktop sends none.
    listeners.push(
      api.addListener("onSlowLinkChanged", ({ slow }) => {
        if (!alive || !mayObserve()) return;
        setSnapshot((prev) => (prev.slowLink === slow ? prev : { ...prev, slowLink: slow }));
      }),
    );
    const tryConnect = () => {
      if (!alive || !snapshotReady || connectAttemptedRef.current || !mayAct()) return;
      const current = connectionRef.current;
      if (current === null) return;
      connectAttemptedRef.current = true;
      if (ownerOf(current) !== undefined) return;
      // An ownerless Reconnecting is native's retry already running for this
      // Mac, not a connection to start: opening one would be superseded by
      // the live retry and its failure would hide the retry line. Adopt it,
      // fenced by the route this hook serves.
      if (current.phase === "reconnecting" && current.macId === macId) return;
      // Blur or a newer owner can come and go while Retry waits for its snapshot.
      if (retry !== pendingRetryRef.current) {
        if (current.phase === "idle") {
          setSnapshot((prev) => ({
            ...prev,
            error: m(msg("Mirror paused. Try again to connect.")),
          }));
        }
        return;
      }
      const readFailure = api.currentHomeRouteFailure;
      const readStart = api.currentMirrorStartOutcome;
      const feedback: ConnectionFeedback = { phase: "preparing" };
      feedbackRef.current = feedback;
      const generation = genRef.current;
      void (async () => {
        let attempt: string | undefined;
        try {
          attempt = await api.prepareHomeRoute(macId, revision);
          if (typeof attempt !== "string" || !attempt.trim()) {
            attempt = undefined;
            throw { code: "notConnected" };
          }
          if (
            !alive ||
            retry !== pendingRetryRef.current ||
            generation !== genRef.current ||
            !mayAct() ||
            ownerOf(connectionRef.current)
          ) {
            releaseAttempt(attempt);
            if (alive && connectionRef.current === current) {
              setSnapshot((prev) => ({
                ...prev,
                error: m(msg("Mirror paused. Try again to connect.")),
              }));
            }
            return;
          }
          feedback.owner = attempt;
          attemptRef.current = attempt;
          if ((readFailure || readStart) && attempt) {
            diagnosis.dispatch(macId, attempt, readFailure, readStart, mayAct);
          }
          await api.connectRoute(macId, attempt, macLabel);
          if (alive && (readFailure || readStart)) diagnosis.settle(attempt, undefined, true);
        } catch (error) {
          if (!alive || !mayAct()) return;
          if (attempt !== undefined && attemptRef.current !== attempt) return;
          if (attempt !== undefined) attemptRef.current = null;
          const rejected =
            readFailure && isMirrorError(error) && isHomeFailure(error.code)
              ? error.code
              : undefined;
          const startRejection =
            readStart &&
            attempt &&
            isMirrorError(error) &&
            (error.code === "homeRouteUnavailable" ||
              error.code === "homeProtocolMismatch" ||
              error.code === "superseded")
              ? error.code
              : undefined;
          if (attempt !== undefined && (readFailure || readStart)) {
            diagnosis.settle(attempt, rejected ?? startRejection);
          }
          const latest = connectionRef.current;
          if (latest !== current && (attempt === undefined || ownerOf(latest) !== attempt)) return;
          if (attempt === undefined && genRef.current !== generation) return;
          if (feedbackRef.current === feedback) feedbackRef.current = { phase: "failed" };
          if ((rejected && attempt !== undefined) || startRejection) return;
          setSnapshot((prev) => ({ ...prev, error: toMessage(error) }));
        }
      })();
    };

    // Each getter stands alone: one rejection must not skip the others.
    void (async () => {
      const [connection, sources, share, hostSettings, slowLink] = await Promise.all([
        api.getConnectionState().catch(() => null),
        api.getSources().catch(() => null),
        api.getShareState().catch(() => null),
        isHostQualityAvailable() || isHostQualityFieldAvailable()
          ? (api.getHostSettings?.().catch(() => null) ?? Promise.resolve(null))
          : Promise.resolve(null),
        api.getSlowLink?.().catch(() => false) ?? Promise.resolve(false),
      ]);
      if (!alive || !mayAct()) return;
      // Fresh only: a failed getter with no event never admits a connect from
      // a value retained by an earlier run.
      const nextConnection = connectionSeen ? connectionRef.current : connection;
      if (nextConnection && foreign(nextConnection)) return rejectForeign();
      if (!connectionSeen && connection !== null) diagnosis.observe(connection);
      if (!connectionSeen && nextConnection !== null) acceptConnection(nextConnection);
      snapshotReady = nextConnection !== null;
      // Initial singleton getters can describe a previous viewer. Only the new attempt supplies offers.
      sourcesRef.current = null;
      shareStateRef.current = null;
      setSnapshot((prev) => ({
        ...prev,
        connection: nextConnection,
        sources: null,
        share: null,
        slowLink: nextConnection?.phase === "connected" ? slowLink : false,
        hostSettings:
          nextConnection?.phase === "connected" && !hostSettingsSeenRef.current
            ? hostSettings
            : prev.hostSettings,
        loading: false,
        error:
          connection === null || sources === null || share === null
            ? m(msg("Could not load the session. Some controls may be stale."))
            : null,
        unavailableNotice: null,
      }));
      tryConnect();
    })();
    return () => {
      alive = false;
      reconcilePictureRef.current = null;
      diagnosis.retire();
      retireShare();
      feedbackRef.current = null;
      // Invalidate pending work synchronously at unmount: a check captured
      // before this cleanup must not act after the route is gone.
      genRef.current += 1;

      for (const listener of listeners) listener.remove();
    };
  }, [
    macId,
    macLabel,
    revision,
    retry,
    mayAct,
    retireShare,
    retireDirectStart,
    settleDirectOffer,
    diagnosis,
    retireRouteFocus,
    retireControl,
    clearPictureConsent,
    commitAutoKeyboard,
  ]);

  const renderedOwner = ownerOf(snapshot.connection);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- announces the native connection diagnosis once, to the reader
  useEffect(() => {
    const feedback = feedbackRef.current;
    if (readerEnabled === null || !mayAct() || !announce) return;
    if (startOutcome && startLine) {
      if (feedback) feedback.announced = true;
      if (diagnosis.takeAnnouncement(macId, mayAct, startOutcome) && readerEnabled)
        announce(startLine);
      return;
    }
    if (!feedback || feedback.announced) return;
    if (feedback.phase === "preparing") return;
    if (feedback.phase !== "connected") {
      feedback.announced = true;
      if (!readerEnabled) return;
      const recovery = describeCloseReason(feedback.recovery ?? null);
      if (recovery !== null) announce(recovery);
      else if (feedback.phase === "connecting") announce(m(msg("Connecting…")));
      else if (feedback.phase === "failed") announce(m(msg("Connection failed")));
      else announce(m(msg("The mirror connection closed.")));
      return;
    }
    if (
      snapshot.share?.phase !== "sharing" ||
      snapshot.connection?.phase !== "connected" ||
      renderedOwner !== feedback.owner
    )
      return;
    if (!readerEnabled || !getOptionalAppShareMirrorView()) {
      feedback.announced = true;
      return;
    }
    // Share events and frame callbacks lack an owner. Confirm the local session once.
    let current = true;
    const windowOwner = macWindowRef.current;
    const api = getAppShareMirror();
    void (async () => {
      const share = await api.getShareState().catch(() => null);
      if (!current || share?.phase !== "sharing" || feedbackRef.current !== feedback) return;
      const live = await api.getConnectionState().catch(() => null);
      if (
        current &&
        mayAct() &&
        feedbackRef.current === feedback &&
        macWindowRef.current === windowOwner &&
        (!windowOwner || share.target === "window") &&
        live?.phase === "connected" &&
        live.macId === macId &&
        live.owner === feedback.owner
      ) {
        feedback.announced = true;
        announce(m(msg("Mirror is ready.")));
      }
    })();
    return () => {
      current = false;
    };
  }, [
    announce,
    macId,
    mayAct,
    readerEnabled,
    snapshot.connection?.phase,
    renderedOwner,
    snapshot.error,
    homeFailure,
    diagnosis,
    startOutcome,
    startLine,
    snapshot.share?.phase,
  ]);

  const reload = useCallback(() => {
    if (!mayAct() || ownerOf(connectionRef.current) !== undefined) return;
    retireDirectStart();
    retireControl();
    diagnosis.retire();
    feedbackRef.current = null;
    const attempt = attemptRef.current;
    if (attempt !== null) {
      attemptRef.current = null;
      releaseAttempt(attempt);
    }
    setSnapshot((prev) => ({ ...prev, loading: true, error: null }));
    pendingRetryRef.current = Symbol();
    setRetry(pendingRetryRef.current);
  }, [mayAct, retireDirectStart, retireControl, diagnosis]);

  /** Capture the current ownership for an intent that confirms later. */
  const captureToken = useCallback((): MirrorActionToken => {
    return { macId, gen: genRef.current, owner: ownerOf(connectionRef.current) };
  }, [macId]);

  const isActionCurrent = useCallback(
    (token: MirrorActionToken) =>
      mayAct() && genRef.current === token.gen && ownerOf(connectionRef.current) === token.owner,
    [mayAct],
  );

  /** Fail closed: verify this route still owns the live connection. */
  const checkOwnership = useCallback(
    async (token: MirrorActionToken, requireConnected = false): Promise<string | null> => {
      if (!isActionCurrent(token)) {
        return m(msg("The connection changed. Nothing was sent."));
      }
      let current: ConnectionState;
      try {
        current = await getAppShareMirror().getConnectionState();
      } catch {
        return m(msg("Could not confirm the connection. Nothing was sent."));
      }
      if (
        !isConnectionActionable(current, token.macId) ||
        token.owner === undefined ||
        (requireConnected && current.phase !== "connected")
      ) {
        return m(msg("This Mac is no longer connected. Nothing was sent."));
      }
      if (!isActionCurrent(token) || ownerOf(current) !== token.owner) {
        return m(msg("The connection changed. Nothing was sent."));
      }
      return null;
    },
    [isActionCurrent],
  );

  /**
   * The display native reports as sharing, named by the catalog it publishes.
   * A direct start supplies no display ID, so this is the only identity such a
   * share has; the remembered pick is never one.
   */
  const nativeShownScreen = ((): ScreenPicture | null => {
    const screen = snapshot.sources?.screen;
    const current = screen?.currentDisplayId;
    if (renderedOwner === undefined || screen === undefined || current === undefined) return null;
    const display = screen.displays.find((entry) => entry.id === current);
    return display === undefined
      ? null
      : { owner: renderedOwner, id: display.id, label: display.name };
  })();
  const shownScreen =
    isConnectionActionable(snapshot.connection, macId) &&
    snapshot.share?.phase === "sharing" &&
    snapshot.share.target === "screen"
      ? confirmed !== null &&
        confirmed.owner === renderedOwner &&
        // A live picture on another display is not this confirmed one.
        (snapshot.share.displayId === undefined || snapshot.share.displayId === confirmed.id)
        ? confirmed
        : nativeShownScreen
      : null;

  // Settlement and the picker continuation run in separate microtasks.
  const isCurrentShareResult = useCallback(
    (result: MirrorActionResult) => !leavingRef.current && resultRef.current === result && mayAct(),
    [mayAct],
  );

  // A live Full Screen share may open the window list too: the switch keeps
  // its target and restores it if the list is empty or the person cancels.
  const liveScreenShare = snapshot.share?.phase === "sharing" && snapshot.share.target === "screen";
  const canRequestWindow =
    active &&
    !acting &&
    !disconnecting &&
    !snapshot.loading &&
    snapshot.connection?.phase === "connected" &&
    snapshot.connection.macId === macId &&
    !!renderedOwner &&
    snapshot.sources?.unavailable === undefined &&
    getOptionalAppShareMirrorView() !== null &&
    (liveScreenShare ||
      ((snapshot.share === null || snapshot.share.phase === "none") &&
        snapshot.sources !== null &&
        hasWindowPicker(snapshot.sources) &&
        snapshot.sources.screen.canControl === false &&
        snapshot.sources.screen.canSelectSpaces !== true &&
        snapshot.sources.screen.spacesOwnership === undefined));

  const shareRoute = useCallback(
    async (
      selection:
        | Exclude<RouteShareSelection, { target: "screen" }>
        | { target: "screen"; displayId?: string },
      label?: string,
    ): Promise<MirrorActionResult | null> => {
      // Any explicit action (including a direct dispatch) takes the press.
      retireDirectStart();
      if (shareRef.current || teardownRef.current || macWindowRef.current) return null;
      const macWindow = selection.target === "macWindow";
      if (macWindow && (!canRequestWindow || Object.keys(selection).length !== 1)) return null;
      // The wire has no list-without-switching request: a window list only
      // arrives after a `mode: "windows"` viewer-mode request (kind 216), and
      // that request replaces the running picture (MirrorSession.shareMacWindow).
      // Keep the display so Cancel, an empty list or the timeout can go
      // straight back to it, and reopen the route through the one restart path.
      if (macWindow && liveScreenShare) {
        const screenShare =
          snapshot.share?.phase === "sharing" && snapshot.share.target === "screen"
            ? snapshot.share
            : null;
        const displayId =
          shownScreen?.id ?? snapshot.sources?.screen.currentDisplayId ?? screenShare?.displayId;
        const label =
          shownScreen?.label ??
          snapshot.sources?.screen.displays.find((display) => display.id === displayId)?.name;
        returnToScreenRef.current = {
          ...(displayId !== undefined ? { displayId } : {}),
          ...(label !== undefined ? { label } : {}),
        };
        setWindowSwitchAsk((ask) => ask + 1);
        return { ok: true };
      }
      const token = captureToken();
      const { owner } = token;
      const windowRevoked = () =>
        selection.target !== "screen" && snapshot.windowEpoch !== windowEpochRef.current;
      const staleStart = () =>
        selection.target === "screen" &&
        selection.displayId === undefined &&
        (snapshot.sources === null || snapshot.sources !== sourcesRef.current);
      const eligible = () =>
        isActionCurrent(token) &&
        isConnectionActionable(connectionRef.current, token.macId) &&
        (!macWindow ||
          (connectionRef.current?.phase === "connected" &&
            attemptRef.current === owner &&
            snapshot.sources === sourcesRef.current)) &&
        !staleStart() &&
        !windowRevoked();
      if (owner === undefined || owner !== renderedOwner || !eligible()) return null;

      if (directDispatchRef.current === null) retireDirect();
      const request = { dispatched: false, silent: false };
      shareRef.current = request;
      if (directDispatchRef.current !== null) directDispatchRef.current.request = request;
      resultRef.current = null;
      setActing(true);
      const finish = (result: MirrorActionResult) => {
        if (shareRef.current !== request) return null;
        // A person leaving owns no send: a late failure must not wake a toast.
        // A start that did land still settles as itself.
        if (leavingRef.current && !result.ok) return null;
        if (!request.silent && isActionCurrent(token)) resultRef.current = result;
        return result;
      };
      try {
        const blocked = await checkOwnership(token, macWindow);
        // The teardown slot is taken synchronously: a stop that began while
        // this read was pending owns the surface, so no native call follows.
        if (shareRef.current !== request || teardownRef.current || !eligible()) return null;
        if (blocked !== null) return finish({ ok: false, message: blocked });
        let target: RouteShareSelection;
        if (selection.target === "screen") {
          const preferences = preferencesRef.current.streamPreferences;
          if (!preferences) return finish({ ok: false, message: preferencesError() });
          target = { target: "screen", displayId: selection.displayId, ...preferences };
        } else {
          target = selection;
        }
        const api = getAppShareMirror();
        const focus = routeFocusRef.current ?? api.beginRouteFocus(token.macId);
        if (shareRef.current !== request || !eligible()) {
          if (focus !== undefined && routeFocusRef.current !== focus) api.endRouteFocus(focus);
          return null;
        }
        if (focus === undefined || (macWindow && (typeof focus !== "string" || !focus.trim()))) {
          return finish({
            ok: false,
            message: m(msg("Could not confirm the connection. Nothing was sent.")),
          });
        }
        routeFocusRef.current = focus;
        const picture =
          selection.target === "screen" && selection.displayId !== undefined && label?.trim()
            ? { owner, id: selection.displayId, label }
            : null;
        // Name the pick from facts held now: the chosen label, else the
        // display's own name (the Mac's current one for a direct start), else
        // the window's app and title. A window-list start names nothing here:
        // the chooser itself lists every window by name.
        const openingName = (): string | null => {
          if (selection.target === "screen") {
            const displayId = selection.displayId ?? snapshot.sources?.screen.currentDisplayId;
            return (
              label?.trim() ||
              snapshot.sources?.screen.displays.find((display) => display.id === displayId)?.name ||
              null
            );
          }
          if (selection.target === "windowChoice") {
            const choice = snapshot.sources?.window.offer?.choices.find(
              (entry) => entry.id === selection.choiceId,
            );
            return choice === undefined
              ? null
              : // oxlint-disable-next-line t3code/no-em-dash-copy -- app and window title separator, not a sentence
                [choice.app, choice.title].filter(Boolean).join(" — ") || null;
          }
          return null;
        };
        setOpeningTo(openingName());
        request.dispatched = true;
        displayStart.current = null;
        if (picture && shownScreen && picture.id !== shownScreen.id) setSwitchingTo(picture.label);
        if (macWindow) {
          macWindowRef.current = token;
          windowChoice.current = null;
          rawSourcesRef.current = null;
          setChoosing(false);
          sourcesRef.current = null;
          shareStateRef.current = { phase: "starting", target: "window" };
          windowFailureRef.current = null;
          setWindowFailure(null);
          setSnapshot((prev) => ({
            ...prev,
            pendingWindow: token,
            sources: null,
            share: { phase: "starting", target: "window" },
          }));
        }
        await api.shareRoute(owner, focus, macWindow ? { target: "macWindow" } : target);
        // Native resolves after surface acceptance or a regrant of the running picture.
        if (shareRef.current !== request) return null;
        if (macWindow) {
          const share = await api.getShareState();
          const lostOwner = await checkOwnership(token, true);
          if (shareRef.current !== request || macWindowRef.current !== token) return null;
          if (lostOwner !== null || routeFocusRef.current !== focus || !isWindowPicture(share)) {
            throw { code: "noPicture" };
          }
          if (windowChoice.current !== token) throw { code: "notOffered" };
          setSnapshot((prev) => ({ ...prev, pendingWindow: null, share }));
          setWindowWait(null);
          shareStateRef.current = share;
          reconcilePictureRef.current?.();
        } else if (selection.target === "screen" && isActionCurrent(token) && !request.silent) {
          displayStart.current = {
            token,
            focus,
            ...(selection.displayId !== undefined ? { displayId: selection.displayId } : {}),
          };
        }
        // A superseded or tearing-down dispatch never overwrites the accepted
        // picture's identity; only a current answer may.
        if (!teardownRef.current && isActionCurrent(token)) setConfirmed(picture);
        return finish({ ok: true });
      } catch (value) {
        if (macWindow) setWindowWait(null);
        if (macWindowRef.current === token) {
          retireWindow();
          // A timeout keeps a manual Try again; a plain refusal is said as it
          // is and leaves the ordinary Retry.
          if (isMirrorError(value) && value.code === "timeout") {
            windowFailureRef.current = toMessage(value);
            setWindowFailure(windowFailureRef.current);
          }
          void getAppShareMirror()
            .stopSharingRoute(owner)
            .catch(() => releaseAttempt(owner));
        }
        // Native teardown can reject a pending start before it publishes the close reason.
        if (
          directAttemptRef.current?.request === request &&
          isMirrorError(value) &&
          value.code === "cancelled"
        ) {
          directAttemptRef.current = null;
          return null;
        }
        return finish({ ok: false, message: toMessage(value) });
      } finally {
        if (shareRef.current === request) {
          shareRef.current = null;
          setSwitchingTo(null);
          setOpeningTo(null);
          setActing(false);
        }
      }
    },
    [
      canRequestWindow,
      captureToken,
      checkOwnership,
      preferencesError,
      retireDirect,
      retireDirectStart,
      retireWindow,
      isActionCurrent,
      liveScreenShare,
      renderedOwner,
      shownScreen,
      snapshot.sources,
      snapshot.windowEpoch,
    ],
  );

  // One press owns one dispatch: the decision was fixed at offer intake, so
  // no later update can substitute a target or rescue an unsupported offer.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the one press follows the native connection it was admitted to
  useEffect(() => {
    const decision = directDecisionRef.current;
    if (decision === null) return;
    if (!active || !mayAct()) {
      directDecisionRef.current = null;
      return;
    }
    const connection = snapshot.connection;
    if (
      snapshot.displaced ||
      connection?.phase === "reconnecting" ||
      genRef.current !== decision.gen ||
      ownerOf(connection) !== decision.owner
    ) {
      directDecisionRef.current = null;
      return;
    }
    if (connection?.phase !== "connected" || connection.macId !== macId) return;
    if (decision.outcome === "unsupported") {
      directDecisionRef.current = null;
      return;
    }
    if (sourcesRef.current !== decision.sources) {
      // Replaced after intake, never rescued: fail closed.
      directDecisionRef.current = null;
      setDirectError(directUnavailableLine(sourcesRef.current ?? emptySources));
      return;
    }
    if (snapshot.sources !== decision.sources) return;
    if (decision.intent === "screen" && !streamPreferences) {
      if (loadFailure) {
        directDecisionRef.current = null;
        setDirectError(preferencesError());
      }
      return;
    }
    if (decision.intent === "window" && !canRequestWindow) {
      if (shareRef.current !== null || macWindowRef.current !== null || teardownRef.current) {
        directDecisionRef.current = null;
      }
      return;
    }
    directDecisionRef.current = null;
    const attempt: DirectAttempt = { owner: decision.owner, gen: decision.gen, request: null };
    directAttemptRef.current = attempt;
    directDispatchRef.current = attempt;
    const pending = shareRoute(
      decision.intent === "screen" ? { target: "screen" } : { target: "macWindow" },
    );
    directDispatchRef.current = null;
    void pending.then((result) => {
      // A retired, replaced or already-reported attempt owns nothing now.
      if (directAttemptRef.current !== attempt) return;
      directAttemptRef.current = null;
      if (result === null) {
        // Consumed, then suppressed before native dispatch: fail closed and
        // require a new manual action instead of retrying on the next offer.
        if (
          mayAct() &&
          genRef.current === decision.gen &&
          connectionRef.current?.phase === "connected" &&
          ownerOf(connectionRef.current) === decision.owner
        ) {
          setDirectError(directUnavailableLine(sourcesRef.current ?? emptySources));
        }
        return;
      }
      if (!result.ok && isCurrentShareResult(result)) setDirectError(result.message);
    });
  }, [
    active,
    canRequestWindow,
    isCurrentShareResult,
    macId,
    mayAct,
    loadFailure,
    preferencesError,
    streamPreferences,
    shareRoute,
    snapshot.connection,
    snapshot.displaced,
    snapshot.sources,
  ]);

  const cancelWindow = useCallback(() => {
    // A person leaving the window owns no return: the next opening is a new
    // press, not a resume of this one.
    forgetWindow(macId);
    setWindowWait(null);
    if (windowFailureRef.current !== null) {
      windowFailureRef.current = null;
      setWindowFailure(null);
    }
    const restarting = windowRestartRef.current !== null;
    if (restarting) {
      // A Cancel during the retry ends it: no late continuation may reconnect
      // or ask, and no old owner may paint over what is left.
      windowRestartOp.current += 1;
      windowAskRef.current = null;
      setWindowAsk(null);
      commitWindowRestart(null);
      retireDirect();
    }
    const token = macWindowRef.current ?? snapshot.pendingWindow;
    if (
      token?.owner &&
      macWindowRef.current === token &&
      shareRef.current &&
      !teardownRef.current &&
      isActionCurrent(token)
    ) {
      retireDirect();
      retireShare();
      const api = getAppShareMirror();
      // Revoke queued admission as well as a start already waiting on the Mac.
      const focus = routeFocusRef.current;
      routeFocusRef.current = undefined;
      if (focus !== undefined) api.endRouteFocus(focus);
      const owner = token.owner;
      void api.stopSharingRoute(owner).catch(() => releaseAttempt(owner));
      // The window list replaced a live Full Screen: leave it the same way
      // the retry path does, by reconnecting and sharing that display again.
      if (returnToScreenRef.current !== null) {
        restoreScreenRef.current = returnToScreenRef.current;
        setWindowSwitchAsk((ask) => ask + 1);
      }
      return;
    }
    if (restarting) {
      // Nothing was asked on the reconnected link: close the chooser view and
      // keep the home connection the retry opened.
      shareRef.current = null;
      setActing(false);
      setChoosing(false);
      macWindowRef.current = null;
      windowChoice.current = null;
      rawSourcesRef.current = null;
      sourcesRef.current = null;
      shareStateRef.current = null;
      setSnapshot((prev) => ({ ...prev, pendingWindow: null, share: null, sources: null }));
    }
    // Leaving a window list that replaced Full Screen goes back to it: the
    // restart path reconnects and re-shares the remembered display.
    if (returnToScreenRef.current !== null) {
      restoreScreenRef.current = returnToScreenRef.current;
      setWindowSwitchAsk((ask) => ask + 1);
    }
  }, [
    macId,
    snapshot.pendingWindow,
    isActionCurrent,
    retireDirect,
    retireShare,
    commitWindowRestart,
  ]);

  /** Leave the window list for a real Full Screen share, remembered or default. */
  const shareFullScreen = useCallback(() => {
    if (windowRestartRef.current === null && snapshot.pendingWindow === null) return;
    restoreScreenRef.current = returnToScreenRef.current ?? {};
    setWindowSwitchAsk((ask) => ask + 1);
  }, [snapshot.pendingWindow]);

  /**
   * One manual window retry, for Refresh, Try again and Choose another
   * window: it stops the running request, disconnects its link, then opens a
   * fresh attempt and asks for a window. The next attach decides whether the
   * fresh offer reattaches the last window or waits for a pick.
   */
  const restartWindow = useCallback(async () => {
    // Read the intent even when this tap is refused: it belongs to one press,
    // never to the next restart.
    const attach = windowAttachRef.current;
    windowAttachRef.current = false;
    if (!mayAct() || teardownRef.current || disconnecting) return;
    if (windowRestartRef.current?.phase === "running") return;
    const previous = macWindowRef.current;
    const closed = snapshot.connection?.phase === "closed" ? snapshot.connection : null;
    const ended = snapshot.share?.phase === "ended" ? snapshot.share : null;
    const oldOwner =
      previous?.owner ?? ownerOf(connectionRef.current) ?? closed?.endedOwner ?? ended?.endedOwner;
    const api = getAppShareMirror();
    const op = ++windowRestartOp.current;
    const current = () => windowRestartOp.current === op && mayAct();
    commitWindowRestart({ phase: "running" });
    setWindowWait(null);
    setWindowResume(null);
    setDirectError(null);
    setChoosing(false);
    setActing(false);
    diagnosis.retire();
    feedbackRef.current = null;
    shareRef.current = null;
    macWindowRef.current = null;
    windowChoice.current = null;
    rawSourcesRef.current = null;
    sourcesRef.current = null;
    setSnapshot((prev) => ({ ...prev, sources: null, error: null }));
    try {
      if (oldOwner !== undefined) {
        // End the list request first, then the link it lives on. Both settle
        // only after the owner released them, so no second request can ride
        // the old one.
        await api.stopSharingRoute(oldOwner).catch(() => {});
        if (!current()) return;
        await api.disconnectRoute(oldOwner).catch(() => {});
        if (!current()) return;
      }
      // The old owner is released: fence it so none of its late events can
      // change the next list.
      genRef.current += 1;
      attemptRef.current = null;
      const focus = routeFocusRef.current;
      routeFocusRef.current = undefined;
      if (focus !== undefined) api.endRouteFocus(focus);
      directStartRef.current = null;
      directDecisionRef.current = null;
      directAttemptRef.current = null;
      shareStateRef.current = null;
      const attempt = await api.prepareHomeRoute(macId, revision);
      if (!current()) {
        releaseAttempt(attempt);
        return;
      }
      attemptRef.current = attempt;
      await api.connectRoute(macId, attempt, macLabel);
      if (!current()) return;
      // The reconnect carries no share: the ask below starts the new one.
      setSnapshot((prev) => ({ ...prev, share: null }));
      shareStateRef.current = null;
      // Try again reattaches the window it was waiting on; the resume reads
      // the fresh offer and never guesses a missing or ambiguous row.
      const remembered = attach ? recallWindow(macId) : null;
      if (remembered !== null) {
        resumeWindowRef.current = remembered;
        windowResumeSeenRef.current = false;
        setWindowResume("pending");
      }
      windowAskRef.current = { op, previous, asked: false };
      setWindowAsk(op);
    } catch (value) {
      if (!current()) return;
      commitWindowRestart({ phase: "failed", message: toMessage(value) });
    }
  }, [
    commitWindowRestart,
    diagnosis,
    disconnecting,
    macId,
    macLabel,
    mayAct,
    revision,
    snapshot.connection,
    snapshot.share,
  ]);

  // The one switch into (or back out of) the window list runs through the
  // restart path: it stops the old request, reopens the route and lets the ask
  // below choose what to share next.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows a Share Source press that replaced a live Full Screen
  useEffect(() => {
    if (windowSwitchAsk === 0 || handledWindowSwitchRef.current === windowSwitchAsk) return;
    handledWindowSwitchRef.current = windowSwitchAsk;
    void restartWindow();
  }, [restartWindow, windowSwitchAsk]);

  // Ask again only on the reconnected route's fresh offer; the restart's op
  // fences every answer. A definitive offer without the window picker is the
  // Mac's refusal, said once instead of looped.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the Mac's window offer, which arrives outside React
  useEffect(() => {
    const ask = windowAskRef.current;
    if (ask === null || ask.op !== windowAsk || ask.asked) return;
    if (windowRestartRef.current?.phase !== "running" || !mayAct()) return;
    // The list was left for Full Screen: the reconnected route shares the
    // remembered display, or the Mac's current one, instead of a window.
    const restore = restoreScreenRef.current;
    if (restore !== null) {
      // The reconnected owner must be the rendered one: the token below is
      // captured from this render, and the old link's owner would be refused.
      if (renderedOwner !== attemptRef.current) return;
      // A default start needs the fresh catalog to prove what the Mac offers.
      if (restore.displayId === undefined && snapshot.sources === null) return;
      restoreScreenRef.current = null;
      ask.asked = true;
      void shareRoute(
        {
          target: "screen",
          ...(restore.displayId !== undefined ? { displayId: restore.displayId } : {}),
        },
        restore.label,
      ).then((result) => {
        if (windowRestartOp.current !== ask.op) return;
        windowAskRef.current = null;
        setWindowAsk(null);
        if (result === null || !result.ok) {
          commitWindowRestart({
            phase: "failed",
            message: result?.message ?? m(msg("The window list closed.")),
          });
          return;
        }
        returnToScreenRef.current = null;
        commitWindowRestart(null);
      });
      return;
    }
    if (!canRequestWindow) {
      const publication = snapshot.sources;
      if (publication !== null && isDefinitiveOffer(publication) && !hasWindowPicker(publication)) {
        windowAskRef.current = null;
        setWindowAsk(null);
        commitWindowRestart({ phase: "failed", message: directUnavailableLine(publication) });
      }
      return;
    }
    ask.asked = true;
    void shareRoute({ target: "macWindow" }).then((result) => {
      if (windowRestartOp.current !== ask.op || windowRestartRef.current?.phase !== "running")
        return;
      if (result === null) {
        windowAskRef.current = null;
        commitWindowRestart({
          phase: "failed",
          message: m(msg("The window list closed.")),
        });
      } else if (!result.ok) {
        windowAskRef.current = null;
        commitWindowRestart({ phase: "failed", message: result.message });
      }
    });
  }, [
    canRequestWindow,
    commitWindowRestart,
    mayAct,
    renderedOwner,
    shareRoute,
    snapshot.sources,
    windowAsk,
  ]);

  // The new request owns the chooser as soon as it exists: the retry is over.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retires the retry when the native window request appears
  useEffect(() => {
    const ask = windowAskRef.current;
    if (ask === null || ask.op !== windowRestartOp.current || !ask.asked) return;
    if (snapshot.pendingWindow && snapshot.pendingWindow !== ask.previous) {
      windowAskRef.current = null;
      setWindowAsk(null);
      commitWindowRestart(null);
    }
  }, [commitWindowRestart, snapshot.pendingWindow]);

  // A shared window is the person's answer: the Full Screen target it replaced
  // is spent and must not be restored by a later Cancel.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the Mac's share state, which arrives outside React
  useEffect(() => {
    if (snapshot.share?.phase === "sharing" && snapshot.share.target === "window") {
      returnToScreenRef.current = null;
    }
  }, [snapshot.share]);

  const pendingOffer = snapshot.pendingWindow ? snapshot.sources?.window.offer : undefined;
  const chooseWindow = useCallback(
    async (choiceId: string) => {
      const token = snapshot.pendingWindow;
      const focus = routeFocusRef.current;
      if (
        !token?.owner ||
        !focus ||
        !pendingOffer ||
        pendingOffer.phase !== "ready" ||
        !pendingOffer.choices.some(
          (choice) => choice.kind === "window" && choice.id === choiceId,
        ) ||
        sourcesRef.current?.window.offer !== pendingOffer ||
        // One choice at a time: a second press is refused, not queued.
        choiceRef.current ||
        windowChoice.current ||
        macWindowRef.current !== token ||
        !shareRef.current?.dispatched ||
        teardownRef.current ||
        !isActionCurrent(token)
      )
        return;
      // A new ask owns the chooser again: the old resume line is spent.
      setWindowResume(null);
      const choice: WindowChoiceAttempt = {
        token,
        offerId: pendingOffer.offerId,
        choiceId,
      };
      choiceRef.current = choice;
      setChoosing(true);
      try {
        await getAppShareMirror().shareRoute(token.owner, focus, {
          target: "windowChoice",
          offerId: choice.offerId,
          choiceId,
        });
        if (choiceRef.current !== choice) return;
        choiceRef.current = null;
        // The accepted start is only marked once the choice really landed:
        // a rejection leaves the pending offer retryable.
        if (macWindowRef.current !== token || !isActionCurrent(token)) return;
        windowChoice.current = token;
        const picked = pendingOffer.choices.find((entry) => entry.id === choiceId);
        if (picked !== undefined) {
          rememberWindow(macId, picked);
          // The picture has not arrived yet: this wait now owns its own line.
          // A frame that already beat this answer keeps the wait ended.
          if (shareStateRef.current?.phase !== "sharing") setWindowWait({ app: picked.app });
        }
        setDirectError(null);
      } catch (error) {
        if (choiceRef.current !== choice) return;
        choiceRef.current = null;
        setChoosing(false);
        // Never cancel: the Mac may have accepted the start already, and a
        // failed choice must leave the pending window alive for a retry.
        setDirectError(toMessage(error));
      }
    },
    [isActionCurrent, macId, pendingOffer, snapshot.pendingWindow],
  );

  // A returning press attaches its own window again. The fresh offer is the
  // existence check: one unique app-and-title row. A denied offer or a ready
  // list without that row ends the wait; a publication that is not the window
  // request's answer never does, because a queued screen-only event can
  // arrive after the request started. A request retired by the link the
  // return replaced is not an answer either: the Mac's list is the only proof
  // the window is gone, so the press waits for the bounded re-ask below. The
  // Mac's own offer deadline bounds a wait whose ready list never comes.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the Mac's fresh window offer, which arrives outside React
  useEffect(() => {
    if (windowResume !== "pending") return;
    const remembered = resumeWindowRef.current;
    if (remembered === null) return;
    if (snapshot.share?.phase === "sharing" && snapshot.share.target === "window") {
      // Satisfied for now, not consumed: the replaced link may drop this
      // share, and the re-arm below then attaches the window again.
      windowResumeHeldRef.current = true;
      setWindowResume(null);
      return;
    }
    const token = snapshot.pendingWindow ?? null;
    const publication = snapshot.sources;
    const offer = publication?.window.offer;
    if (token === null) {
      // Nothing was asked yet, or the request was retired before the list
      // answered: wait for the re-ask, and give up only when they are spent.
      if (!windowResumeSeenRef.current) return;
      if (windowResumeAsksRef.current < WINDOW_RESUME_ASKS) return;
      setWindowResume("ended");
      return;
    }
    windowResumeSeenRef.current = true;
    if (offer === undefined) {
      // No list yet: a closed link is not proof either, while a re-ask may
      // still bring the Mac's answer.
      if (
        snapshot.connection?.phase === "closed" &&
        windowResumeAsksRef.current >= WINDOW_RESUME_ASKS
      )
        setWindowResume("ended");
      return;
    }
    if (offer.phase === "denied") {
      setWindowResume("ended");
      return;
    }
    if (offer.phase !== "ready") return;
    if (
      macWindowRef.current !== token ||
      !shareRef.current?.dispatched ||
      choiceRef.current !== null ||
      windowChoice.current !== null ||
      teardownRef.current !== null ||
      !isActionCurrent(token)
    )
      return;
    const match = matchWindow(remembered, offer.choices);
    resumeWindowRef.current = null;
    if (match.kind === "missing") {
      setWindowResume("ended");
      return;
    }
    if (match.kind === "ambiguous") {
      setWindowResume("ambiguous");
      return;
    }
    setWindowResume(null);
    void chooseWindow(match.choice.id);
  }, [
    chooseWindow,
    isActionCurrent,
    snapshot.connection,
    snapshot.pendingWindow,
    snapshot.share,
    snapshot.sources,
    windowResume,
  ]);

  // A held share that is gone was dropped by a link, not ended by the Mac:
  // its share state becomes none (or the connection retires it), while a real
  // end is published as ended. Arm the remembered window again so the fresh
  // link re-attaches it; a real end keeps the ordinary ended presentation.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the share the replaced link drops, which arrives outside React
  useEffect(() => {
    if (!windowResumeHeldRef.current || windowResume !== null) return;
    const share = snapshot.share;
    if (share !== null && (share.phase === "sharing" || share.phase === "starting")) return;
    windowResumeHeldRef.current = false;
    if (share?.phase === "ended") return;
    const latest = recallWindow(macId);
    if (latest === null) return;
    resumeWindowRef.current = latest;
    setWindowResume("pending");
  }, [macId, snapshot.share, windowResume]);

  // The return's first window request can be retired by the link the return
  // replaces. Ask the Mac again on the fresh link instead of claiming the
  // share ended: its ready list still decides whether the window is there.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the reconnected link and its fresh offer, which arrive outside React
  useEffect(() => {
    if (windowResume !== "pending") return;
    // One request at a time: the first ask may still be in flight before its
    // token renders, so the synchronous slots decide, not the snapshot alone.
    if (
      snapshot.pendingWindow != null ||
      shareRef.current !== null ||
      macWindowRef.current !== null ||
      teardownRef.current !== null
    )
      return;
    if (windowResumeAsksRef.current >= WINDOW_RESUME_ASKS) return;
    if (!canRequestWindow) return;
    windowResumeAsksRef.current += 1;
    void shareRoute({ target: "macWindow" });
  }, [canRequestWindow, shareRoute, snapshot.pendingWindow, windowResume]);

  const windowResumeNote =
    windowResume === "ended"
      ? m(msg("The window share ended. Choose a window."))
      : windowResume === "ambiguous"
        ? m(msg("More than one window has that name. Choose a window."))
        : null;

  const stopAndDisconnect = useCallback(
    (token = captureToken()): Promise<string | null> => {
      if (token.macId !== macId)
        return Promise.resolve(m(msg("The connection changed. Nothing was sent.")));
      // Leaving ends any pending Full Screen return with this session.
      returnToScreenRef.current = null;
      restoreScreenRef.current = null;
      const inFlight = teardownRef.current;
      if (inFlight !== null) {
        // One native stop/disconnect per owner: a second press shares its result.
        return inFlight.owner === token.owner
          ? inFlight.promise
          : Promise.resolve(m(msg("The connection changed. Nothing was sent.")));
      }
      // A leave is intentional before any await: the close and churn it causes
      // must not read as a failure, a recovery or a late send. Only a failed
      // teardown clears the intent, so a genuine native error still reports.
      leavingRef.current = true;
      setLeaving(true);
      const forgetIntent = () => {
        leavingRef.current = false;
        setLeaving(false);
      };
      const slot: TeardownSlot = { owner: token.owner ?? "", promise: Promise.resolve(null) };
      // Claim the slot before any ownership read: a share settling from that
      // same read must already see the teardown owns the surface.
      teardownRef.current = slot;
      slot.promise = (async (): Promise<string | null> => {
        try {
          let owner = token.owner;
          const blocked = await checkOwnership(token);
          if (blocked !== null) {
            if (!mayAct()) {
              forgetIntent();
              return blocked;
            }
            // A retry or replacement can move the link under the confirmation.
            // Leaving still addresses the live session, and a link that is
            // already gone has nothing left to tear down.
            let live: ConnectionState | null;
            try {
              live = await getAppShareMirror().getConnectionState();
            } catch {
              forgetIntent();
              return blocked;
            }
            if (live !== null && live.phase !== "idle" && live.macId !== macId) {
              forgetIntent();
              return blocked;
            }
            if (live === null || live.phase === "idle" || live.phase === "closed") return null;
            // An ownerless native retry still holds this route's attempt token.
            owner = ownerOf(live) ?? attemptRef.current ?? owner;
          }
          if (owner === undefined) return null;
          retireDirect();
          // A teardown owns no consent: drop the ask, stop and keyboard intent
          // before the native disconnect can race their settlements.
          retireControl();
          clearPictureConsent();
          if (macWindowRef.current) retireShare();
          else silenceShare();
          setDisconnecting(true);
          try {
            const api = getAppShareMirror();
            await api.stopSharingRoute(owner);
            // Stop may retire this connection. The same token still fences the
            // second call; a newer teardown never reuses this one's owner.
            if (teardownRef.current !== slot)
              return m(msg("The connection changed. Nothing was sent."));
            await api.disconnectRoute(owner);
            return null;
          } catch (value) {
            forgetIntent();
            return toMessage(value);
          }
        } finally {
          if (teardownRef.current === slot) teardownRef.current = null;
          setDisconnecting(false);
        }
      })();
      return slot.promise;
    },
    [
      captureToken,
      checkOwnership,
      macId,
      mayAct,
      retireControl,
      clearPictureConsent,
      retireDirect,
      retireShare,
      silenceShare,
    ],
  );

  /**
   * Whether the exact presentation a press was drawn for still owns the live
   * link. `allowAdvance` admits the Mac moving the same ask to pending or
   * active, which must keep Cancel usable; it never admits another display.
   */
  const isControlTargetCurrent = useCallback(
    (presentation: ControlPresentation, allowAdvance: boolean): boolean => {
      if (!mayAct() || genRef.current !== presentation.gen) return false;
      // A teardown or a share start/display switch owns the surface: a saved
      // Request must not dispatch while its ownership is still awaiting.
      if (teardownRef.current || shareRef.current !== null) return false;
      if (!isControlRevision(presentation.revision)) return false;
      if (!presentation.focus.trim() || attemptRef.current !== presentation.owner) return false;
      const connection = connectionRef.current;
      if (connection?.phase !== "connected" || ownerOf(connection) !== presentation.owner) {
        return false;
      }
      if (!isConnectionActionable(connection, macId)) return false;
      if (routeFocusRef.current !== presentation.focus) return false;
      const share = shareStateRef.current;
      if (share?.phase !== "sharing") return false;
      if (shareKeyOf(share) !== presentation.shareKey) return false;
      const sources = sourcesRef.current;
      if (
        sources === null ||
        sources.unavailable !== undefined ||
        (share.target === "screen"
          ? !sources.screen.offered || sources.screen.displays.length === 0
          : macWindowRef.current === null ||
            windowChoice.current !== macWindowRef.current ||
            sources.screen.controlState !== "active") ||
        sources.screen.controlRevision !== presentation.revision ||
        sources.screen.currentDisplayId !== presentation.displayId ||
        sources.screen.spacesOwnership !== presentation.ownership
      ) {
        return false;
      }
      const consent = sources.screen.controlState;
      if (consent === undefined) return false;
      if (consent === presentation.consent) return true;
      if (!allowAdvance || (consent !== "pending" && consent !== "active")) return false;
      const attempt = controlAttemptRef.current;
      return attempt !== null && sameControlPresentation(attempt.presentation, presentation);
    },
    [macId, mayAct],
  );

  /**
   * Ask the Mac for control of the live full display. Only the exact
   * presentation captured at render travels; the Mac decides, and this
   * promise never turns the UI active by itself.
   */
  const requestControl = useCallback(
    async (presentation: ControlPresentation): Promise<string | null> => {
      if (!isRouteControlAvailable() || controlAttemptRef.current !== null) return null;
      if (presentation.consent !== "available") return null;
      if (!isControlRevision(presentation.revision)) return null;
      if (!isControlTargetCurrent(presentation, false)) return null;
      const attempt: ControlAttempt = {
        id: ++controlOpSeq.current,
        presentation,
        kind: "request",
        advanced: false,
      };
      controlAttemptRef.current = attempt;
      setControlRequest(attempt);
      try {
        await getAppShareMirror().requestRouteControl(
          presentation.owner,
          presentation.focus,
          presentation.revision,
        );
      } catch (value) {
        if (controlAttemptRef.current !== attempt) return null;
        if (!attempt.advanced) retireControl();
        return toMessage(value);
      }
      // Deliberately no settlement: a delivered ask stays cancellable until
      // the Mac's Sources consent retires it, so a promise resolving before
      // the pending publication cannot restore Request or remove Cancel.
      return null;
    },
    [isControlTargetCurrent, retireControl],
  );

  /**
   * Withdraw a pending ask or stop the active grant. Nothing changes locally
   * until the drawn presentation is validated; native Stop is dispatched first
   * and owns hiding the keyboard. The stopped grant stays suppressed until its
   * Sources consent retires or the stop fails definitively.
   */
  const stopControl = useCallback(
    async (
      presentation: ControlPresentation,
      askId: number | undefined,
    ): Promise<string | null> => {
      const prior = controlAttemptRef.current;
      if (
        prior?.id !== askId ||
        (prior && !sameControlPresentation(prior.presentation, presentation))
      )
        return null;
      if (prior?.kind === "stop") return null;
      if (!isControlTargetCurrent(presentation, true)) return null;
      // Cancel keeps the originating ask's identity: owner, focus and revision
      // travel unchanged through the stop so native never stops a successor.
      const ask = prior?.kind === "request" ? prior.presentation : presentation;
      if (!isControlRevision(ask.revision)) return null;
      const attempt: ControlAttempt = {
        id: ++controlOpSeq.current,
        presentation: ask,
        kind: "stop",
        advanced: prior?.advanced === true || presentation.consent !== "available",
      };
      controlAttemptRef.current = attempt;
      setControlRequest(attempt);
      // Any queued keyboard settlement belongs to the grant being stopped.
      keyboardInFlightRef.current = null;
      keyboardOpRef.current += 1;
      setKeyboardBusy(false);
      try {
        await getAppShareMirror().stopRouteControl(ask.owner, ask.focus, ask.revision);
        if (controlAttemptRef.current !== attempt) return null;
        const current = sourcesRef.current?.screen;
        if (!current?.controlState || current.controlRevision !== ask.revision) {
          retireControl();
        }
        return null;
      } catch (value) {
        // Until withdrawal is confirmed the old controls stay disabled. Native
        // closes ambiguous withdrawals. Also close the exact still-current route
        // if the bridge itself failed to deliver this owner's Stop.
        if (controlAttemptRef.current !== attempt) return null;
        if (isControlTargetCurrent(presentation, true)) {
          try {
            await getAppShareMirror().disconnectRoute(ask.owner);
          } catch {
            // Transport close and route teardown both retire the live owner.
          }
        }
        return controlAttemptRef.current === attempt ? toMessage(value) : null;
      }
    },
    [isControlTargetCurrent, retireControl],
  );

  /** Show or hide the native keyboard for the exact active grant. */
  const setControlKeyboard = useCallback(
    async (presentation: ControlPresentation, visible: boolean): Promise<string | null> => {
      if (visible) {
        if (keyboardInFlightRef.current !== null) return null;
        if (controlAttemptRef.current?.kind === "stop") return null;
        // A show the drawn grant can no longer carry is named, never silent:
        // the button cannot see a stale revision or a replaced view.
        if (presentation.consent !== "active") return describeMirrorError("keyboardUnavailable");
        if (!isControlRevision(presentation.revision)) {
          return describeMirrorError("keyboardUnavailable");
        }
        if (!isControlTargetCurrent(presentation, false)) {
          return describeMirrorError("keyboardUnavailable");
        }
      } else {
        // Hiding is local: fence a show in flight instead of waiting on it.
        keyboardInFlightRef.current = null;
        keyboardOpRef.current += 1;
        setKeyboardBusy(false);
      }
      const op = ++keyboardOpRef.current;
      keyboardInFlightRef.current = op;
      setKeyboardBusy(true);
      try {
        await getAppShareMirror().setRouteKeyboard(
          presentation.owner,
          presentation.focus,
          visible,
          presentation.revision,
        );
        return null;
      } catch (value) {
        return keyboardInFlightRef.current === op ? toMessage(value) : null;
      } finally {
        if (keyboardInFlightRef.current === op) {
          keyboardInFlightRef.current = null;
          setKeyboardBusy(false);
        }
      }
    },
    [isControlTargetCurrent],
  );

  /**
   * Hide the phone's own keyboard. Local, so it never waits for a control
   * presentation; any show still in flight is fenced off first.
   */
  const dismissKeyboard = useCallback(async (owner: string | null): Promise<string | null> => {
    if (attemptRef.current === owner || attemptRef.current === null) {
      keyboardInFlightRef.current = null;
      keyboardOpRef.current += 1;
      setKeyboardBusy(false);
    }
    try {
      await getAppShareMirror().dismissKeyboard?.(owner);
      return null;
    } catch (value) {
      return toMessage(value);
    }
  }, []);

  /**
   * Ask native for one input mode on the exact active grant. The ask carries
   * the presentation's owner, focus and revision; the answer is the effective
   * mode and is applied only while that same presentation is still current.
   * This never asks the Mac for control.
   */
  const selectControlInputMode = useCallback(
    async (presentation: ControlPresentation, mode: MirrorInputMode): Promise<string | null> => {
      if (controlAttemptRef.current?.kind === "stop") return null;
      if (presentation.consent !== "active") return null;
      if (!isControlRevision(presentation.revision)) return null;
      if (!isControlTargetCurrent(presentation, false)) return null;
      const api = getAppShareMirror();
      if (!isMirrorInputModeAvailable() || api.setRouteInputMode === undefined) return null;
      const fence: MirrorInputModeFence = {
        owner: presentation.owner,
        focus: presentation.focus,
        revision: presentation.revision,
        generation: presentation.gen,
      };
      const id = inputModeOpRef.current + 1;
      const started = beginInputModeChange({
        state: inputModeStateRef.current,
        id,
        fence,
        requested: mode,
      });
      if (started === null) return null;
      // Only a started change owns the id: a refused press must stay a no-op
      // and leave the answer to the call already in flight applicable.
      inputModeOpRef.current = id;
      commitInputModeState(started);
      try {
        const answered = await api.setRouteInputMode(
          presentation.owner,
          presentation.focus,
          mode,
          presentation.revision,
        );
        if (inputModeOpRef.current !== id) return null;
        if (!isControlTargetCurrent(presentation, false)) return null;
        const settled = settleInputModeChange({
          state: inputModeStateRef.current,
          id,
          fence,
          snapshot: answered,
        });
        if (settled.applied) {
          const { owner, focus, gen } = presentation;
          setTrackpadViewer(answered.mode === "touchpad" ? { owner, focus, gen } : null);
          commitInputModeState(settled.state);
        }
        return null;
      } catch (value) {
        if (inputModeOpRef.current === id) {
          // Clear a rejected preference before making this grant selectable again.
          if (mode === "touchpad" && isControlTargetCurrent(presentation, false)) {
            setTrackpadViewer(null);
          }
          commitInputModeState(failInputModeChange(inputModeStateRef.current, id));
        }
        return toMessage(value);
      }
    },
    [commitInputModeState, isControlTargetCurrent],
  );

  /**
   * Switch the Mac to one desktop under the exact ownership the row showed.
   * The native owner rechecks the live lease; this only carries the frozen
   * request. Sent is dispatch only: the row moves on a later host offer.
   */
  const selectControlSpace = useCallback(
    async (
      presentation: ControlPresentation,
      request: MirrorSpaceRequest,
    ): Promise<MirrorSpaceAdmission> => {
      const unavailable: MirrorSpaceAdmission = { outcome: "unavailable" };
      if (controlAttemptRef.current?.kind === "stop") return unavailable;
      if (presentation.consent !== "active") return unavailable;
      if (!isControlRevision(presentation.revision)) return unavailable;
      if (!isControlTargetCurrent(presentation, false)) return unavailable;
      const api = getAppShareMirror();
      if (typeof api.selectSpace !== "function") return unavailable;
      try {
        return await api.selectSpace(
          presentation.owner,
          presentation.focus,
          request.ownership,
          request.revision,
          request.space,
        );
      } catch {
        return unavailable;
      }
    },
    [isControlTargetCurrent],
  );

  /**
   * Send one HID key tap with the sticky modifier bits for the exact active
   * grant. The drawn presentation, the command usage, the modifier mask and
   * the stop owner are all re-checked here; this never asks for control.
   */
  const sendControlKey = useCallback(
    async (
      presentation: ControlPresentation,
      usage: number,
      modifiers: MirrorModifierBits = MIRROR_NO_MODIFIERS,
      repeat?: AbortSignal,
    ): Promise<string | null> => {
      if (controlAttemptRef.current?.kind === "stop") return null;
      if (presentation.consent !== "active") return null;
      if (!isControlRevision(presentation.revision)) return null;
      if (!admitsMirrorCommandKey(usage, modifiers)) return null;
      if (!isControlTargetCurrent(presentation, false)) return null;
      try {
        await getAppShareMirror().sendRouteKey?.(
          presentation.owner,
          presentation.focus,
          usage,
          modifiers,
          presentation.revision,
          ...(repeat ? ([repeat] as const) : []),
        );
        return null;
      } catch (value) {
        return repeat?.aborted ? null : toMessage(value);
      }
    },
    [isControlTargetCurrent],
  );

  /**
   * Send committed clipboard text under the exact active grant. The drawn
   * presentation, the text and the stop owner are re-checked here; this never
   * asks the Mac for control.
   */
  const sendControlText = useCallback(
    async (presentation: ControlPresentation, text: string): Promise<string | null> => {
      if (controlAttemptRef.current?.kind === "stop") return null;
      if (presentation.consent !== "active") return null;
      if (!isControlRevision(presentation.revision)) return null;
      if (text.length === 0) return null;
      if (!isControlTargetCurrent(presentation, false)) return null;
      try {
        await getAppShareMirror().sendRouteText?.(
          presentation.owner,
          presentation.focus,
          text,
          presentation.revision,
        );
        return null;
      } catch (value) {
        return toMessage(value);
      }
    },
    [isControlTargetCurrent],
  );

  const renderedFocus = routeFocusRef.current;
  const shownSources = snapshot.sources;
  const controlConsent = shownSources?.screen.controlState;
  const controlRevision = shownSources?.screen.controlRevision;
  const controlPresentation: ControlPresentation | null =
    renderedOwner !== undefined &&
    renderedOwner === attemptRef.current &&
    renderedFocus !== undefined &&
    renderedFocus.trim() !== "" &&
    shownSources !== null &&
    isControlState(controlConsent) &&
    isControlRevision(controlRevision)
      ? {
          owner: renderedOwner,
          focus: renderedFocus,
          gen: genRef.current,
          sources: shownSources,
          consent: controlConsent,
          revision: controlRevision,
          displayId: shownSources.screen.currentDisplayId,
          ownership: shownSources.screen.spacesOwnership,
          shareKey: shareKeyOf(snapshot.share),
        }
      : null;
  // Local ask/stop only counts while it still belongs to the exact
  // presentation on screen; a replaced display, owner or share drops it.
  const localControl =
    controlRequest !== null &&
    controlPresentation !== null &&
    sameControlPresentation(controlRequest.presentation, controlPresentation)
      ? controlRequest.kind
      : null;
  const pictureEligible =
    active &&
    !acting &&
    !disconnecting &&
    !teardownRef.current &&
    shareRef.current === null &&
    renderedOwner !== undefined &&
    renderedOwner === attemptRef.current &&
    renderedFocus !== undefined &&
    renderedFocus.trim() !== "" &&
    // The drawn publication is the one event intake validated; never a
    // snapshot that a retirement already replaced.
    sourcesRef.current === shownSources &&
    snapshot.sources?.unavailable === undefined &&
    snapshot.share?.phase === "sharing" &&
    (snapshot.share.target === "screen"
      ? snapshot.sources?.screen.offered === true && snapshot.sources.screen.displays.length > 0
      : macWindowRef.current !== null &&
        windowChoice.current === macWindowRef.current &&
        controlConsent === "active") &&
    snapshot.share.picture.width > 0 &&
    snapshot.share.picture.height > 0 &&
    (snapshot.share.target === "window" ||
      snapshot.sources?.screen.currentDisplayId === undefined ||
      snapshot.share.displayId === undefined ||
      snapshot.sources?.screen.currentDisplayId === snapshot.share.displayId) &&
    snapshot.connection?.phase === "connected" &&
    isConnectionActionable(snapshot.connection, macId) &&
    getOptionalAppShareMirrorView() !== null;
  const viewerEligible = pictureEligible && isRouteControlAvailable();
  const controlEligible = viewerEligible && controlPresentation !== null;
  const sourceHold = shownSources?.screen.controlHold;
  const controlHold =
    viewerEligible &&
    controlPresentation === null &&
    snapshot.share?.phase === "sharing" &&
    snapshot.share.target === "screen" &&
    (sourceHold === "taken" || sourceHold === "stopped")
      ? sourceHold
      : null;
  const controlPhase: MirrorControlPhase = !controlEligible
    ? "unavailable"
    : localControl === "stop"
      ? "stopping"
      : controlConsent === "active"
        ? "active"
        : controlConsent === "pending"
          ? "pending"
          : localControl === "request"
            ? "requesting"
            : controlConsent === "available"
              ? "available"
              : "unavailable";

  // A focus event runs outside React: it reads the presentation drawn now and
  // the latest setting, never a stale render's.
  const controlPresentationRef = useRef<ControlPresentation | null>(null);
  const keyboardAutomaticallyRef = useRef(keyboardAutomatically);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the event handlers outlive this render
  useLayoutEffect(() => {
    controlPresentationRef.current = controlPresentation;
    keyboardAutomaticallyRef.current = keyboardAutomatically;
  }, [controlPresentation, keyboardAutomatically]);

  /**
   * The Mac's own text focus. It opens the keyboard only through the exact
   * active grant drawn now, remembers that it did, and closes only what it
   * opened: a keyboard the person opened stays theirs. An older Mac never
   * sends the event, so nothing changes there.
   */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a native focus event is an external system
  useEffect(() => {
    let live = true;
    const subscription = getAppShareMirror().addListener("onTextInputFocus", (focus) => {
      if (!live || !mayAct()) return;
      const presentation = controlPresentationRef.current;
      if (!focus.editable) {
        const auto = autoKeyboardRef.current;
        if (auto === null) return;
        commitAutoKeyboard(null);
        if (presentation !== null && auto.key === presentationKeyOf(presentation)) {
          void setControlKeyboard(presentation, false);
        } else {
          void dismissKeyboard(presentation?.owner ?? null);
        }
        return;
      }
      if (!keyboardAutomaticallyRef.current) return;
      if (presentation === null || presentation.consent !== "active") return;
      // A keyboard already up (the person's, or one the Mac's older focus
      // hint opened) is not this episode's to remember.
      if (sourcesRef.current?.screen.controlKeyboard === true) return;
      if (keyboardInFlightRef.current !== null) return;
      const key = presentationKeyOf(presentation);
      commitAutoKeyboard({ key, frame: focus.frame });
      void setControlKeyboard(presentation, true).then((message) => {
        // A refused show owns no episode: the next blur has nothing to close.
        if (message !== null && autoKeyboardRef.current?.key === key) commitAutoKeyboard(null);
      });
    });
    return () => {
      live = false;
      subscription.remove();
    };
  }, [commitAutoKeyboard, dismissKeyboard, mayAct, setControlKeyboard]);

  const inputModeFence: MirrorInputModeFence | null =
    controlPresentation === null
      ? null
      : {
          owner: controlPresentation.owner,
          focus: controlPresentation.focus,
          revision: controlPresentation.revision,
          generation: controlPresentation.gen,
        };
  const nativeInputMode = isMirrorInputModeAvailable();
  const inputMode = inputModeView({
    state: inputModeState,
    fence: inputModeFence,
    native: nativeInputMode,
    // Touchpad needs an armed full-display grant; a window share is single-window.
    granted:
      controlPhase === "active" &&
      snapshot.share?.phase === "sharing" &&
      snapshot.share.target === "screen",
  });

  const viewerGeneration = genRef.current;
  const prefersTrackpad =
    trackpadViewer !== null &&
    trackpadViewer.owner === renderedOwner &&
    trackpadViewer.focus === renderedFocus &&
    trackpadViewer.gen === viewerGeneration;
  const localInputMode: MirrorControlSnapshot["inputMode"] =
    viewerEligible &&
    snapshot.share.target === "screen" &&
    controlPhase !== "active" &&
    controlPhase !== "stopping" &&
    nativeInputMode
      ? {
          mode: prefersTrackpad ? "touchpad" : "directTouch",
          pending: false,
          canSelect: true,
          select: async (mode) => {
            if (
              !mayAct() ||
              teardownRef.current ||
              shareRef.current !== null ||
              viewerGeneration !== genRef.current ||
              renderedOwner !== attemptRef.current ||
              renderedFocus !== routeFocusRef.current ||
              sourcesRef.current !== shownSources ||
              shareStateRef.current !== snapshot.share
            )
              return null;
            setTrackpadViewer(
              mode === "touchpad"
                ? { owner: renderedOwner, focus: renderedFocus, gen: viewerGeneration }
                : null,
            );
            return null;
          },
        }
      : null;

  // Sync the viewer preference only through the exact active native grant.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- syncs the viewer preference with the native control grant
  useEffect(() => {
    if (
      !prefersTrackpad ||
      !inputMode?.canSelect ||
      inputMode.mode === "touchpad" ||
      !controlPresentation
    )
      return;
    void selectControlInputMode(controlPresentation, "touchpad").then((message) => {
      if (message !== null && isControlTargetCurrent(controlPresentation, false)) {
        setDirectError(message);
      }
    });
  }, [
    prefersTrackpad,
    inputMode,
    controlPresentation,
    selectControlInputMode,
    isControlTargetCurrent,
  ]);

  const keyRow = mirrorKeyRowState({
    consent: controlConsent,
    // A window share is single-window: the key row (like Touchpad) belongs to
    // a whole-display grant only, even when native reports control active.
    screenShare: snapshot.share?.phase === "sharing" && snapshot.share.target === "screen",
    nativePath: isMirrorKeyRowAvailable(),
    acting,
    disconnecting,
    controlStopping: controlAttemptRef.current?.kind === "stop",
  });

  const setMirrorAudio = async (
    feature: MirrorAudioFeature,
    enabled: boolean,
  ): Promise<string | null> => {
    const audio = shownSources?.screen.mirrorAudio;
    // The session button's arm and disarm drive the one microphone direction;
    // the overflow toggles keep naming their own published feature.
    const direction = feature === "sound" ? "sound" : "mic";
    if (
      !pictureEligible ||
      snapshot.share.target !== "screen" ||
      !audio ||
      typeof enabled !== "boolean" ||
      audio[direction] === "unavailable" ||
      (audio[direction] === "pending" && enabled)
    )
      return null;
    const current = () => {
      const live = sourcesRef.current?.screen.mirrorAudio;
      const connection = connectionRef.current;
      return (
        mayAct() &&
        !teardownRef.current &&
        shareRef.current === null &&
        viewerGeneration === genRef.current &&
        renderedOwner === attemptRef.current &&
        renderedFocus === routeFocusRef.current &&
        connection?.phase === "connected" &&
        ownerOf(connection) === renderedOwner &&
        isConnectionActionable(connection, macId) &&
        shareKeyOf(shareStateRef.current) === shareKeyOf(snapshot.share) &&
        live?.revision === audio.revision &&
        live[direction] === audio[direction]
      );
    };
    if (!current()) return null;
    const op = ++audioOps.current[direction];
    try {
      await getAppShareMirror().setMirrorAudio(
        renderedOwner,
        renderedFocus,
        audio.revision,
        feature,
        enabled,
      );
      return null;
    } catch (value) {
      return op === audioOps.current[direction] && current() ? toMessage(value) : null;
    }
  };

  const setOnlyDisplay = async (enabled: boolean): Promise<string | null> => {
    const presentation = controlPresentation;
    if (
      controlPhase !== "active" ||
      presentation?.consent !== "active" ||
      presentation.displayId !== virtualDisplayId ||
      typeof presentation.sources.screen.onlyDisplay !== "boolean" ||
      typeof enabled !== "boolean"
    )
      return null;
    const current = () =>
      controlAttemptRef.current?.kind !== "stop" &&
      sourcesRef.current === presentation.sources &&
      isControlTargetCurrent(presentation, false);
    if (!current()) return null;
    const op = ++onlyDisplayOpRef.current;
    try {
      await getAppShareMirror().setOnlyDisplay(
        presentation.owner,
        presentation.focus,
        presentation.revision,
        enabled,
      );
      return null;
    } catch (value) {
      return op === onlyDisplayOpRef.current && current() ? toMessage(value) : null;
    }
  };

  const selectDisplay = async (
    displayId: string | undefined,
    label: string | undefined,
    isOpeningLive: () => boolean,
  ) => {
    const token = captureToken();
    if (!isOpeningLive() || !isActionCurrent(token) || shareRef.current || teardownRef.current) {
      return null;
    }
    if (controlPhase === "active" && controlPresentation) {
      if (
        snapshot.share?.phase !== "sharing" ||
        snapshot.share.target !== "screen" ||
        !isControlTargetCurrent(controlPresentation, false) ||
        controlAttemptRef.current?.id !== controlRequest?.id
      )
        return null;
      const error = await stopControl(controlPresentation, controlRequest?.id);
      if (error && isActionCurrent(token)) setDirectError(error);
      if (
        error ||
        !isActionCurrent(token) ||
        !isOpeningLive() ||
        routeFocusRef.current !== controlPresentation.focus ||
        shareKeyOf(shareStateRef.current) !== controlPresentation.shareKey
      )
        return null;
    } else if (controlPhase !== "available" && controlPhase !== "unavailable") {
      return null;
    }
    if (
      displayId !== undefined &&
      !sourcesRef.current?.screen.displays.some((display) => display.id === displayId)
    )
      return null;
    return shareRoute({ target: "screen", displayId }, label);
  };

  /**
   * Take control from another device. Only a person's act calls this: a touch,
   * a key or a Mirror opened by hand. The Mac answers with its ordinary offer,
   * which the automatic ask below takes; a refusal leaves the hold on screen.
   */
  const takeControl = useCallback(async (): Promise<void> => {
    if (controlHold !== "taken" || renderedOwner === undefined || !renderedFocus) return;
    if (!mayAct() || teardownRef.current || shareRef.current !== null) return;
    if (attemptRef.current !== renderedOwner || routeFocusRef.current !== renderedFocus) return;
    if (sourcesRef.current?.screen.controlHold !== "taken") return;
    const now = Date.now();
    if (now - lastClaimRef.current < CONTROL_HOLD_MS) return;
    lastClaimRef.current = now;
    // The offer this earns is the person's, not a retry of an older ask.
    const auto = autoControlRef.current;
    if (auto.timer !== null) clearTimeout(auto.timer);
    autoControlRef.current = { ...auto, target: null, timer: null };
    try {
      await getAppShareMirror().takeRouteControl(renderedOwner, renderedFocus);
    } catch {
      // The list moved first. The next touch answers the new one at once.
      lastClaimRef.current = -CONTROL_HOLD_MS;
    }
  }, [controlHold, mayAct, renderedFocus, renderedOwner]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a hold is named only after it has stood for a second
  useEffect(() => {
    if (controlHold === null) {
      setNamedHold(null);
      return;
    }
    const timer = setTimeout(() => setNamedHold(controlHold), CONTROL_HOLD_MS);
    return () => clearTimeout(timer);
  }, [controlHold]);

  // Spend one explicit open or switch on its first delivered display. A later
  // offer after a host Stop must never ask again on its own.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- synchronize the one-shot display start with native frame readiness
  useEffect(() => {
    const start = displayStart.current;
    if (
      !start ||
      snapshot.share?.phase !== "sharing" ||
      snapshot.share.target !== "screen" ||
      !isActionCurrent(start.token) ||
      (start.displayId !== undefined &&
        start.displayId !== (snapshot.sources?.screen.currentDisplayId ?? snapshot.share.displayId))
    )
      return;
    // Opening a Mirror by hand counts as touching it.
    // It is spent on the first answer, so a later takeover never claims by itself.
    if (controlHold !== null && start.focus === renderedFocus) {
      displayStart.current = null;
      void takeControl();
      return;
    }
    if (!controlEligible || !controlPresentation || start.focus !== controlPresentation.focus)
      return;
    displayStart.current = null;
    if (controlPhase !== "available") return;
    void requestControl(controlPresentation).then((message) => {
      if (
        message &&
        isActionCurrent(start.token) &&
        routeFocusRef.current === start.focus &&
        sourcesRef.current?.screen.controlRevision === controlPresentation.revision
      ) {
        setDirectError(message);
      }
    });
  }, [
    controlEligible,
    controlHold,
    controlPresentation,
    controlPhase,
    renderedFocus,
    snapshot.share,
    snapshot.sources,
    isActionCurrent,
    requestControl,
    takeControl,
  ]);

  // A paired client controls by default: every `available` offer on this live
  // full-display share asks by itself, once per revision, with a bounded
  // retry. An explicit display start still owns its first ask and its error.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the ask follows the Mac's consent publication, which only an effect can observe
  useEffect(() => {
    const auto = autoControlRef.current;
    const cancel = () => {
      if (auto.timer === null) return;
      clearTimeout(auto.timer);
      auto.timer = null;
    };
    // Leaving the app ends the episode: coming back starts a fresh one instead
    // of resuming an exhausted retry budget.
    if (!active || !foreground) {
      cancel();
      auto.target = null;
      auto.revision = null;
      auto.consent = null;
      auto.delivered = false;
      auto.step = 0;
      auto.asks = 0;
      auto.activeAt = null;
      auto.due = false;
      return;
    }
    if (
      !controlEligible ||
      controlPresentation === null ||
      snapshot.share?.phase !== "sharing" ||
      snapshot.share.target !== "screen" ||
      // An explicit open or switch owns its ask until it reaches its display.
      displayStart.current !== null
    ) {
      cancel();
      return;
    }
    const target = controlPresentation;
    if (
      auto.target === null ||
      auto.target.owner !== target.owner ||
      auto.target.focus !== target.focus ||
      auto.target.displayId !== target.displayId ||
      // A reconnect is a new link: its retry budget is its own.
      auto.target.gen !== target.gen
    ) {
      cancel();
      auto.target = {
        owner: target.owner,
        focus: target.focus,
        displayId: target.displayId,
        gen: target.gen,
      };
      auto.revision = null;
      auto.consent = null;
      auto.delivered = false;
      auto.step = 0;
      auto.asks = 0;
      auto.activeAt = null;
      auto.due = false;
    }
    if (controlPhase === "active") {
      cancel();
      if (auto.revision !== target.revision) auto.asks = 0;
      if (auto.activeAt === null || auto.revision !== target.revision) auto.activeAt = Date.now();
      auto.revision = target.revision;
      auto.consent = "active";
      auto.delivered = true;
      return;
    }
    if (controlPhase === "stopping") {
      cancel();
      return;
    }
    const attempt = controlAttemptRef.current;
    if (attempt !== null) {
      cancel();
      // An ask or stop already owns this revision: its outcome decides the
      // next offer, so a second ask never stacks on it.
      if (attempt.presentation.revision === target.revision) {
        auto.revision = target.revision;
        auto.consent = target.consent;
        auto.delivered = true;
      }
      return;
    }
    if (controlPhase !== "available") {
      cancel();
      return;
    }
    const sameOffer = auto.revision === target.revision && auto.consent === target.consent;
    if (sameOffer && auto.timer !== null) return;
    cancel();
    // A new revision, or control coming back after a grant, is a new episode:
    // its retry budget starts over. A pending ask returning to `available` is
    // still the same episode, so a failing ask stays bounded.
    if (
      auto.revision !== target.revision ||
      (target.consent === "available" && auto.consent === "active")
    )
      auto.asks = 0;
    if (!sameOffer || !auto.due) {
      // An ask that never became a grant, one that failed on its way out and
      // left the same offer standing, or a grant lost within a second moves
      // the retry on: 1 s, 2 s, then 5 s. A grant held longer resets it.
      if (auto.revision !== null && auto.delivered) {
        auto.step =
          auto.activeAt === null || Date.now() - auto.activeAt < 1_000
            ? Math.min(auto.step + 1, 3)
            : 0;
      }
      auto.activeAt = null;
      auto.revision = target.revision;
      auto.consent = target.consent;
      auto.delivered = false;
      auto.due = false;
      // The ladder is bounded per episode: after the last ask, wait for the
      // Mac or the person to change something instead of asking for ever.
      if (auto.asks >= AUTO_CONTROL_ASKS) return;
      const delay = [0, 1_000, 2_000, 5_000][auto.step] ?? 5_000;
      if (delay > 0) {
        // The wait ends in a render, so the ask always names the offer, route
        // and display on screen then, never the ones it was scheduled with.
        auto.timer = setTimeout(() => {
          auto.timer = null;
          auto.due = true;
          setAutoControlTick((tick) => tick + 1);
        }, delay);
        return;
      }
    }
    auto.due = false;
    auto.delivered = true;
    auto.asks += 1;
    // A failed automatic ask stays quiet: only an explicit open or switch
    // reports its error.
    void requestControl(target);
  }, [
    active,
    foreground,
    controlEligible,
    controlPresentation,
    controlPhase,
    snapshot.share,
    autoControlTick,
    requestControl,
  ]);

  // A scheduled ask never outlives the route that scheduled it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- holds the scheduled native ask until this route unmounts
  useEffect(() => {
    const auto = autoControlRef.current;
    return () => {
      if (auto.timer === null) return;
      clearTimeout(auto.timer);
      auto.timer = null;
    };
  }, []);

  // A pending Full Screen return dies with the hook: the next session starts
  // with no memory of the old display.
  useEffect(
    () => () => {
      returnToScreenRef.current = null;
      restoreScreenRef.current = null;
    },
    [],
  );

  // The Mac's Sources consent is the single authority. Leaving `active` for
  // any reason (owner, focus, display, revoke or background) drops the local
  // keyboard intent and fences any settlement still in flight; the native
  // side owns the actual keyboard.
  const sources = snapshot.sources ?? emptySources;
  return {
    ...snapshot,
    // The publication the session actually holds, null when it holds none
    // (pre-offer getters, a reconnect that cleared it). Status copy may name
    // a reason only from this — never from the substituted emptySources.
    sourcePublication: snapshot.sources,
    error:
      snapshot.error ??
      startLine ??
      (homeFailure ? describeMirrorError(homeFailure) : null) ??
      (snapshot.connection?.phase === "connected" && !snapshot.displaced ? directError : null),
    sources,
    acting,
    shownScreen,
    canRequestWindow,
    cancelWindow,
    shareFullScreen,
    restartWindow: () => void restartWindow(),
    restarting: windowRestart?.phase === "running",
    windowRestart,
    windowDeadEnd:
      windowFailure !== null ||
      (snapshot.connection?.phase === "closed" && snapshot.connection.reason === "windowClosed") ||
      (snapshot.share?.phase === "ended" && snapshot.share.reason === "windowClosed"),
    pendingOffer,
    chooseWindow,
    choosing,
    /**
     * The chosen window still without a picture: its app, the wait's age and
     * the Mac's reason when it sends one. The stage's status model reads it.
     */
    windowWait:
      windowWait === null
        ? null
        : ({
            app: windowWait.app,
            ageMs: windowWaitAge,
            // The Mac's own reason for a suspended picture, when it sent one.
            reason: sources.window.wait ?? null,
          } satisfies MirrorWindowWait),
    /** Re-requests the window this wait was for. */
    retryWindow: () => {
      windowAttachRef.current = true;
      void restartWindow();
    },
    /** Reopens the list to pick another window. */
    chooseAnotherWindow: () => {
      windowAttachRef.current = false;
      void restartWindow();
    },
    /** The returning press is still looking for its window in the fresh offer. */
    windowResuming: windowResume === "pending",
    /** Said over the chooser when the remembered window is no longer offered. */
    windowResumeNote,
    switchingTo: shownScreen ? switchingTo : null,
    openingTo,
    isCurrentShareResult,
    disconnecting,
    leaving,
    reload,
    captureToken,
    getWindowEpoch,
    shareRoute,
    selectDisplay,
    setOnlyDisplay,
    setMirrorAudio,
    stopAndDisconnect,
    generation: genRef.current,
    control: {
      presentationKey: JSON.stringify([
        renderedOwner,
        renderedFocus,
        genRef.current,
        controlRevision,
      ]),
      phase: controlPhase,
      hold: controlHold !== null && namedHold === controlHold ? controlHold : null,
      take: takeControl,
      keyboardVisible: controlPhase === "active" && shownSources?.screen.controlKeyboard === true,
      canToggleKeyboard: controlPhase === "active" && !keyboardBusy,
      // True while the keyboard up is the one the Mac's text focus opened.
      keyboardAutoOpened: autoKeyboard !== null,
      /** The caret frame the Mac reported for that focus, in shared-content points. */
      caretFrame: autoKeyboard?.frame ?? null,
      // The stage names the intent from the same drawn visibility the label
      // shows; a host publication arriving later cannot invert the press.
      // A stale Hide must still name the owner drawn when it was requested.
      setKeyboard: (visible) => {
        // A person's toggle owns the keyboard: a later host blur may not close it.
        commitAutoKeyboard(null);
        return visible
          ? controlPresentation === null
            ? Promise.resolve(describeMirrorError("keyboardUnavailable"))
            : setControlKeyboard(controlPresentation, true)
          : controlPresentation !== null
            ? setControlKeyboard(controlPresentation, false)
            : dismissKeyboard(
                renderedOwner ??
                  (snapshot.connection?.phase === "closed"
                    ? snapshot.connection.endedOwner
                    : null) ??
                  null,
              );
      },
      inputMode:
        inputMode === null || controlPresentation === null
          ? localInputMode
          : {
              mode: inputMode.mode,
              pending: inputMode.pending,
              canSelect: inputMode.canSelect,
              select: (mode) => selectControlInputMode(controlPresentation, mode),
            },
      keys:
        keyRow === null || controlPresentation === null
          ? null
          : {
              disabled: keyRow.disabled,
              send: (usage: number, modifiers?: MirrorModifierBits, repeat?: AbortSignal) =>
                sendControlKey(controlPresentation, usage, modifiers, repeat),
            },
      pasteText:
        keyRow === null || controlPresentation === null || !isMirrorTextSenderAvailable()
          ? null
          : (text) => sendControlText(controlPresentation, text),
      spaces:
        controlPresentation === null
          ? null
          : { select: (request) => selectControlSpace(controlPresentation, request) },
    } satisfies MirrorControlSnapshot,
    quality: {
      settings: snapshot.hostSettings,
      busy: qualityBusy,
      note: qualityNote,
      fields: isHostQualityFieldAvailable(),
      change: (bitrate) => changeQuality("bitrate", bitrate),
      changeField: changeQuality,
    } satisfies MirrorQualitySnapshot,
  };
}
