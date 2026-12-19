/**
 * Shared-window mirror module: the TypeScript side of the §3–§4 contract. One Expo module
 * for iPhone, iPad and Galaxy: the native side owns the pinch, viewport state and wire, and
 * this file only types the calls, events and view so callers need no platform branch.
 * Spec: t3-mirror-spec/interface.md. No behaviour of its own.
 */

export type MacId = string;
export type Size = { width: number; height: number };
export type Point = { x: number; y: number };
export type Rect = { x: number; y: number; width: number; height: number };

/**
 * The Mac's text focus: whether the shared display or window has editable
 * text focused, and the caret's frame in that content's own points (the space
 * the Mac's pointer positions use). `frame` is null when the Mac gives none,
 * including every report that leaves text.
 */
export type TextInputFocus = {
  readonly editable: boolean;
  readonly frame: Rect | null;
};

export type ConnectionState =
  | { phase: "idle" }
  | { phase: "connecting"; macId: MacId; owner?: string }
  | {
      phase: "connected";
      macId: MacId;
      owner?: string;
      macName: string;
    }
  | { phase: "reconnecting"; macId: MacId; owner?: string; attempt: number }
  | {
      phase: "closed";
      macId: MacId;
      reason: CloseReason;
      message?: string;
      endedOwner?: string;
    };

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
  | "windowClosed"
  | "refused"
  // The Mac's own goodbye: Remote Access or internet access was turned off.
  | "remoteAccessOff"
  | "timeout"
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
 * The Mac's remote-control consent for the shown display. `available` means
 * a current picture can start input; `pending` means a request awaits the host
 * (or the post-grant frame); `active` means the Mac granted control and the
 * native surface acknowledged it. JS never sees the grant itself.
 */
export type ControlState = "available" | "pending" | "active";

/**
 * The shown display's desktops as the host publishes them (Mirror Spaces). `revision` is the
 * host's opaque UUID generation for one published order, `current` the desktop shown now and
 * `ids` Mission Control's desktops in its order. Every id is a canonical positive UInt64
 * decimal string, because a UInt64 does not fit a JS number.
 */
