/**
 * `AppShareMirror`: functions and events for Macs, the connection and what
 * is shared (§4.1–§4.3). `<AppShareMirrorView>`: the native view that draws
 * the picture and takes touches (§4.4).
 *
 * One connection at a time. One mirror view attached to it at a time. The
 * same calls run on iPhone, iPad and Galaxy: the caller has no platform
 * branch. Sizes are layout units (points on iPhone/iPad, dp on Galaxy).
 *
 * Every call returns a Promise; a rejected Promise carries a `MirrorError`.
 * Every module event has a matching `get…()` that returns the current value,
 * so a screen that mounts late never waits for an event.
 */

import { createElement, useImperativeHandle, useRef } from "react";
import type { ComponentType, Ref, RefObject } from "react";
import type { NativeSyntheticEvent, ViewProps } from "react-native";
import { requireNativeModule, requireNativeView } from "expo";

import type {
  ConnectionState,
  Display,
  Mac,
  MirrorError,
  ShareState,
  Size,
  Sources,
  StartAt,
  Viewport,
  WindowOffer,
} from "./types.ts";

export type {
  CloseReason,
  ConnectionState,
  Display,
  Mac,
  MacId,
  MirrorError,
  Point,
  Rect,
  ShareState,
  Size,
  Sources,
  Spaces,
  StartAt,
  Viewport,
  WindowChoice,
  WindowOffer,
} from "./types.ts";

export type ShareTarget = "screen" | "window";

export type MirrorNativeEvents = {
  onMacsChanged: (event: NativeSyntheticEvent<{ macs: Mac[] }>) => void;
  onConnectionStateChanged: (event: NativeSyntheticEvent<ConnectionState>) => void;
  onSourcesChanged: (event: NativeSyntheticEvent<Sources>) => void;
  onShareStateChanged: (event: NativeSyntheticEvent<ShareState>) => void;
};

export type AppShareMirrorModule = {
  startDiscovery: () => Promise<void>;
  stopDiscovery: () => Promise<void>;
  getMacs: () => Promise<Mac[]>;
  /**
   * Read-only configuration check for the Home Mirror entry. True only on a
   * build where the native Home binding installed (its flag is on and the
   * platform supports it); absent where the platform has no Home Mirror.
   */
  isHomeMirrorAvailable?: () => Promise<boolean>;
  connect: (macId: string) => Promise<{ macId: string; macName: string }>;
  disconnect: () => Promise<void>;
  getConnectionState: () => Promise<ConnectionState>;
  getSources: () => Promise<Sources>;
  shareScreen: (opts?: { displayId?: string; control?: boolean }) => Promise<void>;
  requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    query?: string;
    page?: number;
  }) => Promise<WindowOffer>;
  shareWindowChoice: (opts: { offerId: string; choiceId: string }) => Promise<void>;
  shareWindowId: (opts: { windowId: number }) => Promise<void>;
  stopSharing: () => Promise<void>;
  getShareState: () => Promise<ShareState>;
  addListener: <E extends keyof MirrorNativeEvents>(
    eventName: E,
    listener: (event: Parameters<MirrorNativeEvents[E]>[0]["nativeEvent"]) => void,
  ) => { remove: () => void };
};

let cachedNativeModule: AppShareMirrorModule | undefined;

function nativeModule(): AppShareMirrorModule {
  cachedNativeModule ??= requireNativeModule<AppShareMirrorModule>("AppShareMirror");
  return cachedNativeModule;
}

let cachedModuleFacade: AppShareMirrorModule | undefined;

/**
 * The native module with every promise rejection normalized to a bare
 * `{ code, message }` (see `normalizeMirrorError`). `addListener` stays
 * forwarded on the native receiver: spreading the module into a plain
 * object would drop the emitter prototype's `addListener`.
 */
export function getAppShareMirror(): AppShareMirrorModule {
  const native = nativeModule();
  cachedModuleFacade ??= {
    startDiscovery: () => call(() => native.startDiscovery()),
    stopDiscovery: () => call(() => native.stopDiscovery()),
    getMacs: () => call(() => native.getMacs()),
    isHomeMirrorAvailable:
      native.isHomeMirrorAvailable === undefined
        ? () => Promise.resolve(false)
        : () => call(() => native.isHomeMirrorAvailable!()),
    connect: (macId) => call(() => native.connect(macId)),
    disconnect: () => call(() => native.disconnect()),
    getConnectionState: () => call(() => native.getConnectionState()),
    getSources: () => call(() => native.getSources()),
    shareScreen: (opts) => call(() => native.shareScreen(opts)),
    requestWindowChoices: (opts) => call(() => native.requestWindowChoices(opts)),
    shareWindowChoice: (opts) => call(() => native.shareWindowChoice(opts)),
    shareWindowId: (opts) => call(() => native.shareWindowId(opts)),
    stopSharing: () => call(() => native.stopSharing()),
    getShareState: () => call(() => native.getShareState()),
    addListener: <E extends keyof MirrorNativeEvents>(
      eventName: E,
      listener: (event: Parameters<MirrorNativeEvents[E]>[0]["nativeEvent"]) => void,
    ) => native.addListener(eventName, listener),
  };
  return cachedModuleFacade;
}

/**
 * Whether this build has the native Home Mirror installed. False when the
 * module or the function is absent, so the JS entry stays disabled by
 * default and never queries status or saved Macs first.
 */
export async function isHomeMirrorAvailable(): Promise<boolean> {
  try {
    return (await getAppShareMirror().isHomeMirrorAvailable?.()) ?? false;
  } catch {
    return false;
  }
}

