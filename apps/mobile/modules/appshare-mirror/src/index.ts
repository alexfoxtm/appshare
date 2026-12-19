/**
 * `AppShareMirror`: functions and events for Macs, the connection and what is shared
 * (§4.1–§4.3); `<AppShareMirrorView>` draws the picture and takes touches (§4.4). One
 * connection and one mirror view at a time, sizes in layout units. Async calls return a
 * Promise (a rejection carries a `MirrorError`); every event has a matching `get…()`.
 */

import { createElement, useImperativeHandle, useMemo, useRef } from "react";
import type { ComponentType, Ref, RefObject } from "react";
import type { NativeSyntheticEvent, ViewProps } from "react-native";
import { requireNativeView, requireOptionalNativeModule } from "expo";

import type {
  ConnectionState,
  HostSettings,
  InstalledApp,
  InstalledAppOpenResult,
  MirrorError,
  QualityChange,
  QualityField,
  ShareState,
  Size,
  Sources,
  StartAt,
  TextInputFocus,
  Viewport,
  WindowArtwork,
} from "./types.ts";

export type {
  CloseReason,
  ConnectionState,
  ControlState,
  Display,
  HostSettings,
  InstalledApp,
  InstalledAppOpenResult,
  MacId,
  MirrorAudio,
  MirrorError,
  Point,
  QualityChange,
  QualityField,
  Rect,
  ShareState,
  Size,
  Sources,
  Spaces,
  StartAt,
  TextInputFocus,
  Viewport,
  WindowArtwork,
  WindowArtworkKind,
  WindowChoice,
  WindowOffer,
} from "./types.ts";
export { windowArtworkUri, windowStillUri } from "./windowArtwork.ts";

export type ShareTarget = "screen" | "window";
export type MirrorAudioFeature = "sound" | "mic" | "microphone.arm" | "microphone.disarm";

/** One Spaces switch's answer: sent is dispatch only; a switch is a later host offer. */
export type MirrorSpaceSelectOutcome = "sent" | "stale" | "unavailable";

/**
 * How touches become Mac input. Direct Touch maps the finger itself and is
 * the default; Touchpad moves a cursor with relative finger travel.
 */
export type MirrorInputMode = "directTouch" | "touchpad";

/**
 * The effective mode after native gating: `mode` is what the view will do,
 * `requested` echoes the ask, and Touchpad is in `available` only with an
 * armed full-display control grant.
 */
export type MirrorInputModeSnapshot = {
  mode: MirrorInputMode;
  requested: MirrorInputMode;
  available: MirrorInputMode[];
};

export type MirrorStreamPreferences = {
  maxFrameRate: number;
  maxStreamLongEdge: number;
};

export type RouteShareSelection =
  | { target: "macWindow" }
  | ({ target: "screen"; displayId?: string } & MirrorStreamPreferences)
  | { target: "windowId"; windowId: number }
  | { target: "windowChoice"; offerId: string; choiceId: string };

export type MirrorNativeEvents = {
  onConnectionStateChanged: (event: NativeSyntheticEvent<ConnectionState>) => void;
  onSourcesChanged: (event: NativeSyntheticEvent<Sources>) => void;
  onShareStateChanged: (event: NativeSyntheticEvent<ShareState>) => void;
  onHostSettingsChanged: (event: NativeSyntheticEvent<HostSettings>) => void;
  /**
   * The native slow-link verdict changed. An older native build never emits
   * it, so its listener stays silent and nothing is shown.
   */
  onSlowLinkChanged: (event: NativeSyntheticEvent<{ slow: boolean }>) => void;
  /**
   * Android only: the Activity stopped, which is the real leave. A pause
   * (split screen, pop-up view, the shade) keeps the window visible and never
   * sends this. iOS ends on the `background` app state instead.
   */
  onActivityStopped: (event: NativeSyntheticEvent<Record<string, never>>) => void;
  /**
   * One app icon arrived for a window choice. An older Mac or native build
   * never emits it: nothing waits and no row changes.
   */
  onWindowArtwork: (event: NativeSyntheticEvent<WindowArtwork>) => void;
  /**
   * The Mac's focused element became editable text, or left it, with the
   * caret's frame in shared-content points when it has one. An older Mac or
   * native build never emits it: the listener stays silent and nothing changes.
   */
  onTextInputFocus: (event: NativeSyntheticEvent<TextInputFocus>) => void;
};

export type MirrorStartOutcome =
  | "emptyOffer"
  | "offerTimeout"
  | "screenLocked"
  | "homeRouteUnavailable"
  | "homeProtocolMismatch";

