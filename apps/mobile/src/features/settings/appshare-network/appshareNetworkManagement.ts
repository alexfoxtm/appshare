/**
 * The settings-local AppShare Network account seam.
 *
 * Only the engine management operations the native module allows are sent,
 * and each request is exactly `{ op }`: no directory, role, port, peer,
 * handle, pairing secret or login URL is ever chosen in JavaScript. The native
 * side builds the canonical request with its own state directory and role.
 *
 * Interactive sign-in is native-owned: JS names one opaque request ID and gets
 * only a safe phase back. The engine's login URL is opened inside the iOS
 * module and never enters JS state, props, an error, diagnostics or the
 * clipboard.
 *
 * Account state is reread from `status`. The result of a logout is attributed
 * by its own native generation.
 */

export const APP_SHARE_ACCOUNT_STATES = [
  "stopped",
  "starting",
  "needsLogin",
  "needsApproval",
  "running",
  "error",
] as const;

export type AppShareAccountState = (typeof APP_SHARE_ACCOUNT_STATES)[number];

/** Interface kinds the native side can actually observe. */
export const APP_SHARE_PATH_INTERFACES = ["wifi", "cellular", "ethernet", "unknown"] as const;

export type AppSharePathInterface = (typeof APP_SHARE_PATH_INTERFACES)[number];

/**
 * `local` is the direct LAN path to the Mac; `overlay` is the AppShare
 * Network (embedded) path. `unknown` means native has no live observation.
 */
export const APP_SHARE_PATH_KINDS = ["local", "overlay", "unknown"] as const;

export type AppSharePathKind = (typeof APP_SHARE_PATH_KINDS)[number];

/** Transports native can actually name for a measured sample. */
export const APP_SHARE_PATH_TRANSPORTS = ["tcp", "udp"] as const;

export type AppSharePathTransport = (typeof APP_SHARE_PATH_TRANSPORTS)[number] | "unknown";

/**
 * Display-only freshness window for a reported RTT sample. The age itself is
 * native-reported; this window only decides whether the UI labels it stale.
 */
export const APP_SHARE_SAMPLE_FRESH_MS = 60_000;

/** Upper bounds for a plausible native measurement; anything else is refused. */
const MAX_RTT_MS = 60_000;
const MAX_SAMPLE_AGE_MS = 24 * 60 * 60 * 1_000;

/**
 * How the current path reaches the Mac, exactly as native reported it.
 * `unknown` means native reported nothing: the UI never guesses relay or
 * direct from the kind, the interface or the underlay.
 */
export const APP_SHARE_PATH_VIAS = ["direct", "derp"] as const;

export type AppSharePathVia = (typeof APP_SHARE_PATH_VIAS)[number] | "unknown";

/**
 * What native actually observed about the path in use. Addresses are numeric
 * LAN literals and are only carried for the local path: the overlay path is
 * managed by AppShare Network and exposes no address to the app.
 *
 * Latency facts are carried only when native measured them. A record from a
 * retired attempt projects whole to unknown: no kind, via, region, endpoint,
 * address, transport or sample survives the generation change into Settings.
 */
export interface AppSharePathStatus {
  readonly kind: AppSharePathKind;
  readonly interface: AppSharePathInterface;
  /** This device's LAN address; null unless [kind] is local. */
  readonly localAddress: string | null;
  /** The Mac's LAN address; null unless [kind] is local. */
  readonly peerAddress: string | null;
  /** The route in use as native reported it; unknown when it reported none. */
  readonly via: AppSharePathVia;
  /** DERP region code, carried only when native reported one. */
  readonly region: string | null;
  /** Observed peer endpoint (numeric address, optional port); null when unreported. */
  readonly peerEndpoint: string | null;
  /** This device's tailnet address; null when native reported none. */
  readonly tailnetAddress: string | null;
  /** The observation predates the current engine generation. */
  readonly stale: boolean;
  /** Measured round trip in ms; null when native reported no measurement. */
  readonly rttMs: number | null;
  /** Age of [rttMs] when native reported it, in ms; null when not reported. */
  readonly sampleAgeMs: number | null;
  /** Transport native measured the sample over; unknown when it named none. */
  readonly transport: AppSharePathTransport;
}

const UNKNOWN_APP_SHARE_PATH: AppSharePathStatus = {
  kind: "unknown",
  interface: "unknown",
  localAddress: null,
  peerAddress: null,
  via: "unknown",
  region: null,
  peerEndpoint: null,
  tailnetAddress: null,
  stale: false,
  rttMs: null,
  sampleAgeMs: null,
  transport: "unknown",
};