export type AppShareMirrorViewProps = ViewProps & {
  ref?: Ref<AppShareMirrorViewHandle>;
  /**
   * Where a screen share starts. Default `'fit'`. A window share always
   * starts at fit and ignores `'cover'`; the native side holds that rule.
   * Read once, when a share's first frame is drawn.
   */
  startAt?: StartAt;
  pinchEnabled?: boolean;
  onViewportChange?: (event: NativeSyntheticEvent<Viewport>) => void;
  /** First frame drawn; `nativeEvent: { picture: Size }`. */
  onPictureReady?: (event: NativeSyntheticEvent<{ picture: Size }>) => void;
};

/**
 * Commands on the view's ref, each returning a Promise (§4.4). `fit()`
 * changes this device's drawing only and sends nothing to the Mac. `setZoom`
 * and `zoomBy` reject with `noPicture` when no picture is drawn; `fit` and
 * `getViewport` never reject while the view is mounted.
 */
export type AppShareMirrorViewHandle = {
  getViewport: () => Promise<Viewport>;
  fit: (opts?: { animated?: boolean }) => Promise<Viewport>;
  setZoom: (zoom: number, opts?: { anchor?: { x: number; y: number }; animated?: boolean }) => Promise<Viewport>;
  zoomBy: (factor: number, opts?: { anchor?: { x: number; y: number }; animated?: boolean }) => Promise<Viewport>;
};

let nativeMirrorView: ComponentType<AppShareMirrorViewProps> | undefined;

function nativeView(): ComponentType<AppShareMirrorViewProps> {
  nativeMirrorView ??= requireNativeView<AppShareMirrorViewProps>("AppShareMirror", "Mirror");
  return nativeMirrorView;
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
      fit: (opts) => invokeView(innerRef, (view) => view.fit(opts)),
      setZoom: (zoom, opts) => invokeView(innerRef, (view) => view.setZoom(zoom, opts)),
      zoomBy: (factor, opts) => invokeView(innerRef, (view) => view.zoomBy(factor, opts)),
    }),
    [ref],
  );
  return createElement(nativeView(), { ...rest, ref: innerRef });
}

let cachedView: ComponentType<AppShareMirrorViewProps> | undefined;

export function getAppShareMirrorView(): ComponentType<AppShareMirrorViewProps> {
  cachedView ??= AppShareMirrorViewWithCommands;
  return cachedView;
}

export type ShareWindowOptions =
  | { offerId: string; choiceId: string }
  | { windowId: number };

/**
 * The documented module value: every call in §4.1–§4.3, the matching
 * getters, and `shareWindow` dispatching both window option shapes to the
 * corresponding native method (§4.3).
 */
export type AppShareMirrorApi = AppShareMirrorModule & {
  shareWindow: (opts: ShareWindowOptions) => Promise<void>;
};

function bindAppShareMirror(): AppShareMirrorApi {
  // Single wrap: `native` here is the raw module, so each promise is
  // normalized exactly once. `addListener` stays on the native receiver.
  const native = nativeModule();
  return {
    startDiscovery: () => call(() => native.startDiscovery()),
    stopDiscovery: () => call(() => native.stopDiscovery()),
    getMacs: () => call(() => native.getMacs()),
    isHomeMirrorAvailable:
      native.isHomeMirrorAvailable === undefined
        ? () => Promise.resolve(false)
        : () => call(() => native.isHomeMirrorAvailable!()),
    connect: (macId) => call(() => native.connect(macId)),
    disconnect: () => call(() => native.disconnect()),
    getConnectionState: () => call(() => native.getConnectionState()),
    getSources: () => call(() => native.getSources()),
    shareScreen: (opts) => call(() => native.shareScreen(opts)),
    requestWindowChoices: (opts) => call(() => native.requestWindowChoices(opts)),
    shareWindowChoice: (opts) => call(() => native.shareWindowChoice(opts)),
    shareWindowId: (opts) => call(() => native.shareWindowId(opts)),
    stopSharing: () => call(() => native.stopSharing()),
    getShareState: () => call(() => native.getShareState()),
    addListener: <E extends keyof MirrorNativeEvents>(
      eventName: E,
      listener: (event: Parameters<MirrorNativeEvents[E]>[0]["nativeEvent"]) => void,
    ) => native.addListener(eventName, listener),
    shareWindow: (opts) =>
      call(() =>
        "windowId" in opts
          ? native.shareWindowId({ windowId: opts.windowId })
          : native.shareWindowChoice({ offerId: opts.offerId, choiceId: opts.choiceId }),
      ),
  };
}

export const AppShareMirror: AppShareMirrorApi = bindAppShareMirror();

/** The documented view value: the native view that draws the picture (§4.4). */
export const AppShareMirrorView: ComponentType<AppShareMirrorViewProps> = getAppShareMirrorView();

/**
 * The promise methods on a mounted `<AppShareMirrorView>` ref, with every
 * rejection normalized to a bare `{ code, message }` (see
 * `normalizeMirrorError`). The component from `getAppShareMirrorView`
 * already exposes these on its imperative ref; use this helper only for a
 * view handle obtained another way.
 */
export function getAppShareMirrorViewCommands(view: AppShareMirrorViewHandle): AppShareMirrorViewHandle {
  return {
    getViewport: () => call(() => view.getViewport()),
    fit: (opts) => call(() => view.fit(opts)),
    setZoom: (zoom, opts) => call(() => view.setZoom(zoom, opts)),
    zoomBy: (factor, opts) => call(() => view.zoomBy(factor, opts)),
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