export type Spaces = {
  readonly revision: string;
  readonly current: string;
  readonly ids: readonly string[];
  /**
   * The Mac marks this viewer (`consentSwitch: 1`) when its live control grant
   * may switch desktops. Absent from an older Mac, which then gets no row: it
   * would drop the tap silently.
   */
  readonly consentSwitch?: number;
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

type MirrorAudioState = "off" | "pending" | "on" | "denied";

export type MirrorAudio = {
  revision: string;
  /** "unavailable" retires only this feature; the other direction stays usable. */
  sound: MirrorAudioState | "unavailable";
  mic: MirrorAudioState | "unavailable";
};

export type Sources = {
  deniedPermission?: "screenRecording" | "accessibility";
  screen: {
    offered: boolean;
    displays: Display[];
    currentDisplayId?: string;
    /** The Mac's confirmed setting for the virtual display. Absent when unavailable. */
    onlyDisplay?: boolean;
    /** The Mac's audio readback for this picture. A resolved call never enables audio locally. */
    mirrorAudio?: MirrorAudio;
    canControl: boolean;
    /**
     * The Mac's control consent for the shown display. Absent when the host
     * does not offer control; never synthesized by the client. The Sources
     * event is authoritative: a successful request call is not a grant.
     */
    controlState?: ControlState;
    /**
     * Why a live picture has no control offer. "taken": another paired device
     * has control, and this device's own touch may claim it with
     * `takeRouteControl`. "stopped": the person at the Mac stopped it. Never an
     * offer, so nothing may ask by itself; absent from older Macs.
     */
    controlHold?: "taken" | "stopped";
    /**
     * Local presentation revision, the sibling of `controlState`: a canonical lowercase UUID
     * for one visible offer and one ask/decision cycle, stable across duplicates and the
     * available → pending → active transitions (including Cancel/Stop), replaced after denial,
     * withdrawal, timeout or a new offer. Not a credential, permission or wire identity.
     */
    controlRevision?: string;
    /**
     * Whether the live keyboard responder belongs to this control grant.
     * Published by the native side with the same Sources event; absent when
     * the host does not report it. JS never infers it from the IME height, so
     * a hardware keyboard still reports true.
     */
    controlKeyboard?: boolean;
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
    /**
     * The desktop a running switch of this viewer is leaving for, once the Mac
     * showed it. The row marks it and takes no taps until the new desktop is
     * drawn; absent when no switch of ours runs.
     */
    switchingSpace?: string;
  };
  window: {
    offered: boolean;
    offer?: WindowOffer;
    devicePicker?: true;
    /**
     * Why the shared window's picture stopped moving: minimized, another
     * Space, or a hidden app. Absent while it moves and from a Mac that never
     * sends the wait, so an older host keeps today's picture.
     */
    wait?: "minimized" | "otherSpace" | "appHidden";
  };
  /**
   * The Mac's CFBundleShortVersionString, as its window list advertises it.
   * Absent from a host that sends none (a bare host without a bundle), so
   * absence is never a version.
   */
  hostVersion?: string;
  unavailable?: "macLocked" | "otherUserOnScreen";
};

export type ShareState =
  | { phase: "none" }
  | { phase: "starting"; target: "screen" | "window" }
  | { phase: "sharing"; target: "screen"; displayId?: string; picture: Size }
  | { phase: "sharing"; target: "window"; app: string; title: string; picture: Size }
  | {
      phase: "ended";
      endedOwner?: string;
      reason: "stopped" | "windowClosed";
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
  /**
   * The native's Fill reading. The scroll-view port reports the base mode
   * (`base == .fill`), not an equality with the cover: a pinch from Fit can
   * pass the cover and still read Fit. True together with isFit when a Fill
   * base has nothing to draw differently (coverZoom is 1).
   */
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
    | "busy"
    | "timeout"
    | "cancelled"
    | "notOffered"
    /** A refusal the Mac explained: `message` is its note, for `describeMirrorError` to bound. */
    | "notOfferedNote"
    | "offerExpired"
    | "denied"
    | "macLocked"
    | "noPicture"
    | "superseded"
    /** The mounted view refused the keyboard show (stale view, no armed grant or no IME). */
    | "keyboardUnavailable"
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

/**
 * Where a screen share starts. `auto` takes the cover when the picture and the pane are close
 * to the same shape, else the fit. On the Galaxy the Kotlin view allows a wider cover - 2.0 -
 * when filling crops only the picture's sides; the iOS view's first frame and the re-chosen
 * Fit or Fill after a fold read `MIRROR_AUTO_FILL_MAX_COVER`.
 */
export type StartAt = "fit" | "cover" | "auto";

/**
 * Kind 16's host settings for a quality control (`HostSettingsState`, sill's
 * StreamProtocol/HostSettings.swift): the Mac's settings are the only quality state.
 * `supported: false` until the Mac sends one. `bitrate` is this connection's target,
 * `stream` what the pipeline last started, so target and encoder each confirm a pick.
 */
export type HostSettings =
  | { readonly supported: false }
  | {
      readonly supported: true;
      readonly bitrate: number;
      readonly maxFPS: number;
      /** 2 = Retina, 1 = Standard. */
      readonly captureScale: number;
      readonly stream: {
        readonly width: number;
        readonly height: number;
        readonly fps: number;
        readonly mbps: number;
      } | null;
      readonly away: {
        readonly homeBitrate: number;
        readonly awayBitrate: number;
        readonly thisConnectionAway: boolean;
        readonly awayRunning: boolean;
      } | null;
      /** The preset this device pinned and the Mac confirmed; null while Auto. */
      readonly pinnedBitrate: number | null;
      /** The frame rate limit this device pinned and the Mac confirmed; null while Auto. */
      readonly pinnedMaxFPS: number | null;
      /** The capture scale this device pinned and the Mac confirmed; null while Auto. */
      readonly pinnedCaptureScale: number | null;
      /** The preset of the change waiting for its readback; null when none waits. */
      readonly pendingBitrate: number | null;
      /** The frame rate limit of the change waiting for its readback; null when none waits. */
      readonly pendingMaxFPS: number | null;
      /** The capture scale of the change waiting for its readback; null when none waits. */
      readonly pendingCaptureScale: number | null;
      /** The bitrate presets this build supports, ascending. */
      readonly presets: readonly number[];
      /** The frame rate limits the Mac offers. */
      readonly maxFPSChoices: readonly number[];
      /** The capture scales the Mac offers (2 = Retina, 1 = Standard). */
      readonly captureScaleChoices: readonly number[];
    };

/**
 * One picture for a window choice, as `onWindowArtwork` delivers it: a bounded data URI. An
 * icon is the app's PNG shared by every row with an equal app name; a still is one window's
 * JPEG drawn only in its own row. In memory only, for the live list; never a file or logged.
 */
export type WindowArtworkKind = "icon" | "still";

export type WindowArtwork = {
  offerId: string;
  /** An icon names the first window with its app name; a still its own row. */
  choiceId: string;
  kind: WindowArtworkKind;
  uri: string;
};

/** One stream field a quality row changes (kind 17's keys). */
export type QualityField = "maxFPS" | "bitrate" | "captureScale";

/** One quality change's outcome: what was asked, whether the Mac took it, and its answer. */
export type QualityChange = {
  readonly field: QualityField;
  /** The exact value asked; null for Auto. */
  readonly requested: number | null;
  readonly applied: boolean;
  readonly settings: HostSettings;
};

/**
 * One installed app the Mac lists for this exact offer. `id` is the Mac's
 * opaque per-offer id: the phone never learns or sends a bundle id, path, pid
 * or window number for it. `icon` is a bounded image URI, absent when the Mac
 * sent none.
 */
export type InstalledApp = {
  readonly id: string;
  readonly app: string;
  readonly icon?: string;
};

/** The Mac's one reply to an open ask for an installed app. */
export type InstalledAppOpenResult = {
  readonly outcome: "opened" | "alreadyOpen" | "couldNotOpen";
  /** The Mac's sentence, bounded; absent when it sent none. */
  readonly note?: string;
};