export interface AppShareAccountStatus {
  readonly state: AppShareAccountState | null;
  readonly account: string | null;
  readonly name: string | null;
  /**
   * Tailnet name native reported for the signed-in account. A tailnet is only
   * ever reported for a login, so it is account evidence like [account]; it
   * never follows the link underlay and never stands in for the device name.
   */
  readonly tailnet: string | null;
  /** Device display name native reported; null when it reported none. */
  readonly displayName: string | null;
  /**
   * Stable node id native reported. Display fallback only: it never proves a
   * sign-in and never appears without the structured login/tailnet facts.
   */
  readonly selfID: string | null;
  /** Actual saved-account evidence reported by native; null when the platform has no such fact. */
  readonly accountSaved: boolean | null;
  /** The auto-start preference, deliberately separate from [accountSaved]. */
  readonly autoStartConsent: boolean | null;
  /** Native says another sign-out attempt is meaningful, such as after a failed removal. */
  readonly canSignOut: boolean | null;
  /** Native sign-out marker ("signed-out", "logout-state", ...); never inferred from state. */
  readonly signOutFailure: string | null;
  /** Monotonic native generation, for correlating a logout reply with status. */
  readonly generation: number | null;
  /** Undefined for legacy status, null for a malformed logout record. */
  readonly lastLogout: NativeLogoutOutcome | null | undefined;
  /** Observed path in use; all-unknown when native reported nothing usable. */
  readonly path: AppSharePathStatus;
}

export type AppShareAccountKind = "signed-in" | "signed-out" | "unknown";

/** Management accepts operations. Browser handoff and cancellation use one request ID. */
export interface AppShareNetworkNative {
  readonly call?: (request: string) => Promise<string>;
  /** Explicit native sign-in: one opaque request ID, never a URL. */
  readonly signIn?: (requestId: string) => Promise<string>;
  /** Ends exactly that request; a late native handoff is discarded. */
  readonly cancelSignIn?: (requestId: string) => void;
  /**
   * Optional status-refresh emitter the engine fires on network change
   * (link handover, path re-resolution). Settings subscribes when present
   * and rereads; absence only means refresh stays focus-driven.
   */
  readonly addListener?: (
    eventName: string,
    listener: () => void,
  ) => { remove(): void } | (() => void) | void;
}

/** Native status-refresh event Settings subscribes to when the module emits it. */
export const APP_SHARE_STATUS_EVENT = "onStatusChanged";

export type AppShareManagementRequest =
  | { readonly op: "status" }
  | { readonly op: "stop" }
  | { readonly op: "logout" };

export type AppShareStatusRead =
  | { readonly kind: "unavailable" }
  | { readonly kind: "failed"; readonly code: string }
  | { readonly kind: "status"; readonly status: AppShareAccountStatus };

export type AppShareSignOutResult =
  | { readonly kind: "unavailable" }
  | {
      readonly kind: "failed";
      readonly code: string;
      readonly status: AppShareAccountStatus | null;
    }
  /** The request was acknowledged but its outcome is not authoritative yet. */
  | {
      readonly kind: "pending";
      readonly generation: number | null;
      readonly status: AppShareAccountStatus | null;
    }
  | {
      readonly kind: "signed-out";
      readonly status: AppShareAccountStatus;
      readonly removal: LogoutRemoval;
    }
  | { readonly kind: "superseded"; readonly status: AppShareAccountStatus }
  /** The request finished but no terminal removal is attributable to it. */
  | { readonly kind: "not-signed-out"; readonly status: AppShareAccountStatus };

export const APP_SHARE_SIGN_IN_PHASES = [
  "connected",
  "opened",
  "waiting",
  "cancelled",
  "backgrounded",
] as const;

export type AppShareSignInPhase = (typeof APP_SHARE_SIGN_IN_PHASES)[number];

/**
 * The safe native outcome. It never carries the login URL: native code opens
 * that URL and keeps it out of JS state, props, errors and diagnostics.
 */
export type AppShareSignInResult =
  | { readonly kind: "unavailable" }
  | { readonly kind: AppShareSignInPhase }
  | { readonly kind: "failed"; readonly code: string };

export interface AppShareSignInAttempt {
  /** Opaque owner token; not a URL, secret or account identifier. */
  readonly requestId: string;
  readonly result: Promise<AppShareSignInResult>;
  /** Stops only this attempt's wait. It never stops the engine or signs out. */
  cancel(): void;
}

export type AppShareStopResult =
  | { readonly kind: "unavailable" }
  | { readonly kind: "stopped"; readonly status: AppShareAccountStatus | null }
  | {
      readonly kind: "failed";
      readonly code: string;
      readonly status: AppShareAccountStatus | null;
    };