type HomeFailureReader = (
  macId: string,
  attempt: string,
) => "homeIdentityUnavailable" | "homePinMismatch" | "homeRouteAmbiguous" | null;

export type AppShareMirrorModule = {
  /**
   * Read-only configuration check for the Home Mirror entry. True only on a
   * build where the native Home binding installed (its flag is on and the
   * platform supports it); absent where the platform has no Home Mirror.
   */
  isHomeMirrorAvailable?: () => Promise<boolean>;
  connect: (macId: string) => Promise<{ macId: string; macName: string }>;
  disconnect: () => Promise<void>;
  prepareRoute: (macId: string) => Promise<string>;
  prepareHomeRoute: (macId: string, revision: string) => Promise<string>;
  connectRoute: (
    macId: string,
    attempt: string,
    macName?: string,
  ) => Promise<{ macId: string; macName: string }>;
  currentHomeRouteFailure?: HomeFailureReader | undefined;
  currentMirrorStartOutcome?:
    | ((macId: string, attempt: string) => MirrorStartOutcome | null)
    | undefined;
  releaseRoute: (attempt: string) => Promise<void>;
  beginRouteFocus: (macId: string) => string | undefined;
  endRouteFocus: (focus: string) => void;
  shareRoute: (owner: string, focus: string, selection: RouteShareSelection) => Promise<void>;
  stopSharingRoute: (owner: string) => Promise<void>;
  disconnectRoute: (owner: string) => Promise<void>;
  /**
   * Ask the Mac for mouse and keyboard control. The Mac's own prompt decides, and a resolved
   * promise only means the ask was delivered; `Sources.screen.controlState` is authoritative.
   * The trailing revision is the local presentation identity native validates against its
   * serial context before admitting the ask.
   */
  requestRouteControl: (owner: string, focus: string, revision: string) => Promise<void>;
  /**
   * The person used this device while `Sources.screen.controlHold` is "taken".
   * One-shot: it answers the list on screen once and grants nothing. The Mac
   * then publishes an ordinary offer, or the hold again.
   */
  takeRouteControl: (owner: string, focus: string) => Promise<void>;
  /**
   * Withdraw a pending ask or stop an active grant for this exact owner,
   * focus and ask revision. Blocks further input on the native side before it
   * returns; a stale revision is rejected instead of stopping a successor.
   */
  stopRouteControl: (owner: string, focus: string, revision: string) => Promise<void>;
  setOnlyDisplay: (
    owner: string,
    focusID: string,
    revision: string,
    enabled: boolean,
  ) => Promise<void>;
  setMirrorAudio: (
    owner: string,
    focusId: string,
    revision: string,
    feature: MirrorAudioFeature,
    enabled: boolean,
  ) => Promise<void>;
  /** Show or hide the native keyboard while the exact grant is active. */
  setRouteKeyboard: (
    owner: string,
    focus: string,
    visible: boolean,
    revision: string,
  ) => Promise<void>;
  /**
   * Hide the phone's own keyboard. Local: it needs no Mac control and sends
   * no input to the Mac. Absent from native builds without the local path.
   */
  dismissKeyboard?: (owner: string | null) => Promise<void>;
  /**
   * Send one HID key tap (down then up) on the exact active grant, with the
   * sticky modifier bits the key event carries. The usage is one of the
   * command strip's fixed set; the Mac translates it. Never asks for control.
   * Absent from native builds without the key row.
   */
  sendRouteKey?: (
    owner: string,
    focus: string,
    hidUsage: number,
    modifiers: number,
    revision: string,
    repeat?: AbortSignal,
  ) => Promise<void>;
  /**
   * Send committed clipboard text (a paste) on the exact active grant. The
   * native side paces it like the keyboard's committed text and rechecks the
   * lease at every write; it never asks the Mac for control. Absent from
   * native builds without the text path.
   */
  sendRouteText?: (owner: string, focus: string, text: string, revision: string) => Promise<void>;
  /**
   * Select the input mode for this exact owner, focus and revision. Never
   * grants control: the resolved snapshot says what is effective. Absent
   * from native builds without the capability.
   */
  setRouteInputMode?: (
    owner: string,
    focus: string,
    mode: MirrorInputMode,
    revision: string,
  ) => Promise<MirrorInputModeSnapshot>;
  /**
   * Select one desktop of the shown display under the exact ownership and
   * offer revision the row displayed. Native rechecks the live whole-display
   * grant and admits one switch at a time: no queue, no retry. Absent from
   * native builds without Spaces.
   */
  selectSpace?: (
    owner: string,
    focus: string,
    ownership: string,
    revision: string,
    space: string,
  ) => Promise<{ readonly outcome: MirrorSpaceSelectOutcome }>;
  getConnectionState: () => Promise<ConnectionState>;
  getSources: () => Promise<Sources>;
  /**
   * The icons kept for the live choices list, so a screen that mounts late
   * never waits for the event. Absent on a native build before it.
   */
  getWindowArtwork?: () => Promise<WindowArtwork[]>;
  /**
   * Ask the Mac for one drawn row's window still. The native side re-checks
   * the live offer and sends at most one kind 202 per row; a doubt anywhere
   * resolves without sending. Absent on a native build before it: the facade
   * resolves then, and the row keeps its icon.
   */
  requestWindowStill?: (opts: { offerId: string; choiceId: string }) => Promise<void>;
  /**
   * Ask the Mac for this exact offer's installed catalog, with no window in it.
   * The Mac answers with its own opaque ids only: no bundle id, path, pid or
   * window number ever crosses this call. Absent on a native build before it:
   * the facade resolves an empty list then.
   */
  requestInstalledApps?: (opts: { offerId: string }) => Promise<InstalledApp[]>;
  /**
   * Ask the Mac to open one installed app named by its opaque per-offer id.
   * It opens without activating, streaming or switching desktops, and answers
   * with one short result. Absent on a native build before it: the facade
   * resolves couldNotOpen then.
   */
  openInstalledApp?: (opts: {
    offerId: string;
    choiceId: string;
  }) => Promise<InstalledAppOpenResult>;
  /**
   * The native slow-link verdict for the live share. Absent on a native build
   * before it; the facade resolves false then.
   */
  getSlowLink?: () => Promise<boolean>;
  /**
   * Whether this device can freeze the picture for text selection: iOS with
   * VisionKit's analyzer, or Android with ML Kit's recognizer. Absent on
   * older native builds.
   */
  isTextSelectionSupported?: () => boolean;
  /**
   * Freeze the picture now shown for text selection. Resolves false when
   * there is nothing to freeze; the frame never crosses to JavaScript.
   */
  beginTextSelection?: () => Promise<boolean>;
  shareScreen: (
    opts?: { displayId?: string; control?: boolean } & Partial<MirrorStreamPreferences>,
  ) => Promise<void>;
  shareWindowChoice: (opts: { offerId: string; choiceId: string }) => Promise<void>;
  shareWindowId: (opts: { windowId: number }) => Promise<void>;
  stopSharing: () => Promise<void>;
  getShareState: () => Promise<ShareState>;
  /**
   * The Mac's settings for this connection (quality, frame rate ceiling and
   * the running stream), or `{ supported: false }` before it sends one.
   * Absent on a native build without host settings.
   */
  getHostSettings?: () => Promise<HostSettings>;
  /**
   * Set this connection's quality to one preset, or return to Auto with
   * null. Resolves with the Mac's readback; `applied` is false when it kept
   * another value. Absent on a native build without host settings.
   */
  changeQuality?: (bitrate: number | null) => Promise<QualityChange>;
  /**
   * Set one stream field (frame rate limit, bitrate or capture scale) to one
   * of the Mac's choices, or return that field to Auto with null. Resolves
   * with the Mac's readback. Absent on a native build before it.
   */
  changeQualityField?: (field: QualityField, value: number | null) => Promise<QualityChange>;
  addListener: <E extends keyof MirrorNativeEvents>(
    eventName: E,
    listener: (event: Parameters<MirrorNativeEvents[E]>[0]["nativeEvent"]) => void,
  ) => { remove: () => void };
};

