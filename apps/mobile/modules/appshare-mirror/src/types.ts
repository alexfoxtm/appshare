/**
 * Shared-window mirror module: the TypeScript side of the §3–§4 contract.
 *
 * One Expo module for iPhone, iPad and Galaxy. The native side (Swift on
 * iPhone/iPad, Kotlin on Galaxy) owns the pinch gesture, the viewport state
 * and the wire; this file only types the calls, events and view so the caller
 * has no platform branch.
 *
 * Spec: t3-mirror-spec/interface.md. This file adds no behaviour of its own.
 */

export type MacId = string;
export type Size = { width: number; height: number };
export type Point = { x: number; y: number };
export type Rect = { x: number; y: number; width: number; height: number };

export type Mac = {
  id: MacId;
  /** A label, not an authorization. */
  name: string;
  /** This device holds the Mac's pinned key. */
  paired: boolean;
  online: boolean;
  routes: Array<"nearby" | "network" | "address">;
  /** ms since 1970. */
  lastConnectedAt?: number;
};

export type ConnectionState =
  | { phase: "idle" }
  | { phase: "connecting"; macId: MacId; owner?: string }
  | {
      phase: "connected";
      macId: MacId;
      owner?: string;
      macName: string;
      route: "nearby" | "network" | "address";
    }
  | { phase: "reconnecting"; macId: MacId; owner?: string; attempt: number }
  | { phase: "closed"; macId: MacId; reason: CloseReason; message?: string; willRetry: boolean };

export type CloseReason =
  | "userDisconnected"
  | "macQuit"
  | "macSleeping"
  | "macRestarting"
  | "removed"
  | "pairingRequired"
  | "updateRequired"
  | "busy"
  | "networkLost"
  | "refused"
  | "timeout"
  // The Mac's own catalog said locked (off console included).
  | "macLocked"
  | "macSessionUnavailable"
  // The Apple Home lifecycle reasons (`MirrorModuleError.connectionReason`).
  | "appBackgrounded"
  | "moduleInactive"
  | "moduleReplaced"
  | "moduleDestroyed"
  | "cancelled";

export type Display = { id: string; name: string };

/**
 * The shown display's desktops as the host publishes them (Mirror Spaces).
 *
 * `revision` is the host's opaque lowercase-UUID generation for one published
 * order; `current` is the desktop shown now; `ids` are Mission Control's
 * desktops in its own order. Every id is a canonical positive UInt64 decimal
 * string: it stays a string because a UInt64 does not fit a JS number.
 */
export type Spaces = {
  readonly revision: string;
  readonly current: string;
  readonly ids: readonly string[];
};

export type WindowChoice = {
  /** Valid inside its offer only. */
  id: string;
  app: string;
  title: string;
  kind: "window" | "app" | "reopen" | "installed";
  /** Groups one app's choices inside the offer. */
  appId?: string;
  /** "Minimized", "Hidden", "No open window", ... */
  detail?: string;
  bundleId?: string;
};

export type WindowOffer = {
  offerId: string;
  phase: "available" | "pending" | "ready" | "denied";
  catalog: "running" | "installed";
  choices: WindowChoice[];
  page: number;
  pageCount: number;
  note?: string;
};

export type Sources = {
  screen: {
    offered: boolean;
    displays: Display[];
    currentDisplayId?: string;
    canControl: boolean;
    /**
     * The host's Spaces offer for the shown display. Absent from a host that
     * does not publish them; never synthesized by the client.
     */
    spaces?: Spaces;
    /**
     * Native capability: true only while the native side holds an
     * acknowledged, interactive control grant for the shown display's
     * Spaces. Absent from a native build without the selection path.
     */
    canSelectSpaces?: boolean;
    /**
     * Opaque identity native mints for this Mirror attachment. It stands for
     * the originating session, display, attachment and grant; JS only carries
     * it and never sees the raw grant. The JS consumer rejects values over
     * 128 units; the native format is opaque.
     */
    spacesOwnership?: string;
  };
  window: { offered: boolean; offer?: WindowOffer };
  siblings: Array<{ windowId: number; app: string; title: string }>;
  unavailable?: "macLocked" | "otherUserOnScreen";
};

export type ShareState =
  | { phase: "none" }
  | { phase: "starting"; target: "screen" | "window" }
  | { phase: "sharing"; target: "screen"; displayId?: string; picture: Size }
  | { phase: "sharing"; target: "window"; app: string; title: string; picture: Size }
  | { phase: "switching" }
  | {
      phase: "ended";
      reason: "stopped" | "windowClosed" | "macLocked" | "revoked" | "connectionClosed";
    };

export type Viewport = {
  /** A frame of the current share is drawn. */
  pictureReady: boolean;
  /** 1 ... maxZoom. */
  zoom: number;
  minZoom: 1;
  /** >= 1; the zoom at which the picture first covers the pane. */
  coverZoom: number;
  /** 5 * coverZoom. Read it; never compute it. */
  maxZoom: number;
  /** True whenever a picture is drawn; false only with no picture. */
  canZoom: boolean;
  /** Picture centre minus pane centre, layout units. */
  pan: Point;
  /** The view's own bounds, layout units. */
  pane: Size;
  /** The stream's size in pixels; only its shape matters here. */
  picture: Size;
  /** The picture at zoom 1, layout units. */
  fitted: Size;
  /** Shown part of the picture, 0...1. */
  visible: Rect;
  /** pictureReady and zoom === 1; the pan is always zero at zoom 1. */
  isFit: boolean;
  /** pictureReady and zoom === coverZoom; true together with isFit when coverZoom is 1. */
  isCover: boolean;
  /** pictureReady and zoom > 1: show the Fit button (§4.4). */
  fitAvailable: boolean;
  gesture: "idle" | "pinching";
};

export type MirrorError = {
  code:
    | "notConnected"
    | "pairingRequired"
    | "macOffline"
    | "networkSignedOut"
    | "updateRequired"
    | "busy"
    | "timeout"
    | "cancelled"
    | "notOffered"
    | "offerExpired"
    | "denied"
    | "macLocked"
    | "noPicture"
    | "superseded"
    // Native Home route and lifecycle codes (`MirrorModuleError.code`).
    | "homeRouteUnavailable"
    | "homeRouteAmbiguous"
    | "homeRouteAuthenticationUnavailable"
    | "homeIdentityUnavailable"
    | "homePinMismatch"
    | "homeProtocolMismatch"
    | "connectionFailed"
    | "appBackgrounded"
    | "moduleInactive"
    | "moduleReplaced"
    | "moduleDestroyed";
  /** Safe to show; the UI prefers fixed local copy keyed by `code`. */
  message: string;
};

export type StartAt = "fit" | "cover";