export interface AppShareNetworkManagement {
  readonly isAvailable: () => boolean;
  readonly readStatus: () => Promise<AppShareStatusRead>;
  /** Explicit user-driven sign-in when the native module provides it. */
  readonly beginSignIn?: () => AppShareSignInAttempt;
  /** Explicit disconnect that keeps the saved account, separate from Sign Out. */
  readonly stop?: () => Promise<AppShareStopResult>;
  readonly signOut: () => Promise<AppShareSignOutResult>;
  /**
   * Optional native status-refresh emitter. Settings subscribes when the
   * module provides one and rereads; no platform emits it today, so the
   * screen also refreshes on focus, foreground and the platform path monitor.
   */
  readonly subscribeStatus?: (listener: () => void) => () => void;
}

interface ParsedReply {
  readonly ok: boolean;
  readonly error: string;
  readonly state: AppShareAccountState | null;
  readonly account: string | null;
  readonly name: string | null;
  readonly tailnet: string | null;
  readonly displayName: string | null;
  readonly selfID: string | null;
  readonly accountSaved: boolean | null;
  readonly autoStartConsent: boolean | null;
  readonly canSignOut: boolean | null;
  readonly signOutFailure: string | null;
  readonly generation: number | null;
  readonly logoutOutcome: NativeLogoutOutcome | null;
  readonly lastLogout: NativeLogoutOutcome | null | undefined;
  readonly path: AppSharePathStatus;
}

/** Terminal native markers that mean the saved sign-in was removed locally. */
const SIGNED_OUT_FAILURES = [
  "signed-out",
  "remote-revocation-unconfirmed",
  "logout-preference",
] as const;
type RemovalMarker = (typeof SIGNED_OUT_FAILURES)[number];

interface LogoutRemoval {
  readonly marker: RemovalMarker;
  readonly remoteRevoked: boolean | null;
}

type NativeLogoutOutcome = { readonly generation: number } & (
  | { readonly kind: "pending" }
  | { readonly kind: "failed" }
  | { readonly kind: "removed"; readonly removal: LogoutRemoval }
);

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Labels come from the native projection; still bound them before display. */
function safeLabel(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 && trimmed.length <= 128 ? trimmed : null;
}

/**
 * An identity label (login, tailnet, device name) is a bounded label that is
 * never a URL: a login URL reaching the account row would both misidentify
 * the account and leak the one-shot sign-in secret into UI state.
 */
function safeIdentityLabel(value: unknown): string | null {
  const label = safeLabel(value);
  if (label === null) return null;
  const lower = label.toLowerCase();
  return lower.includes("http://") || lower.includes("https://") || lower.includes("/a/")
    ? null
    : label;
}

/** A stable node id: 1...128 of letters, digits, dash or underscore. */
function parseNodeID(value: unknown): string | null {
  return typeof value === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value) ? value : null;
}

/** Backend text never reaches the UI: only a short safe code shape survives. */
function safeCode(value: unknown): string {
  return typeof value === "string" && /^[a-z][a-z0-9-]{0,40}$/.test(value) ? value : "unknown";
}

function optionalCode(value: unknown): string | null {
  return typeof value === "string" && /^[a-z][a-z0-9-]{0,40}$/.test(value) ? value : null;
}

function optionalBoolean(value: unknown): boolean | null {
  return typeof value === "boolean" ? value : null;
}

function optionalGeneration(value: unknown): number | null {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : null;
}

function parseAccountState(value: unknown): AppShareAccountState | null {
  if (typeof value !== "string") return null;
  return APP_SHARE_ACCOUNT_STATES.find((candidate) => candidate === value) ?? null;
}

function parsePathInterface(value: unknown): AppSharePathInterface {
  if (typeof value !== "string") return "unknown";
  return APP_SHARE_PATH_INTERFACES.find((candidate) => candidate === value) ?? "unknown";
}

function parsePathKind(value: unknown): AppSharePathKind {
  if (typeof value !== "string") return "unknown";
  return APP_SHARE_PATH_KINDS.find((candidate) => candidate === value) ?? "unknown";
}

function parsePathTransport(value: unknown): AppSharePathTransport {
  if (typeof value !== "string") return "unknown";
  return APP_SHARE_PATH_TRANSPORTS.find((candidate) => candidate === value) ?? "unknown";
}

/**
 * The reported route, or unknown. Anything outside the exact token set —
 * including a future token the UI does not understand — reads as no claim.
 */
function parsePathVia(value: unknown): AppSharePathVia {
  if (typeof value !== "string") return "unknown";
  return APP_SHARE_PATH_VIAS.find((candidate) => candidate === value) ?? "unknown";
}

/** A DERP region code: 1...32 lowercase alphanumerics or dashes. */
function parsePathRegion(value: unknown): string | null {
  return typeof value === "string" && /^[a-z0-9][a-z0-9-]{0,31}$/.test(value) ? value : null;
}