type NativeMirror = AppShareMirrorModule & {
  beginKeyRepeat?: () => string;
  endKeyRepeat?: (id: string) => void;
};
let cachedNativeModule: NativeMirror | null | undefined;

/**
 * The Expo module, resolved at most once. Null when this build did not link
 * it, so importing this file never throws and every call stays inert.
 */
function optionalNativeModule(): NativeMirror | null {
  if (cachedNativeModule === undefined) {
    cachedNativeModule = requireOptionalNativeModule<NativeMirror>("AppShareMirror") ?? null;
  }
  return cachedNativeModule;
}

/**
 * Run one native method. A missing module or method rejects with the same
 * normalized `{ code, message }` shape as a native failure instead of
 * throwing a TypeError.
 */
function invoke<T>(name: keyof AppShareMirrorModule, args: unknown[] = []): Promise<T> {
  const native = optionalNativeModule();
  const method = native?.[name];
  if (native === null || typeof method !== "function") {
    return Promise.reject(
      normalizeMirrorError({
        code: "notConnected",
        message: "The mirror module is not available.",
      }),
    );
  }
  return call(() => (method as (...values: unknown[]) => Promise<T>).apply(native, args));
}

// Keep both facade exports lazy. Only a missing native method permits legacy behavior.
function getHomeFailureReader(): HomeFailureReader | undefined {
  try {
    const native = optionalNativeModule();
    if (native?.currentHomeRouteFailure === undefined) return undefined;
    return (macId, attempt) => {
      try {
        const code = native.currentHomeRouteFailure?.(macId, attempt);
        return code === "homeIdentityUnavailable" ||
          code === "homePinMismatch" ||
          code === "homeRouteAmbiguous"
          ? code
          : null;
      } catch {
        return null;
      }
    };
  } catch {
    return () => null;
  }
}

