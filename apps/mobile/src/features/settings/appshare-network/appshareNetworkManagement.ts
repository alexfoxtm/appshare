/**
 * The settings-local AppShare Network account seam.
 *
 * Only the engine management operations the native module allows are sent,
 * and each request is exactly `{ op }`: no directory, role, port, peer,
 * handle or pairing secret is ever chosen in JavaScript. The native side
 * builds the canonical request with its own state directory and role.
 *
 * A logout acknowledgement is not proof of sign-out. The account state is
 * always reread from `status`, and a completed removal is correlated by the
 * native generation. The saved Mac list is never touched here: signing out
 * removes the phone's sign-in, not its paired Macs.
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
      /** A newer native generation owns the state; the old ticket is spent. */
      readonly superseded: boolean;
    }
  | { readonly kind: "signed-out"; readonly status: AppShareAccountStatus }
  /** The request finished but no terminal removal is attributable to it. */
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
  readonly accountSaved: boolean | null;
  readonly autoStartConsent: boolean | null;
  readonly canSignOut: boolean | null;
  readonly signOutFailure: string | null;
  readonly generation: number | null;
  readonly completed: boolean;
  readonly pending: boolean;
}

/** Terminal native markers that mean the saved sign-in was removed locally. */
const SIGNED_OUT_FAILURES: ReadonlySet<string> = new Set([
  "signed-out",
  "remote-revocation-unconfirmed",
  "logout-preference",
]);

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
    accountSaved: optionalBoolean(value.accountSaved),
    autoStartConsent: optionalBoolean(value.autoStartConsent),
    canSignOut: optionalBoolean(value.canSignOut),
    signOutFailure: optionalCode(value.failure),
    generation: optionalGeneration(value.generation),
    completed: value.completed === true,
    pending: value.pending === true,
  };
}

/** Terminal native markers that mean the saved sign-in was removed locally. */
function isTerminalRemoval(failure: string | null): boolean {
  return failure !== null && SIGNED_OUT_FAILURES.has(failure);
}

/**
 * A stopped or backgrounded node is not a signed-out node. Only a native
 * terminal marker may claim a local sign-out; a saved account survives a
 * stopped state, and a failed removal leaves the account state unknown while
 * `canSignOut` offers the retry. Platforms that report no local presence
 * (Apple) stay unknown for an ambiguous stopped reply.
 */
export function accountStateOf(status: AppShareAccountStatus): AppShareAccountKind {
  if (isTerminalRemoval(status.signOutFailure)) return "signed-out";
  if (status.state === "running" || status.state === "needsApproval") return "signed-in";
  if (status.account !== null) return "signed-in";
  if (status.state === "needsLogin") return "signed-out";
  if (status.signOutFailure === "logout-state") return "unknown";
  if (status.accountSaved === true) return "signed-in";
  if (status.accountSaved === false) return "signed-out";
  return "unknown";
}

/** Whether a Sign Out control is honest: a signed-in account or a native retry. */
export function signOutAvailable(status: AppShareAccountStatus | null): boolean {
  if (!status) return false;
  return accountStateOf(status) === "signed-in" || status.canSignOut === true;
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
    accountSaved: reply.accountSaved,
    autoStartConsent: reply.autoStartConsent,
    canSignOut: reply.canSignOut,
    signOutFailure: reply.signOutFailure,
    generation: reply.generation,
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
    if (!acknowledgement.ok) {
      if (acknowledgement.error === "unsupported-os") return { kind: "unavailable" };
      const read = await readStatus();
      // Keep an unavailable reread unavailable instead of collapsing it to a
      // null status, so the page can settle straight to Unavailable.
      if (read.kind === "unavailable") return { kind: "unavailable" };
      return {
        kind: "failed",
        code: acknowledgement.error,
        status: read.kind === "status" ? read.status : null,
      };
    }

    const read = await readStatus();
    const status = read.kind === "status" ? read.status : null;
    const ticket = acknowledgement.generation;
    if (ticket !== null && status !== null && status.generation !== null) {
      if (status.generation > ticket) {
        // A newer operation owns the state. Never credit it to this request,
        // even when it says needsLogin or stopped.
        return { kind: "not-signed-out", status };
      }
      if (status.generation === ticket) {
        if (isTerminalRemoval(status.signOutFailure)) return { kind: "signed-out", status };
        if (status.signOutFailure === "logout-state") {
          return { kind: "failed", code: "logout-state", status };
        }
      }
    }

    // Apple answers only {ok}, and Android can time out: a bare
    // acknowledgement is never completion evidence.
    if (read.kind === "unavailable") return { kind: "unavailable" };
    if (ticket === null) {
      return status
        ? { kind: "not-signed-out", status }
        : { kind: "pending", generation: null, status: null, superseded: false };
    }
    return { kind: "pending", generation: ticket, status, superseded: false };
  };

  return { isAvailable, readStatus, signOut };
}

export type PendingSignOutRecovery =
  | { readonly kind: "unavailable" }
  | { readonly kind: "unreadable" }
  | { readonly kind: "confirmed"; readonly status: AppShareAccountStatus }
  | { readonly kind: "failed"; readonly status: AppShareAccountStatus }
  | { readonly kind: "superseded"; readonly status: AppShareAccountStatus }
  /** A ticketless acknowledgement can never be correlated; the request is settled, not claimed. */
  | { readonly kind: "unconfirmed"; readonly status: AppShareAccountStatus }
  | { readonly kind: "waiting"; readonly status: AppShareAccountStatus };

/**
 * Resolves a retained logout ticket against a status read. Only terminal
 * evidence at the exact generation confirms or fails it; a newer generation
 * is reported as superseded (authoritative, but not this request's success)
 * and anything else keeps waiting. `needsLogin` alone never confirms. A
 * ticketless acknowledgement (Apple's bare `{ok}`) settles as unconfirmed on
 * any readable status, because no generation can attribute the outcome to it.
 */
export function recoverPendingSignOut(
  generation: number | null,
  read: AppShareStatusRead,
): PendingSignOutRecovery {
  if (read.kind === "unavailable") return { kind: "unavailable" };
  if (read.kind === "failed") return { kind: "unreadable" };
  const status = read.status;
  if (generation === null) return { kind: "unconfirmed", status };
  if (status.generation !== null) {
    if (status.generation > generation) return { kind: "superseded", status };
    if (status.generation === generation) {
      if (isTerminalRemoval(status.signOutFailure)) return { kind: "confirmed", status };
      if (status.signOutFailure === "logout-state") return { kind: "failed", status };
    }
  }
  return { kind: "waiting", status };
}