/**
 * A numeric peer endpoint: a numeric address with an optional port. IPv6
 * with a port must be bracketed (`[fd00::1]:41641`); a bare multi-colon
 * value is a portless IPv6 literal, never host:port guesswork.
 */
function isNumericEndpoint(value: unknown): value is string {
  if (typeof value !== "string" || value.length === 0 || value.length > 64) return false;
  if (value.startsWith("[")) {
    const close = value.indexOf("]");
    if (close < 0) return false;
    if (!isNumericAddress(value.slice(1, close))) return false;
    const rest = value.slice(close + 1);
    if (rest === "") return true;
    const port = /^:(\d{1,5})$/.exec(rest);
    return port !== null && Number(port[1]) >= 1 && Number(port[1]) <= 65_535;
  }
  const colons = value.match(/:/g)?.length ?? 0;
  if (colons === 0) return isNumericAddress(value);
  if (colons === 1) {
    const split = value.indexOf(":");
    const portText = value.slice(split + 1);
    if (!/^\d{1,5}$/.test(portText)) return false;
    const port = Number(portText);
    if (port < 1 || port > 65_535) return false;
    const host = value.slice(0, split);
    return host.indexOf(":") === -1 && isNumericAddress(host) && host.indexOf(".") !== -1;
  }
  return isNumericAddress(value);
}

/** A native measurement is a bounded non-negative number; nothing is inferred. */
function optionalMetric(value: unknown, max: number): number | null {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= max
    ? value
    : null;
}

/** Strict numeric IPv4/IPv6 literal; no host name, zone, port or token shape. */
function isNumericAddress(value: unknown): value is string {
  if (typeof value !== "string" || value.length === 0 || value.length > 45) return false;
  const ipv4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(value);
  if (ipv4) {
    return ipv4.slice(1).every((part) => {
      const octet = Number(part);
      return octet <= 255 && (part === "0" || !part.startsWith("0"));
    });
  }
  // IPv6: hex groups and at most one `::`, no zone, port or embedded IPv4 shorthand.
  if (!/^[0-9a-fA-F:]+$/.test(value) || !value.includes(":")) return false;
  // `::` stands for at least one zero group, so at most seven explicit groups
  // may surround it (exactly eight without it). Splitting on `::` refuses a
  // second compression, and a lone boundary colon leaves an empty group that
  // the group check rejects.
  const halves = value.split("::");
  if (halves.length > 2) return false;
  const groups = halves.flatMap((half) => (half === "" ? [] : half.split(":")));
  if (!groups.every((group) => /^[0-9a-fA-F]{1,4}$/.test(group))) return false;
  return halves.length === 1 ? groups.length === 8 : groups.length <= 7;
}

/**
 * The native path projection. Addresses survive only for the local path that
 * is actually in use; anything malformed becomes an explicit unknown. A stale
 * record is from a retired attempt, so it projects whole to unknown: its
 * kind, route, addresses and measured sample must never reach Settings
 * as if they described the current path.
 */
function parseAppSharePath(value: unknown): AppSharePathStatus {
  if (!isRecord(value)) return UNKNOWN_APP_SHARE_PATH;
  const stale = value.stale === true;
  if (stale) return { ...UNKNOWN_APP_SHARE_PATH, stale: true };
  const kind = parsePathKind(value.kind);
  const local = kind === "local";
  const localAddress = value.localAddress;
  const peerAddress = value.peerAddress;
  // The round trip and its age are one sample: neither half alone is ordered
  // evidence, so an invalid half drops the pair instead of showing a guess.
  const rttMs = optionalMetric(value.rttMs, MAX_RTT_MS);
  const sampleAgeMs = optionalMetric(value.sampleAgeMs, MAX_SAMPLE_AGE_MS);
  const hasSample = rttMs !== null && sampleAgeMs !== null;
  return {
    kind,
    interface: parsePathInterface(value.interface),
    localAddress: local && isNumericAddress(localAddress) ? localAddress : null,
    peerAddress: local && isNumericAddress(peerAddress) ? peerAddress : null,
    via: parsePathVia(value.via),
    region: parsePathRegion(value.region),
    peerEndpoint: isNumericEndpoint(value.peerEndpoint) ? value.peerEndpoint : null,
    tailnetAddress: isNumericAddress(value.tailnetAddress) ? value.tailnetAddress : null,
    stale,
    rttMs: hasSample ? rttMs : null,
    sampleAgeMs: hasSample ? sampleAgeMs : null,
    transport: hasSample ? parsePathTransport(value.transport) : "unknown",
  };
}

function parseRemovalMarker(value: unknown): RemovalMarker | null {
  return SIGNED_OUT_FAILURES.find((marker) => marker === value) ?? null;
}