function getStartReader(): AppShareMirrorModule["currentMirrorStartOutcome"] {
  try {
    const native = optionalNativeModule();
    if (typeof native?.currentMirrorStartOutcome !== "function") return undefined;
    return (macId, attempt) => {
      try {
        const code = native.currentMirrorStartOutcome?.(macId, attempt);
        return code === "emptyOffer" ||
          code === "offerTimeout" ||
          code === "screenLocked" ||
          code === "homeRouteUnavailable" ||
          code === "homeProtocolMismatch"
          ? code
          : null;
      } catch {
        return null;
      }
    };
  } catch {
    return undefined;
  }
}

let cachedModuleFacade: AppShareMirrorModule | undefined;

/**
 * The native module with every promise rejection normalized to a bare
 * `{ code, message }` (see `normalizeMirrorError`). Absent module or methods
 * reject the same way; `addListener` is a no-op subscription when absent.
 */
export function getAppShareMirror(): AppShareMirrorModule {
  if (cachedModuleFacade) return cachedModuleFacade;
  cachedModuleFacade = {
    isHomeMirrorAvailable: () => {
      const native = optionalNativeModule();
      if (typeof native?.isHomeMirrorAvailable !== "function") return Promise.resolve(false);
      return call(() => native.isHomeMirrorAvailable!());
    },
    connect: (macId) => invoke("connect", [macId]),
    disconnect: () => invoke("disconnect"),
    prepareRoute: (macId) => invoke("prepareRoute", [macId]),
    prepareHomeRoute: (macId, revision) => invoke("prepareHomeRoute", [macId, revision]),
    connectRoute: (macId, attempt, macName) =>
      invoke("connectRoute", [macId, attempt, macName ?? null]),
    releaseRoute: (attempt) => invoke("releaseRoute", [attempt]),
    beginRouteFocus: (macId) => optionalNativeModule()?.beginRouteFocus?.(macId) ?? undefined,
    endRouteFocus: (focus) => optionalNativeModule()?.endRouteFocus?.(focus),
    shareRoute: (owner, focus, selection) => invoke("shareRoute", [owner, focus, selection]),
    stopSharingRoute: (owner) => invoke("stopSharingRoute", [owner]),
    disconnectRoute: (owner) => invoke("disconnectRoute", [owner]),
    requestRouteControl: (owner, focus, revision) =>
      invoke("requestRouteControl", [owner, focus, revision]),
    takeRouteControl: (owner, focus) => invoke("takeRouteControl", [owner, focus]),
    stopRouteControl: (owner, focus, revision) =>
      invoke("stopRouteControl", [owner, focus, revision]),
    setOnlyDisplay: (owner, focusID, revision, enabled) =>
      invoke("setOnlyDisplay", [owner, focusID, revision, enabled]),
    setMirrorAudio: (owner, focusId, revision, feature, enabled) =>
      invoke("setMirrorAudio", [owner, focusId, revision, feature, enabled]),
    setRouteKeyboard: (owner, focus, visible, revision) =>
      invoke("setRouteKeyboard", [owner, focus, visible, revision]),
    dismissKeyboard: (owner) =>
      typeof optionalNativeModule()?.dismissKeyboard === "function"
        ? invoke("dismissKeyboard", [owner])
        : Promise.resolve(),
    sendRouteKey: async (owner, focus, hidUsage, modifiers, revision, repeat) => {
      const native = optionalNativeModule();
      const args = [owner, focus, hidUsage, modifiers, revision];
      if (!native?.beginKeyRepeat || !native.endKeyRepeat) {
        if (!repeat) await invoke("sendRouteKey", args);
        return;
      }
      if (!repeat) return invoke<void>("sendRouteKey", [...args, ""]);
      if (repeat.aborted) return;
      const id = native.beginKeyRepeat();
      const cancel = () => native.endKeyRepeat?.(id);
      repeat.addEventListener("abort", cancel);
      try {
        await invoke("sendRouteKey", [...args, id]);
      } finally {
        repeat.removeEventListener("abort", cancel);
        cancel();
      }
    },
    sendRouteText: (owner, focus, text, revision) =>
      invoke("sendRouteText", [owner, focus, text, revision]),
    setRouteInputMode: (owner, focus, mode, revision) =>
      invoke("setRouteInputMode", [owner, focus, mode, revision]),
    selectSpace: (owner, focus, ownership, revision, space) =>
      invoke("selectSpace", [owner, focus, ownership, revision, space]),
    getConnectionState: () => invoke("getConnectionState"),
    getSources: () => invoke("getSources"),
    getWindowArtwork: () => {
      const native = optionalNativeModule();
      if (typeof native?.getWindowArtwork !== "function") return Promise.resolve([]);
      return call(() => native.getWindowArtwork!());
    },
    requestWindowStill: (opts) =>
      typeof optionalNativeModule()?.requestWindowStill === "function"
        ? invoke("requestWindowStill", [opts])
        : Promise.resolve(),
    requestInstalledApps: (opts) =>
      typeof optionalNativeModule()?.requestInstalledApps === "function"
        ? invoke("requestInstalledApps", [opts])
        : Promise.resolve([]),
    openInstalledApp: (opts) =>
      typeof optionalNativeModule()?.openInstalledApp === "function"
        ? invoke("openInstalledApp", [opts])
        : Promise.resolve({ outcome: "couldNotOpen" as const }),
    getSlowLink: () => {
      const native = optionalNativeModule();
      if (typeof native?.getSlowLink !== "function") return Promise.resolve(false);
      return call(() => native.getSlowLink!());
    },
    isTextSelectionSupported: () => {
      const native = optionalNativeModule();
      if (typeof native?.isTextSelectionSupported !== "function") return false;
      try {
        return native.isTextSelectionSupported() === true;
      } catch {
        return false;
      }
    },
    beginTextSelection: () => {
      const native = optionalNativeModule();
      if (typeof native?.beginTextSelection !== "function") return Promise.resolve(false);
      return call(() => native.beginTextSelection!());
    },
    shareScreen: (opts) => invoke("shareScreen", [opts]),
    shareWindowChoice: (opts) => invoke("shareWindowChoice", [opts]),
    shareWindowId: (opts) => invoke("shareWindowId", [opts]),
    stopSharing: () => invoke("stopSharing"),
    getShareState: () => invoke("getShareState"),
    getHostSettings: () => {
      const native = optionalNativeModule();
      if (typeof native?.getHostSettings !== "function") {
        return Promise.resolve({ supported: false } as const);
      }
      return call(() => native.getHostSettings!());
    },
    changeQuality: (bitrate) => invoke("changeQuality", [bitrate]),
    changeQualityField: (field, value) => invoke("changeQualityField", [field, value]),
    addListener: <E extends keyof MirrorNativeEvents>(
      eventName: E,
      listener: (event: Parameters<MirrorNativeEvents[E]>[0]["nativeEvent"]) => void,
    ) => {
      const native = optionalNativeModule();
      if (native === null || typeof native.addListener !== "function") {
        return { remove: () => {} };
      }
      return native.addListener(eventName, listener);
    },
  };
  Object.defineProperty(cachedModuleFacade, "currentHomeRouteFailure", {
    get: getHomeFailureReader,
  });
  Object.defineProperty(cachedModuleFacade, "currentMirrorStartOutcome", { get: getStartReader });
  return cachedModuleFacade;
}

