import type { ComponentType, Ref } from "react";
import { Platform, type ViewProps } from "react-native";
import { requireNativeView, requireOptionalNativeModule } from "expo";

export type Row = Readonly<{
  macId: string; name: string; source: "wifi" | "network" | "legacy";
  state: "saved" | "re-pair-required"; revision: string;
  /** The saved record's own Network peer, for exact presence matching. Never a name. */
  peer?: string;
}>;
export type Snapshot = { status: "ready"; rows: Row[] } |
  { status: "locked" | "unreadable" | "unavailable" };
export type Copy = Readonly<Record<"choose" | "unverified" | "scan" | "cancel" |
  "permission" | "compare" | "accept" | "decline" | "waiting" | "discovering" | "unconfirmed", string>>;
type Request = { anchorTag: number; mountToken: string; requestId: string; copy: Copy };
const failures = ["local-denied", "no-wifi", "none", "ambiguous", "camera-denied",
  "camera-restricted", "camera-unavailable", "wrong-code", "expired", "declined", "busy", "locked",
  "unavailable", "unconfirmed", "duplicate", "re-pair-required", "route-lost"] as const;
export type Failure = typeof failures[number];
type Result = { status: "saved"; macId: string } | { status: "cancelled" } |
  { status: "failed"; code: Failure };
type Removal = { status: "forgotten" | "stale" | "managed-elsewhere" | "storage-failure" };
type LocalNetworkAccess = "granted" | "denied" | "unknown";
/** Debug builds only: pair with the loopback test Mac behind a pasted home QR. */
export type DebugPairResult =
  | { status: "saved"; macId: string }
  | { status: "failed"; code: string };
export interface Home {
  localNetworkAccess?(): LocalNetworkAccess;
  isHomePairingAvailable(): boolean;
  presentHomePairing(request: Request): Promise<Result>;
  cancelHomePairing(requestId: string): void;
  listHomeMacs(): Promise<Snapshot>;
  forgetHomeMac(macId: string, revision: string): Promise<Removal>;
  /** Present only in a Debug native build (r13 fake-Mac lane). */
  debugPairTestMac?(link: string): Promise<DebugPairResult>;
  debugForgetTestMac?(): void;
}
const apple = Platform.OS === "ios";
const android = Platform.OS === "android";
function shape(x: unknown, keys: string): x is Record<string, unknown> {
  if (!x || typeof x !== "object" || Array.isArray(x)) return false;
  const fields = keys.split(" ");
  return Object.keys(x).length === fields.length && fields.every(k => Object.hasOwn(x, k));
}
const id = (x: unknown): x is string => typeof x === "string" && /^[0-9A-HJKMNP-TV-Z]{16}$/.test(x);
const token = (x: unknown): x is string => typeof x === "string" && /^[A-Za-z0-9_-]{1,96}$/.test(x);
// A stable Network peer ID, the same alphabet the engine dials. It is an
// identity, never a label: no whitespace, address punctuation or secret shape.
const peerID = (x: unknown): x is string => typeof x === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(x);
const clean = (x: unknown, max: number): x is string => typeof x === "string" &&
  x.length <= max && x.trim().length > 0 && !/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(x);
export function isPairingAnchorTag(x: unknown): x is number {
  return typeof x === "number" && Number.isInteger(x) && x > 0 && x <= 2147483647;
}
const rowFields = ["macId", "name", "source", "state", "revision"] as const;
function row(x: unknown): x is Row {
  if (!x || typeof x !== "object" || Array.isArray(x)) return false;
  const keys = Object.keys(x);
  if (!keys.every(k => k === "peer" || (rowFields as readonly string[]).includes(k)) ||
      !rowFields.every(k => Object.hasOwn(x, k))) return false;
  const r = x as Record<string, unknown>;
  return id(r.macId) && clean(r.name, 64) && token(r.revision) &&
    (r.source === "wifi" || (apple && (r.source === "network" || r.source === "legacy"))) &&
    (r.state === "saved" || r.state === "re-pair-required") &&
    // A peer belongs to a saved Network record; anything else exposes none.
    (r.peer === undefined || (r.source === "network" && peerID(r.peer)));
}

type AnchorProps = ViewProps & { readonly ref?: Ref<unknown> };
const moduleName = apple ? "AppShareNetwork" : "AppShareHome";
export const unsupportedAndroid = android && !(Number(Platform.Version) >= 34);