function parseLogoutOutcome(value: unknown): NativeLogoutOutcome | null {
  if (!isRecord(value)) return null;
  const generation = optionalGeneration(value.generation);
  if (generation === null || generation === 0) return null;

  const { ok, completed, pending, state, failure, error, remoteRevoked } = value;
  const hasRemovalFields =
    state !== undefined || failure !== undefined || remoteRevoked !== undefined;
  if (pending === true && completed === undefined && !hasRemovalFields && error === undefined) {
    return ok === true ? { kind: "pending", generation } : null;
  }
  if (completed !== true || pending !== undefined) return null;
  if (ok === false && error === "logout-state" && !hasRemovalFields) {
    return { kind: "failed", generation };
  }

  const marker = parseRemovalMarker(failure);
  if (
    ok !== true ||
    error !== undefined ||
    state !== "stopped" ||
    marker === null ||
    typeof remoteRevoked !== "boolean" ||
    (marker === "signed-out" && !remoteRevoked) ||
    (marker === "remote-revocation-unconfirmed" && remoteRevoked)
  ) {
    return null;
  }
  return { kind: "removed", generation, removal: { marker, remoteRevoked } };
}

function parseReply(raw: string): ParsedReply | null {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(value) || typeof value.ok !== "boolean") return null;
  return {
    ok: value.ok,
    error: safeCode(value.error),
    state: parseAccountState(value.state),
    account: safeIdentityLabel(value.account),
    name: safeIdentityLabel(value.name),
    tailnet: safeIdentityLabel(value.tailnet),
    displayName: safeIdentityLabel(value.displayName),
    selfID: parseNodeID(value.selfID),
    accountSaved: optionalBoolean(value.accountSaved),
    autoStartConsent: optionalBoolean(value.autoStartConsent),
    canSignOut: optionalBoolean(value.canSignOut),
    signOutFailure: optionalCode(value.failure),
    generation: optionalGeneration(value.generation),
    logoutOutcome: parseLogoutOutcome(value),
    lastLogout: "lastLogout" in value ? parseLogoutOutcome(value.lastLogout) : undefined,
    path: parseAppSharePath(value.path),
  };
}

let signInSequence = 0;

/** Opaque, bounded owner token. It carries no URL, account or secret. */
function nextSignInRequestId(): string {
  signInSequence = (signInSequence + 1) % 1_000_000;
  return `signin-${Date.now().toString(36)}-${signInSequence.toString(36)}`;
}

/**
 * The native sign-in envelope is exactly `{ok:true,phase}` or
 * `{ok:false,error}`. Anything else, including a reply that adds a URL or any
 * other field, is refused whole so no login URL can reach JS state.
 */
function parseSignInReply(raw: string): AppShareSignInResult {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return { kind: "failed", code: "invalid-reply" };
  }
  if (!isRecord(value) || typeof value.ok !== "boolean") {
    return { kind: "failed", code: "invalid-reply" };
  }
  const keys = Object.keys(value).sort();
  if (value.ok) {
    if (keys.length !== 2 || keys[0] !== "ok" || keys[1] !== "phase") {
      return { kind: "failed", code: "invalid-reply" };
    }
    const phase = APP_SHARE_SIGN_IN_PHASES.find((candidate) => candidate === value.phase);
    return phase ? { kind: phase } : { kind: "failed", code: "invalid-reply" };
  }
  if (keys.length !== 2 || keys[0] !== "error" || keys[1] !== "ok") {
    return { kind: "failed", code: "invalid-reply" };
  }
  return { kind: "failed", code: safeCode(value.error) };
}

/** A saved account can survive Stop. The historical logout result does not describe the current account. */
export function accountStateOf(status: AppShareAccountStatus): AppShareAccountKind {
  if (status.state === "running" || status.state === "needsApproval") return "signed-in";
  if (status.account !== null) return "signed-in";
  // A reported tailnet is a login fact like the account label: it never
  // follows the link underlay, so a handover that drops the email must not
  // flip a signed-in account to unknown.
  if (status.tailnet !== null) return "signed-in";
  if (status.state === "needsLogin") return "signed-out";
  if (status.signOutFailure === "logout-state") return "unknown";
  if (status.accountSaved === true) return "signed-in";
  if (status.accountSaved === false) return "signed-out";
  if (status.lastLogout === undefined && parseRemovalMarker(status.signOutFailure))
    return "signed-out";
  return "unknown";
}

/** Whether a Sign Out control is honest: a signed-in account or a native retry. */
export function signOutAvailable(status: AppShareAccountStatus | null): boolean {
  if (!status) return false;
  return accountStateOf(status) === "signed-in" || status.canSignOut === true;
}