/**
 * Whether this build has the native Home Mirror installed. False when the
 * module or the function is absent, so the JS entry stays disabled by
 * default. Saved Macs have an independent read capability.
 */
export async function isHomeMirrorAvailable(): Promise<boolean> {
  try {
    const native = optionalNativeModule();
    const hasRoute = (
      [
        "prepareHomeRoute",
        "connectRoute",
        "releaseRoute",
        "beginRouteFocus",
        "endRouteFocus",
        "shareRoute",
        "stopSharingRoute",
        "disconnectRoute",
      ] as const
    ).every((name) => typeof native?.[name] === "function");
    return hasRoute && (await getAppShareMirror().isHomeMirrorAvailable?.()) === true;
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements the control consent calls. False on an
 * older build: the UI then stays view-only rather than falling back to the
 * legacy automatic-control share. The Mac's own `controlState` offer is a
 * separate, independent gate.
 */
export function isRouteControlAvailable(): boolean {
  try {
    const native = optionalNativeModule();
    return (
      typeof native?.requestRouteControl === "function" &&
      typeof native?.stopRouteControl === "function" &&
      typeof native?.setRouteKeyboard === "function"
    );
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements input-mode selection; false keeps the
 * UI on Direct Touch. The live grant is a separate gate in the snapshot.
 */
export function isMirrorInputModeAvailable(): boolean {
  try {
    return typeof optionalNativeModule()?.setRouteInputMode === "function";
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements the host-settings (quality) calls.
 * False on an older build, so the UI hides the section instead of imitating
 * it; the Mac's own kind 16 is a separate gate.
 */
export function isHostQualityAvailable(): boolean {
  try {
    const native = optionalNativeModule();
    return (
      typeof native?.getHostSettings === "function" && typeof native?.changeQuality === "function"
    );
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements one-row host settings changes
 * (frame rate limit and capture scale). False on an older build, so the
 * Quality section keeps the bitrate rows alone.
 */
export function isHostQualityFieldAvailable(): boolean {
  try {
    const native = optionalNativeModule();
    return (
      typeof native?.getHostSettings === "function" &&
      typeof native?.changeQualityField === "function"
    );
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements the installed-app catalog and its open
 * ask. False on an older build, so the chooser draws no section instead of a
 * header that could not answer.
 */
export function isInstalledAppsAvailable(): boolean {
  try {
    const native = optionalNativeModule();
    return (
      typeof native?.requestInstalledApps === "function" &&
      typeof native?.openInstalledApp === "function"
    );
  } catch {
    return false;
  }
}

/**
 * Whether this native build implements the compact key row's HID taps; false
 * hides the row entirely. The live control grant is a separate gate.
 */
export function isMirrorKeyRowAvailable(): boolean {
  try {
    return typeof optionalNativeModule()?.sendRouteKey === "function";
  } catch {
    return false;
  }
}

/**
 * Whether this native build can send committed text (the key strip's Paste);
 * false leaves Paste out entirely. The live control grant is a separate gate.
 */
export function isMirrorTextSenderAvailable(): boolean {
  try {
    return typeof optionalNativeModule()?.sendRouteText === "function";
  } catch {
    return false;
  }
}

/**
 * Whether Select text can be offered: the native still and its text
 * recognizer are both present (VisionKit on iOS, ML Kit on Android). Older
 * native builds lack the methods, so the menu row is not drawn at all.
 */
export function isMirrorTextSelectionAvailable(): boolean {
  try {
    const native = optionalNativeModule();
    return (
      typeof native?.beginTextSelection === "function" &&
      native.isTextSelectionSupported?.() === true
    );
  } catch {
    return false;
  }
}

/**
 * Freezes the picture on the live Mirror view for text selection. Resolves
 * false when no still could start; the frame stays on the native side.
 */
export function beginMirrorTextSelection(): Promise<boolean> {
  const native = optionalNativeModule();
  if (typeof native?.beginTextSelection !== "function") return Promise.resolve(false);
  return call(() => native.beginTextSelection!()).catch(() => false);
}

/**
 * One file drop's outcome, in the platform's own shape: the iPad's staged send
 * run, or the Galaxy's staged drop token (or its failure).
 */
export type MirrorDropEvent =
  | { owner: number; added: number; refused: number }
  | { readonly token: string }
  | { readonly failed: true };

export type AppShareMirrorViewProps = ViewProps & {
  ref?: Ref<AppShareMirrorViewHandle>;
  /**
   * Where a screen share starts. Default `'fit'`; `'auto'` picks fit or cover from the shapes.
   * A window share always starts at fit; the native side holds that rule.
   * Read once, when a share's first frame is drawn.
   */
  startAt?: StartAt;
  pinchEnabled?: boolean;
  /** Screen shares only. Zero means Auto, absence means preferences are still unknown. */
  maxFrameRate?: number;
  maxStreamLongEdge?: number;
  /**
   * The picture slot at rest, for a "Match this device" request: the virtual
   * display is created in this shape, while the live pane still bounds input.
   * Absent means the native side sizes it from the current pane.
   */
  matchRequestSize?: Size;
  onViewportChange?: (event: NativeSyntheticEvent<Viewport>) => void;
  /** The picture was touched, or a key typed, while another device has control. */
  onTakeControl?: () => void;
  /** One short line the mirror could not show any other way (e.g. a paste too long to send). */
  onNotice?: (event: NativeSyntheticEvent<{ message: string }>) => void;
  /** The Select text still opened or closed: true takes Mac input away. */
  onTextSelectionChange?: (event: NativeSyntheticEvent<{ selecting: boolean }>) => void;
  /**
   * A file drop, in the platform's shape: the iPad's staged send run (`owner`,
   * `added`, `refused`) or the Galaxy's staged token (or `failed`). Dragged
   * text never arrives.
   */
  onDropFiles?: (event: NativeSyntheticEvent<MirrorDropEvent>) => void;
  /** First frame drawn; `nativeEvent: { picture: Size }`. */
  onPictureReady?: (event: NativeSyntheticEvent<{ picture: Size }>) => void;
};

/**
 * Commands on the view's ref, each returning a Promise (§4.4). `fit()`
 * changes this device's drawing only and sends nothing to the Mac. `setZoom`,
 * `zoomBy` and `fill` reject with `noPicture` when no picture is drawn; `fit`
 * and `getViewport` never reject while the view is mounted.
 */
export type AppShareMirrorViewHandle = {
  getViewport: () => Promise<Viewport>;
  fit: (opts?: { animated?: boolean }) => Promise<Viewport>;
  setZoom: (
    zoom: number,
    opts?: { anchor?: { x: number; y: number }; animated?: boolean },
  ) => Promise<Viewport>;
  zoomBy: (
    factor: number,
    opts?: { anchor?: { x: number; y: number }; animated?: boolean },
  ) => Promise<Viewport>;
  /**
   * Fill the pane with the picture at its current cover ratio. The native
   * view resolves that ratio from the committed pane and picture when the
   * command runs, so it can never apply a value a resize has outdated.
   */
  fill: (opts?: { animated?: boolean }) => Promise<Viewport>;
  /**
   * One sample from the Flex control surface's touchpad: surface-local dp,
   * the surface's width dividing both axes. The native function takes `x`
   * and `y` as separate doubles, never one point object.
   */
  trackpadEvent: (
    phase: "begin" | "move" | "end" | "cancel",
    time: number,
    surfaceWidth: number,
    x: number,
    y: number,
  ) => Promise<void>;
};

let nativeMirrorView: ComponentType<AppShareMirrorViewProps> | null | undefined;

/** The native view, or null when this build did not link it. */
function optionalNativeView(): ComponentType<AppShareMirrorViewProps> | null {
  if (nativeMirrorView === undefined) {
    try {
      // Expo can return a wrapper for an unregistered native view.
      const config = globalThis.expo?.getViewConfig?.("AppShareMirror", "Mirror");
      nativeMirrorView =
        config == null
          ? null
          : requireNativeView<AppShareMirrorViewProps>("AppShareMirror", "Mirror");
    } catch {
      nativeMirrorView = null;
    }
  }
  return nativeMirrorView;
}

function fitView(view: AppShareMirrorViewHandle, opts?: { animated?: boolean }) {
  return view.fit(opts);
}

function fillView(view: AppShareMirrorViewHandle, opts?: { animated?: boolean }) {
  return view.fill(opts);
}

/** Run a mounted view's promise, normalizing its rejection (see above). */
function invokeView<T>(
  ref: RefObject<AppShareMirrorViewHandle | null>,
  fn: (view: AppShareMirrorViewHandle) => Promise<T>,
): Promise<T> {
  const view = ref.current;
  if (view == null) {
    return Promise.reject(
      normalizeMirrorError({ code: "timeout", message: "The mirror view is not mounted." }),
    );
  }
  return call(() => fn(view));
}

/**
 * The public mirror view: the native view with the four ref commands
 * exposed normalized (see `normalizeMirrorError`). The imperative ref
 * carries `getViewport`, `fit`, `setZoom` and `zoomBy`; calling them needs
 * no extra wrapper, unlike the bare native view.
 */
function AppShareMirrorViewWithCommands(props: AppShareMirrorViewProps) {
  const { ref, ...rest } = props;
  const innerRef = useRef<AppShareMirrorViewHandle | null>(null);
  useImperativeHandle(
    ref,
    () => ({
      getViewport: () => invokeView(innerRef, (view) => view.getViewport()),
      fit: (opts) => invokeView(innerRef, (view) => fitView(view, opts)),
      setZoom: (zoom, opts) => invokeView(innerRef, (view) => view.setZoom(zoom, opts)),
      zoomBy: (factor, opts) => invokeView(innerRef, (view) => view.zoomBy(factor, opts)),
      fill: (opts) => invokeView(innerRef, (view) => fillView(view, opts)),
      trackpadEvent: (phase, time, surfaceWidth, x, y) =>
        invokeView(innerRef, (view) => view.trackpadEvent(phase, time, surfaceWidth, x, y)),
    }),
    [ref],
  );
  const Native = useMemo(() => optionalNativeView(), []);
  if (Native === null) return null;
  // oxlint-disable-next-line react/refs -- innerRef is handed to the native view as its ref, never read during render
  return createElement(Native, { ...rest, ref: innerRef });
}

let cachedView: ComponentType<AppShareMirrorViewProps> | undefined;

export function getAppShareMirrorView(): ComponentType<AppShareMirrorViewProps> {
  cachedView ??= AppShareMirrorViewWithCommands;
  return cachedView;
}

export function getOptionalAppShareMirrorView(): ComponentType<AppShareMirrorViewProps> | null {
  return optionalNativeView() === null ? null : getAppShareMirrorView();
}

export type ShareWindowOptions = { offerId: string; choiceId: string } | { windowId: number };

/**
 * The documented module value: every call in §4.1–§4.3, the matching
 * getters, and `shareWindow` dispatching both window option shapes. The
 * input-mode call is always present: an older native build rejects it.
 */
export type AppShareMirrorApi = AppShareMirrorModule & {
  shareWindow: (opts: ShareWindowOptions) => Promise<void>;
  setRouteInputMode: (
    owner: string,
    focus: string,
    mode: MirrorInputMode,
    revision: string,
  ) => Promise<MirrorInputModeSnapshot>;
};

function bindAppShareMirror(): AppShareMirrorApi {
  // One safe facade for both exports: the module is optional, every call is
  // normalized exactly once, and `addListener` degrades to a no-op.
  const api = getAppShareMirror();
  return {
    ...api,
    get currentMirrorStartOutcome() {
      return getStartReader();
    },
    get currentHomeRouteFailure() {
      return getHomeFailureReader();
    },
    shareWindow: (opts) =>
      "windowId" in opts
        ? api.shareWindowId({ windowId: opts.windowId })
        : api.shareWindowChoice({ offerId: opts.offerId, choiceId: opts.choiceId }),
    // Always callable on the facade: a native build without the method
    // rejects with the normalized error instead of a TypeError.
    setRouteInputMode: (owner, focus, mode, revision) =>
      invoke("setRouteInputMode", [owner, focus, mode, revision]),
  };
}

export const AppShareMirror: AppShareMirrorApi = bindAppShareMirror();

/** The documented view value: the native view that draws the picture (§4.4). */
export const AppShareMirrorView: ComponentType<AppShareMirrorViewProps> = getAppShareMirrorView();

/**
 * The promise methods on a mounted `<AppShareMirrorView>` ref, every rejection normalized to
 * a bare `{ code, message }` (see `normalizeMirrorError`). The component from
 * `getAppShareMirrorView` already exposes them on its imperative ref; use this only for a
 * handle obtained another way.
 */
export function getAppShareMirrorViewCommands(
  view: AppShareMirrorViewHandle,
): AppShareMirrorViewHandle {
  return {
    getViewport: () => call(() => view.getViewport()),
    fit: (opts) => call(() => fitView(view, opts)),
    setZoom: (zoom, opts) => call(() => view.setZoom(zoom, opts)),
    zoomBy: (factor, opts) => call(() => view.zoomBy(factor, opts)),
    fill: (opts) => call(() => fillView(view, opts)),
    trackpadEvent: (phase, time, surfaceWidth, x, y) =>
      call(() => view.trackpadEvent(phase, time, surfaceWidth, x, y)),
  };
}

/** Re-thrown so callers can narrow on `code` without importing expo types. */
export function isMirrorError(value: unknown): value is MirrorError {
  if (typeof value !== "object" || value === null) return false;
  return typeof (value as { code?: unknown }).code === "string";
}

/**
 * Expo decorates a rejection, e.g. "Call to function
 * 'AppShareMirror.setZoom' has been rejected. → Caused by: There is no
 * picture to zoom." The contract calls the message safe to show, so only
 * the last cause's line travels, with the rejection's code.
 */
export function normalizeMirrorError(error: unknown): MirrorError {
  if (typeof error === "object" && error !== null) {
    const { code, message } = error as { code?: unknown; message?: unknown };
    if (typeof code === "string" && code.length > 0) {
      return {
        code: code as MirrorError["code"],
        message: typeof message === "string" ? lastCauseLine(message) : "",
      };
    }
  }
  return { code: "timeout", message: "The share service failed." };
}

function lastCauseLine(message: string): string {
  const tail = message.split("Caused by:").pop();
  return (tail ?? message).trim();
}

/** Run a module or view promise, normalizing its rejection (see above). */
function call<T>(fn: () => Promise<T>): Promise<T> {
  return fn().catch((error: unknown) => {
    throw normalizeMirrorError(error);
  });
}
