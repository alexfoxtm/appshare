/**
 * The settings-local AppShare Network account seam.
 *
 * Only the engine management operations the native module allows are sent,
 * and each request is exactly `{ op }`: no directory, role, port, peer,
 * handle or pairing secret is ever chosen in JavaScript. The native side
 * builds the canonical request with its own state directory and role.
 *
 * A logout acknowledgement is not proof of sign-out. The account state is
 * always reread from `status`, and the saved Mac list is never touched here:
 * signing out removes the phone's sign-in, not its paired Macs.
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

export interface AppShareAccountStatus {
  readonly state: AppShareAccountState | null;
  readonly account: string | null;
  readonly name: string | null;
}

export type AppShareAccountKind = "signed-in" | "signed-out" | "unknown";

/** The native module surface this page uses: one JSON call, nothing else. */
export interface AppShareNetworkNative {
  readonly call?: (request: string) => Promise<string>;
}

export type AppShareManagementRequest = { readonly op: "status" } | { readonly op: "logout" };

export type AppShareStatusRead =
  | { readonly kind: "unavailable" }
  | { readonly kind: "failed"; readonly code: string }
  | { readonly kind: "status"; readonly status: AppShareAccountStatus };

export type AppShareSignOutResult =
  | { readonly kind: "unavailable" }
  | { readonly kind: "failed"; readonly code: string }
  | { readonly kind: "signed-out"; readonly status: AppShareAccountStatus }
  /** The acknowledgement arrived but `status` does not (yet) say signed out. */
  | { readonly kind: "not-signed-out"; readonly status: AppShareAccountStatus };

export interface AppShareNetworkManagement {
  readonly isAvailable: () => boolean;
  readonly readStatus: () => Promise<AppShareStatusRead>;
  readonly signOut: () => Promise<AppShareSignOutResult>;
}

interface ParsedReply {
  readonly ok: boolean;
  readonly error: string;
  readonly state: AppShareAccountState | null;
  readonly account: string | null;
  readonly name: string | null;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Labels come from the native projection; still bound them before display. */
function safeLabel(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 && trimmed.length <= 128 ? trimmed : null;
}

/** Backend text never reaches the UI: only a short safe code shape survives. */
function safeCode(value: unknown): string {
  return typeof value === "string" && /^[a-z][a-z0-9-]{0,40}$/.test(value) ? value : "unknown";
}

function parseAccountState(value: unknown): AppShareAccountState | null {
  if (typeof value !== "string") return null;
  return APP_SHARE_ACCOUNT_STATES.find((candidate) => candidate === value) ?? null;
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
    account: safeLabel(value.account),
    name: safeLabel(value.name),
  };
}

/**
 * Signed-in means the node is serving an account, or a known account survives
 * an error. `needsLogin`/`stopped` without an account are signed out.
 */
export function accountStateOf(status: AppShareAccountStatus): AppShareAccountKind {
  if (status.state === "running" || status.state === "needsApproval") return "signed-in";
  if (status.state === "needsLogin" || status.state === "stopped") return "signed-out";
  if (status.account !== null) return "signed-in";
  return "unknown";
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
    if (!reply.ok) return { kind: "failed", code: reply.error };
    return {
      kind: "status",
      status: { state: reply.state, account: reply.account, name: reply.name },
    };
  };

  const signOut = async (): Promise<AppShareSignOutResult> => {
    const native = resolveNative();
    if (typeof native?.call !== "function") return { kind: "unavailable" };
    const acknowledgement = await callNative(native, { op: "logout" });
    if (!acknowledgement) return { kind: "failed", code: "invalid-reply" };
    if (!acknowledgement.ok) return { kind: "failed", code: acknowledgement.error };
    // The acknowledgement only says the engine accepted the request. The
    // authoritative account state decides what the page may claim.
    const reread = await readStatus();
    if (reread.kind !== "status") {
      return { kind: "failed", code: reread.kind === "failed" ? reread.code : "unavailable" };
    }
    return accountStateOf(reread.status) === "signed-out"
      ? { kind: "signed-out", status: reread.status }
      : { kind: "not-signed-out", status: reread.status };
  };

  return { isAvailable, readStatus, signOut };
}