/**
 * The structured account identity for the Account row. One deterministic
 * formatter over the native identity fields only: it never reads the path,
 * the interface or any other underlay fact, so a Wi-Fi to cellular handover
 * cannot change how the same account renders. Each fact is null when native
 * reported nothing; what is shown for a null fact is the presentation's call.
 *
 * The device name prefers the display name over the bare name over the
 * stable node id, and the node id is only ever a fallback inside this triple:
 * the row never collapses to just the node id.
 */
export interface AppShareAccountIdentity {
  readonly login: string | null;
  readonly tailnet: string | null;
  readonly device: string | null;
}

export function formatAppShareAccountIdentity(
  status: Pick<AppShareAccountStatus, "account" | "tailnet" | "displayName" | "name" | "selfID">,
): AppShareAccountIdentity {
  return {
    login: status.account,
    tailnet: status.tailnet,
    device: status.displayName ?? status.name ?? status.selfID,
  };
}

/** A reported label that may stand as a fact: blanks and the literal placeholder Unknown do not. */
function presentLabel(value: string | null): string | null {
  if (value === null) return null;
  const label = value.trim();
  return label.length === 0 || label.toLowerCase() === "unknown" ? null : label;
}

/**
 * Platform host tokens native sometimes reports as a device name. The product
 * spelling is a generic device label, never a better label's replacement.
 */
const GENERIC_DEVICE_LABELS: Readonly<Record<string, string>> = {
  iphone: "iPhone",
  ipad: "iPad",
  ipod: "iPod",
  android: "Android",
};

/**
 * The engine names this installation `appshare-<role>-<label>-<16 hex>`. That
 * is an identifier carrying the installation suffix, never a display name:
 * it must not reach the row or mask the safe label reported beside it.
 */
const GENERATED_HOSTNAME =
  /^appshare-(?:mac|ipad|android)-(?:[a-z0-9](?:[a-z0-9-]{0,26}[a-z0-9])?-)?[0-9a-f]{16}$/;

export interface AppShareAccountPresentation {
  readonly login: string | null;
  readonly tailnet: string | null;
  readonly device: string | null;
}

/**
 * The Account row's identity, resolved for presentation only. Placeholders, a
 * node id and a generic host token are settled here so the row never shows
 * "Unknown", an orphan separator or an identifier as a person or device. It
 * reads no path or underlay fact, and requests no permission or profile.
 */
export function presentAppShareAccount(
  status: Pick<AppShareAccountStatus, "account" | "tailnet" | "displayName" | "name" | "selfID">,
): AppShareAccountPresentation {
  const identity = formatAppShareAccountIdentity(status);
  const login = presentLabel(identity.login);
  const reportedTailnet = presentLabel(identity.tailnet);
  // One fact said twice is one part: no `a · a`, and no separator without a second part.
  const tailnet = reportedTailnet === login ? null : reportedTailnet;
  // A node id is the stable identifier behind a device, never its visible name.
  const named = [presentLabel(status.displayName), presentLabel(status.name)].filter(
    (label): label is string =>
      label !== null && label !== status.selfID && !GENERATED_HOSTNAME.test(label),
  );
  // A generic host token never masks a better label; alone it becomes the
  // product spelling ("iPhone") instead of a lowercase host name.
  const device =
    named.find((label) => GENERIC_DEVICE_LABELS[label] === undefined) ?? named[0] ?? null;
  return {
    login,
    tailnet,
    device: device === null ? null : (GENERIC_DEVICE_LABELS[device] ?? device),
  };
}

export interface AppSharePathPresentation {
  /** The record is stale or its sample expired: nothing observed survives. */
  readonly unconfirmed: boolean;
  readonly kind: AppSharePathKind;
  readonly via: AppSharePathVia;
  readonly region: string | null;
  /** null when native reported no interface for this path. */
  readonly interface: AppSharePathInterface | null;
  readonly localAddress: string | null;
  readonly peerAddress: string | null;
  readonly tailnetAddress: string | null;
  readonly peerEndpoint: string | null;
  readonly rttMs: number | null;
  readonly sampleAgeMs: number | null;
  readonly transport: AppSharePathTransport;
  /** Whether any observed detail beyond the route itself is present. */
  readonly hasDetails: boolean;
}

/**
 * The path card's facts from the newest accepted read. A stale record or an
 * expired sample is dropped whole: no kind, route, region, interface,
 * address, endpoint, measurement or transport survives it, so no row can
 * resurrect a retired value. Absent facts are null, never the string Unknown.
 */