function resolveModule() {
  if (!apple && (!android || unsupportedAndroid)) return null;
  try {
    return requireOptionalNativeModule<Home>(moduleName);
  } catch {
    return null;
  }
}

const raw = resolveModule();

export function readLocalNetworkAccess(): LocalNetworkAccess {
  if (!android) return "unknown";
  try {
    const value = raw?.localNetworkAccess?.();
    return value === "granted" || value === "denied" ? value : "unknown";
  } catch {
    return "unknown";
  }
}

function resolveAnchor(): ComponentType<AnchorProps> | null {
  try {
    if (!raw || !globalThis.expo?.getViewConfig?.(moduleName, "PairingAnchor")) return null;
    return requireNativeView<AnchorProps>(moduleName, "PairingAnchor");
  } catch {
    return null;
  }
}

export const PairingAnchor = resolveAnchor();

function available() {
  try {
    return PairingAnchor !== null && raw !== null &&
      typeof raw.presentHomePairing === "function" &&
      typeof raw.cancelHomePairing === "function" &&
      typeof raw.listHomeMacs === "function" &&
      typeof raw.forgetHomeMac === "function" &&
      raw.isHomePairingAvailable() === true;
  } catch {
    return false;
  }
}

export const home: Home = {
    isHomePairingAvailable: available,
    async presentHomePairing(input) {
      if (!raw || !available() || !shape(input, "anchorTag mountToken requestId copy") ||
          !isPairingAnchorTag(input.anchorTag) || !token(input.mountToken) || !token(input.requestId) ||
          !shape(input.copy, "choose unverified scan cancel permission compare accept decline waiting discovering unconfirmed") ||
          !Object.values(input.copy).every(v => clean(v, 256))) {
        return {status:"failed",code:"unavailable"};
      }
      try {
        const r = await raw.presentHomePairing(input);
        if (shape(r, "status macId") && r.status === "saved" && id(r.macId)) return r;
        if (shape(r, "status") && r.status === "cancelled") return r;
        if (shape(r, "status code") && r.status === "failed" && failures.includes(r.code)) return r;
      } catch { /* No exception text crosses into the UI. */ }
      return {status:"failed",code:"unconfirmed"};
    },
    cancelHomePairing(requestId) {
      try { if (token(requestId)) raw?.cancelHomePairing(requestId); } catch {}
    },
    async listHomeMacs() {
      try {
        if (!raw?.listHomeMacs) return {status:"unavailable"};
        const s = await raw.listHomeMacs();
        if (shape(s,"status") && (s.status === "locked" || s.status === "unavailable" ||
            s.status === "unreadable")) return s;
        if (shape(s,"status rows") && s.status === "ready" && Array.isArray(s.rows) &&
            s.rows.length <= (apple ? 48 : 16) && Array.from(s.rows).every(row) &&
            s.rows.filter(r => r.source === "wifi").length <= 16 &&
            new Set(s.rows.map(r => r.macId)).size === s.rows.length &&
            new Set(s.rows.map(r => r.revision)).size === s.rows.length) {
          return {status:"ready",rows:s.rows.map(r => Object.freeze({...r}))};
        }
      } catch {}
      return {status:"unreadable"};
    },
    async forgetHomeMac(macId, revision) {
      try {
        if (raw && id(macId) && token(revision)) {
          const r = await raw.forgetHomeMac(macId,revision);
          if (shape(r,"status") && ["forgotten","stale","managed-elsewhere","storage-failure"].includes(r.status)) return r;
        }
      } catch {}
      return {status:"storage-failure"};
    }
  };

/** Debug native builds only (r13 fake-Mac lane): the loopback test-Mac entry. */
export const debugTestMac = {
  available(): boolean {
    return typeof raw?.debugPairTestMac === "function";
  },
  async pair(link: string): Promise<DebugPairResult> {
    try {
      const r = await raw?.debugPairTestMac?.(link);
      if (shape(r, "status macId") && r.status === "saved" && id(r.macId)) return r;
      if (shape(r, "status code") && r.status === "failed" && typeof r.code === "string") return r;
    } catch {}
    return { status: "failed", code: "unconfirmed" };
  },
  forget() {
    try { raw?.debugForgetTestMac?.(); } catch {}
  },
};