export function presentAppSharePath(
  path: AppSharePathStatus,
  expired = false,
): AppSharePathPresentation {
  const agedOut = path.sampleAgeMs !== null && path.sampleAgeMs > APP_SHARE_SAMPLE_FRESH_MS;
  if (path.stale || expired || agedOut) {
    return {
      unconfirmed: true,
      kind: "unknown",
      via: "unknown",
      region: null,
      interface: null,
      localAddress: null,
      peerAddress: null,
      tailnetAddress: null,
      peerEndpoint: null,
      rttMs: null,
      sampleAgeMs: null,
      transport: "unknown",
      hasDetails: false,
    };
  }
  const local = path.kind === "local";
  const pathInterface = path.interface === "unknown" ? null : path.interface;
  const localAddress = local ? path.localAddress : null;
  const peerAddress = local ? path.peerAddress : null;
  // A round trip and its age are one sample: neither half alone is shown.
  const hasSample = path.rttMs !== null && path.sampleAgeMs !== null;
  return {
    unconfirmed: false,
    kind: path.kind,
    via: path.via,
    region: path.region,
    interface: pathInterface,
    localAddress,
    peerAddress,
    tailnetAddress: path.tailnetAddress,
    peerEndpoint: path.peerEndpoint,
    rttMs: hasSample ? path.rttMs : null,
    sampleAgeMs: hasSample ? path.sampleAgeMs : null,
    transport: hasSample ? path.transport : "unknown",
    hasDetails:
      pathInterface !== null ||
      localAddress !== null ||
      peerAddress !== null ||
      path.tailnetAddress !== null ||
      path.peerEndpoint !== null ||
      hasSample,
  };
}

async function callNative(
  native: AppShareNetworkNative,
  request: AppShareManagementRequest,
): Promise<ParsedReply | null> {
  if (typeof native.call !== "function") return null;
  try {
    // Exactly the op: no role, directory or secret is ever added here.
    return parseReply(await native.call(JSON.stringify(request)));
  } catch {
    return null;
  }
}

function statusFromReply(reply: ParsedReply): AppShareAccountStatus {
  return {
    state: reply.state,
    account: reply.account,
    name: reply.name,
    tailnet: reply.tailnet,
    displayName: reply.displayName,
    selfID: reply.selfID,
    accountSaved: reply.accountSaved,
    autoStartConsent: reply.autoStartConsent,
    canSignOut: reply.canSignOut,
    signOutFailure: reply.signOutFailure,
    generation: reply.generation,
    lastLogout: reply.lastLogout,
    path: reply.path,
  };
}

/**
 * Builds the management seam over a *current* native resolver, so a module
 * that appears or disappears between calls is never served from a stale
 * capture.
 */
export function createAppShareNetworkManagement(
  resolveNative: () => AppShareNetworkNative | undefined,
): AppShareNetworkManagement {
  const isAvailable = () => typeof resolveNative()?.call === "function";

  const readStatus = async (): Promise<AppShareStatusRead> => {
    const native = resolveNative();
    if (typeof native?.call !== "function") return { kind: "unavailable" };
    const reply = await callNative(native, { op: "status" });
    if (!reply) return { kind: "failed", code: "invalid-reply" };
    if (!reply.ok) {
      return reply.error === "unsupported-os"
        ? { kind: "unavailable" }
        : { kind: "failed", code: reply.error };
    }
    return { kind: "status", status: statusFromReply(reply) };
  };

  const signOut = async (): Promise<AppShareSignOutResult> => {
    const native = resolveNative();
    if (typeof native?.call !== "function") return { kind: "unavailable" };
    const acknowledgement = await callNative(native, { op: "logout" });
    if (!acknowledgement) return { kind: "failed", code: "invalid-reply", status: null };
    if (!acknowledgement.ok && acknowledgement.error === "unsupported-os") {
      return { kind: "unavailable" };
    }

    const read = await readStatus();
    if (read.kind === "unavailable") return { kind: "unavailable" };
    const status = read.kind === "status" ? read.status : null;
    const ticket = acknowledgement.generation === 0 ? null : acknowledgement.generation;
    const recovery = recoverPendingSignOut(ticket, read);
    if (recovery.kind === "superseded" && recovery.status.lastLogout) return recovery;
    if (!acknowledgement.ok) {
      return { kind: "failed", code: acknowledgement.error, status };
    }

    const outcome = acknowledgement.logoutOutcome;
    if (outcome?.kind === "removed" && status && status.lastLogout === undefined) {
      return { kind: "signed-out", status, removal: outcome.removal };
    }

    switch (recovery.kind) {
      case "confirmed":
        return { kind: "signed-out", status: recovery.status, removal: recovery.removal };
      case "failed":
        return { kind: "failed", code: "logout-state", status: recovery.status };
      case "superseded":
      case "unconfirmed":
        return { kind: "not-signed-out", status: recovery.status };
      default:
        return { kind: "pending", generation: ticket, status };
    }
  };

  /**
   * One explicit sign-in. JS generates only the opaque owner ID and never a
   * URL; native starts the node, reads the one-shot login URL itself and opens
   * the system browser only while this exact request is live and foreground.
   * Cancel ends this request; a late native reply settles `cancelled`.
   */
  const beginSignIn = (): AppShareSignInAttempt => {
    const native = resolveNative();
    const requestId = nextSignInRequestId();
    let cancelled = false;
    const cancel = () => {
      if (cancelled) return;
      cancelled = true;
      try {
        native?.cancelSignIn?.(requestId);
      } catch {
        // The native attempt is already retired by its own owner check.
      }
    };
    const result = (async (): Promise<AppShareSignInResult> => {
      if (typeof native?.signIn !== "function" || typeof native.cancelSignIn !== "function")
        return { kind: "unavailable" };
      let raw: string;
      try {
        raw = await native.signIn(requestId);
      } catch {
        return cancelled ? { kind: "cancelled" } : { kind: "failed", code: "native-error" };
      }
      // A native handoff that lands after Cancel never speaks for it.
      if (cancelled) return { kind: "cancelled" };
      return parseSignInReply(raw);
    })();
    return { requestId, result, cancel };
  };

  const stop = async (): Promise<AppShareStopResult> => {
    const native = resolveNative();
    if (typeof native?.call !== "function") return { kind: "unavailable" };
    const reply = await callNative(native, { op: "stop" });
    const observed = await callNative(native, { op: "status" });
    const status = observed?.ok ? statusFromReply(observed) : null;
    if (!reply) return { kind: "failed", code: "invalid-reply", status };
    if (!reply.ok) {
      return reply.error === "unsupported-os"
        ? { kind: "unavailable" }
        : { kind: "failed", code: reply.error, status };
    }
    return status?.state === "stopped"
      ? { kind: "stopped", status }
      : { kind: "failed", code: "stop-unconfirmed", status };
  };

  return {
    isAvailable,
    readStatus,
    get beginSignIn() {
      const native = resolveNative();
      return typeof native?.signIn === "function" && typeof native.cancelSignIn === "function"
        ? beginSignIn
        : undefined;
    },
    stop,
    signOut,
    subscribeStatus: (listener: () => void) => {
      const noop = () => {};
      let native: AppShareNetworkNative | undefined;
      try {
        native = resolveNative();
        if (typeof native?.addListener !== "function") return noop;
        const subscription = native.addListener(APP_SHARE_STATUS_EVENT, listener);
        if (typeof subscription === "function") return subscription;
        if (subscription && typeof subscription.remove === "function") {
          return () => {
            try {
              subscription.remove();
            } catch {
              // The Expo context may already be gone on teardown.
            }
          };
        }
        return noop;
      } catch {
        return noop;
      }
    },
  };
}

export type PendingSignOutRecovery =
  | { readonly kind: "unavailable" }
  | { readonly kind: "unreadable" }
  | {
      readonly kind: "confirmed";
      readonly status: AppShareAccountStatus;
      readonly removal: LogoutRemoval;
    }
  | { readonly kind: "failed"; readonly status: AppShareAccountStatus }
  | { readonly kind: "superseded"; readonly status: AppShareAccountStatus }
  /** A ticketless acknowledgement can never be correlated; the request is settled, not claimed. */
  | { readonly kind: "unconfirmed"; readonly status: AppShareAccountStatus }
  | { readonly kind: "waiting"; readonly status: AppShareAccountStatus };

/**
 * A recorded logout controls attribution whenever the field is present.
 * Older payloads correlate with the lifecycle marker at the exact generation.
 */
export function recoverPendingSignOut(
  generation: number | null,
  read: AppShareStatusRead,
): PendingSignOutRecovery {
  if (read.kind === "unavailable") return { kind: "unavailable" };
  if (read.kind === "failed") return { kind: "unreadable" };
  const status = read.status;
  if (generation === null) return { kind: "unconfirmed", status };
  const outcome = status.lastLogout;
  if (outcome !== undefined) {
    if (outcome && outcome.generation > generation) return { kind: "superseded", status };
    if (outcome && outcome.generation === generation) {
      if (outcome.kind === "removed")
        return { kind: "confirmed", status, removal: outcome.removal };
      if (outcome.kind === "failed") return { kind: "failed", status };
    }
    return { kind: "waiting", status };
  }
  if (status.generation !== null) {
    if (status.generation > generation) return { kind: "superseded", status };
    if (status.generation === generation) {
      const marker = parseRemovalMarker(status.signOutFailure);
      if (marker) return { kind: "confirmed", status, removal: { marker, remoteRevoked: null } };
      if (status.signOutFailure === "logout-state") return { kind: "failed", status };
    }
  }
  return { kind: "waiting", status };
}
