import * as Cause from "effect/Cause";
import * as Context from "effect/Context";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Base64Url from "effect/encoding/Base64Url";
import * as Layer from "effect/Layer";
import * as Queue from "effect/Queue";
import * as Result from "effect/Result";
import type * as Scope from "effect/Scope";
import * as Schema from "effect/Schema";
import * as Stream from "effect/Stream";

/**
 * The AppShare embedded network seam.
 *
 * The fork no longer opens a socket to the upstream T3 server. It reaches the
 * Mac through AppShare's embedded node, whose native bridge exposes the small
 * synchronous JSON ABI documented in network/CONTRACT.md. This module is the
 * TypeScript edge of that ABI: it parses the reply envelope once and hands the
 * typed result to the connection driver.
 */

export const AppShareState = Schema.Literals([
  "stopped",
  "starting",
  "needsLogin",
  "needsApproval",
  "running",
  "error",
]);
export type AppShareState = typeof AppShareState.Type;

export const AppShareRole = Schema.Literals(["mac", "ipad", "android"]);
export type AppShareRole = typeof AppShareRole.Type;

export type AppShareRequest =
  | {
      readonly op: "start";
      readonly dir: string;
      readonly role: AppShareRole;
      readonly displayName?: string;
    }
  | { readonly op: "status" }
  | { readonly op: "login" }
  | { readonly op: "serve"; readonly port: number }
  | {
      readonly op: "claimIngress";
      readonly port: number;
      readonly sourcePort: number;
      readonly generation: string;
    }
  | { readonly op: "dial"; readonly peer: string }
  | { readonly op: "close"; readonly handle: string }
  | { readonly op: "unserve" }
  | { readonly op: "stop" }
  | { readonly op: "logout"; readonly dir: string; readonly role: AppShareRole };

export interface AppSharePeer {
  readonly id: string;
  readonly name: string;
  readonly online: boolean;
}

export interface AppShareStatus {
  readonly ok: true;
  readonly state: AppShareState;
  readonly peers: ReadonlyArray<AppSharePeer>;
  readonly name?: string;
  readonly displayName?: string;
  readonly selfID?: string;
  readonly account?: string;
  readonly authURL?: string;
}

/**
 * A one-client loopback bridge to the Mac. The proof is presented before
 * AppShare TLS and is consumed locally by the bridge, so it never reaches the
 * Mac. Close the handle when the session ends.
 */
export interface AppShareDial {
  readonly ok: true;
  readonly port: number;
  readonly handle: string;
  /** 64 hex characters: 32 proof bytes. */
  readonly token: string;
}

export interface AppShareOk {
  readonly ok: true;
}

export type AppShareReply = AppShareStatus | AppShareDial | AppShareOk;

/** The native side of the seam: `appshare_net_call` (or `NativeNode.call` on Android). */
export interface AppShareBridge {
  /** Sends one JSON request and returns the raw JSON reply. */
  readonly call: (request: AppShareRequest) => Promise<string>;
}

/**
 * The fork's native session surface. It sits on top of `dial`: the module
 * presents the decoded proof, runs AppShare TLS to the Mac's pinned key and
 * exchanges the session's messages. No upstream WebSocket is involved.
 */
export interface AppShareNativeSession {
  readonly open: (request: string) => Promise<string>;
  readonly request: (session: string, request: string) => Promise<string>;
  readonly subscribe: (
    session: string,
    request: string,
    listener: (event: string) => void,
  ) => () => void;
  readonly close: (session: string) => Promise<string>;
  /** Session-level terminal signal, including EOF with no subscription. */
  readonly onClosed?: (session: string, listener: () => void) => () => void;
}

/** Plain, non-secret copy for the native pairing screen. Native keeps its own defaults for keys it does not get. */
export type AppSharePairingCopy = Readonly<Record<string, string>>;

/**
 * What JS may send to the native pairing screen. The caller never sends the QR
 * payload, the comparison code or an answer: the screen owns all of them.
 */
export interface AppSharePairingOptions {
  readonly selectedPeer?: string;
  readonly copy?: AppSharePairingCopy;
}

/**
 * AppShare pairing: the native screen scans the Mac's code, shows the
 * six-digit comparison and takes the person's answer. JS receives only the
 * safe projected envelope or a safe error code.
 */
export interface AppShareNativePairing {
  /** Configuration only, no camera or prompt. Absent, false or throwing means unavailable. */
  readonly isPairingAvailable?: () => boolean;
  /** Presents the native screen. Resolves the safe envelope or a safe code as JSON. */
  readonly scanAndPair?: (options?: AppSharePairingOptions) => Promise<string>;
}

/** The engine object a native module exposes before JSON encoding is applied. */
export interface AppShareNativeModule extends AppShareNativePairing {
  readonly call?: (request: string) => Promise<string>;
}

/**
 * Whether this build can present the native pairing screen. Both the entry
 * point and the configuration switch must be present; a switch that is false
 * or throws is unavailable. This never probes the camera.
 */
export const pairingAvailable = (native: AppShareNativePairing | undefined): boolean => {
  if (
    typeof native?.scanAndPair !== "function" ||
    typeof native.isPairingAvailable !== "function"
  ) {
    return false;
  }
  try {
    return native.isPairingAvailable() === true;
  } catch {
    return false;
  }
};

/**
 * An AppShare QR offer or deep link (`appshare://network-pair?…`, on any app
 * channel scheme). It carries the one-use pairing secret, so JS refuses it
 * instead of forwarding, saving or logging it: pairing happens only inside the
 * native scan screen.
 */
export const isNetworkPairUrl = (value: string): boolean => {
  try {
    const url = new URL(value.trim());
    // The same channel schemes `readPairingAppLink` accepts (shared/remote.ts).
    return /^appshare(?:-[a-z]+)?:$/.test(url.protocol) && url.host === "network-pair";
  } catch {
    return false;
  }
};

const APP_LINK_PROTOCOL = /^appshare(?:-[a-z]+)?:$/;
const MAX_APP_LINK_DEPTH = 3;
const MAX_PAIRING_INPUT_LENGTH = 8_192;
const CLASSIFY_BUDGET = 32;
const APP_SHARE_TEXT = /appshare/i;

interface ClassifyBudget {
  remaining: number;
}

/**
 * Every non-empty `pairingUrl` payload on a recognized wrapper, or null when
 * the value is not an app-link wrapper at all. An empty list means a wrapper
 * with no usable payload.
 */
const pairingPayloads = (value: string): Array<string> | null => {
  try {
    const url = new URL(value.trim());
    if (!APP_LINK_PROTOCOL.test(url.protocol) || url.host !== "pair") return null;
    if (url.pathname !== "" && url.pathname !== "/") return [];
    return url.searchParams
      .getAll("pairingUrl")
      .map((payload) => payload.trim())
      .filter((payload) => payload.length > 0);
  } catch {
    return null;
  }
};

const classifyLink = (value: string): PairingInputVerdict => {
  let current = value.trim();
  for (let depth = 0; depth < MAX_APP_LINK_DEPTH; depth += 1) {
    if (isNetworkPairUrl(current)) return "app-share-offer";
    const payloads = pairingPayloads(current);
    if (payloads === null) return "ordinary";
    if (payloads.length === 0) return "unresolved-wrapper";
    // Duplicate pairingUrl parameters with different payloads are ambiguous:
    // refuse rather than trust only the first one.
    if (new Set(payloads).size > 1) return "unresolved-wrapper";
    current = payloads[0]!;
  }
  if (isNetworkPairUrl(current)) return "app-share-offer";
  // Still a wrapper at the bound: fail closed instead of treating it as text.
  return pairingPayloads(current) === null ? "ordinary" : "unresolved-wrapper";
};

/**
 * Classifies one value: a link, a token, or text, including nested query or
 * fragment values and percent-encoded forms. The budget bounds the walk; when
 * it runs out, anything that could still carry an AppShare offer is refused.
 */
const classifyText = (value: string, budget: ClassifyBudget): PairingInputVerdict => {
  if (budget.remaining <= 0) {
    return APP_SHARE_TEXT.test(value) ? "unresolved-wrapper" : "ordinary";
  }
  budget.remaining -= 1;
  const trimmed = value.trim();
  const direct = classifyLink(trimmed);
  if (direct !== "ordinary") return direct;

  // An ordinary URL can carry a nested value in its query or fragment.
  try {
    const url = new URL(trimmed);
    const hash = url.hash.slice(1);
    const hashParts = hash.includes("=") ? [...new URLSearchParams(hash).values()] : [hash];
    const nested = [...url.searchParams.values(), ...hashParts].filter((part) => part.length > 0);
    for (const part of nested) {
      const verdict = classifyText(part, budget);
      if (verdict !== "ordinary") return verdict;
    }
  } catch {}

  if (!trimmed.includes("%")) return "ordinary";
  // A recognized wrapper was already walked by classifyLink, and its payloads
  // were scanned above. Decoding the whole wrapper again would flatten the
  // nesting into an ambiguous chain, so only standalone text is decoded.
  if (pairingPayloads(trimmed) !== null) return "ordinary";
  let once: string;
  try {
    once = decodeURIComponent(trimmed);
  } catch {
    // Cannot decode: an AppShare-bearing string is refused, other text stays.
    return APP_SHARE_TEXT.test(trimmed) ? "unresolved-wrapper" : "ordinary";
  }
  return once === trimmed ? "ordinary" : classifyText(once, budget);
};

/**
 * How a pairing input is classified before it is used.
 *
 * - `ordinary`: a plain address, code or link that may go through the normal T3 flow.
 * - `app-share-offer`: an AppShare QR offer, plain, encoded, nested or wrapped.
 *   It carries a one-use secret, so JS refuses it.
 * - `unresolved-wrapper`: an AppShare-bearing input that is malformed,
 *   ambiguous, over the length bound or still wrapped at the depth bound. It
 *   cannot be read safely, so it is refused too.
 */
export type PairingInputVerdict = "ordinary" | "app-share-offer" | "unresolved-wrapper";

export const classifyPairingInput = (value: string): PairingInputVerdict => {
  const trimmed = value.trim();
  if (trimmed.length > MAX_PAIRING_INPUT_LENGTH) {
    // Over the bound: refuse what could carry an offer, leave ordinary text.
    return APP_SHARE_TEXT.test(trimmed) ? "unresolved-wrapper" : "ordinary";
  }
  const budget: ClassifyBudget = { remaining: CLASSIFY_BUDGET };
  const direct = classifyText(trimmed, budget);
  if (direct !== "ordinary") return direct;
  // Text pasted around an offer must not smuggle it into a bearer fragment.
  const tokens = trimmed.split(/\s+/).filter((token) => token.length > 0);
  if (tokens.length < 2) return "ordinary";
  for (const token of tokens) {
    const verdict = classifyText(token, budget);
    if (verdict !== "ordinary") return verdict;
  }
  return "ordinary";
};

/** Whether the input is an AppShare offer, or wraps one, or cannot be unwrapped safely. */
export const isRefusedPairingInput = (value: string): boolean =>
  classifyPairingInput(value) !== "ordinary";

/**
 * The payload of a nested `appshare://pair?pairingUrl=…` link (bounded), or the
 * value itself. Only call it on input `isRefusedPairingInput` accepted.
 */
export const unwrapPairingAppLink = (value: string): string => {
  let current = value.trim();
  for (let depth = 0; depth < MAX_APP_LINK_DEPTH; depth += 1) {
    const payloads = pairingPayloads(current);
    if (payloads === null || payloads.length === 0 || new Set(payloads).size > 1) return current;
    current = payloads[0]!;
  }
  return current;
};

/**
 * Builds the seam's bridge from a native module. Returns null when the module
 * is not linked, so the caller can report configuration instead of dialing.
 */
export const bridgeFromNative = (native: AppShareNativeModule | undefined): AppShareBridge | null =>
  typeof native?.call === "function"
    ? { call: (request) => native!.call!(JSON.stringify(request)) }
    : null;

export class AppShareError extends Schema.TaggedError<AppShareError>()("AppShareError", {
  op: Schema.String,
  code: Schema.String,
  detail: Schema.String,
}) {
  override get message(): string {
    return this.detail;
  }
}

const ReplyEnvelope = Schema.Struct({
  ok: Schema.Boolean,
  error: Schema.optionalKey(Schema.String),
  state: Schema.optionalKey(AppShareState),
  peers: Schema.optionalKey(
    Schema.Array(
      Schema.Struct({
        id: Schema.String,
        name: Schema.String,
        online: Schema.Boolean,
      }),
    ),
  ),
  name: Schema.optionalKey(Schema.String),
  displayName: Schema.optionalKey(Schema.String),
  selfID: Schema.optionalKey(Schema.String),
  account: Schema.optionalKey(Schema.String),
  authURL: Schema.optionalKey(Schema.String),
  port: Schema.optionalKey(Schema.Number),
  handle: Schema.optionalKey(Schema.String),
  token: Schema.optionalKey(Schema.String),
  session: Schema.optionalKey(Schema.String),
  peer: Schema.optionalKey(Schema.String),
  appId: Schema.optionalKey(Schema.String),
  macKey: Schema.optionalKey(Schema.Unknown),
  environmentId: Schema.optionalKey(Schema.String),
  reply: Schema.optionalKey(Schema.Unknown),
  end: Schema.optionalKey(Schema.Boolean),
});

type Envelope = typeof ReplyEnvelope.Type;

// Only the fields needed to take ownership of a session, so a malformed key or
// port cannot hide an id that must be closed.
const RawEnvelope = Schema.Struct({
  ok: Schema.Boolean,
  session: Schema.optionalKey(Schema.String),
});
type Raw = typeof RawEnvelope.Type;

function decodeEnvelope(raw: string): Envelope | null {
  try {
    const parsed = Schema.decodeUnknownOption(ReplyEnvelope)(JSON.parse(raw));
    return parsed._tag === "None" ? null : parsed.value;
  } catch {
    return null;
  }
}

function decodeRaw(raw: string): Raw | null {
  try {
    const parsed = Schema.decodeUnknownOption(RawEnvelope)(JSON.parse(raw));
    return parsed._tag === "None" ? null : parsed.value;
  } catch {
    return null;
  }
}

const SuccessEnvelope = Schema.Struct({
  ok: Schema.Literal(true),
  session: Schema.String,
  macKey: Schema.String,
  port: Schema.Number,
});

/** A success must be exactly the fields the transport promises, not merely the ones we read. */
function isCompleteSuccess(raw: string): boolean {
  try {
    return (
      Schema.decodeUnknownOption(SuccessEnvelope, { onExcessProperty: "error" })(JSON.parse(raw))
        ._tag === "Some"
    );
  } catch {
    return false;
  }
}

/** A successful reply can carry malformed extra fields; the session id still must be owned. */
function fieldOf(raw: string, key: string): unknown {
  try {
    const value: unknown = JSON.parse(raw);
    return typeof value === "object" && value !== null
      ? (value as Record<string, unknown>)[key]
      : undefined;
  } catch {
    return undefined;
  }
}

function replyError(op: string, code: string): AppShareError {
  // The native envelope carries safe codes only, never backend error text.
  return new AppShareError({
    op,
    code,
    detail: `AppShare network request failed (${code}).`,
  });
}

function parseReply(op: string, raw: string): AppShareReply {
  const envelope = decodeEnvelope(raw);
  if (envelope === null) throw replyError(op, "invalid-reply");
  if (!envelope.ok) throw replyError(op, envelope.error ?? "request-failed");
  if (op === "status") {
    return {
      ok: true,
      state: envelope.state ?? "error",
      peers: envelope.peers ?? [],
      ...(envelope.name === undefined ? {} : { name: envelope.name }),
      ...(envelope.displayName === undefined ? {} : { displayName: envelope.displayName }),
      ...(envelope.selfID === undefined ? {} : { selfID: envelope.selfID }),
      ...(envelope.account === undefined ? {} : { account: envelope.account }),
      ...(envelope.authURL === undefined ? {} : { authURL: envelope.authURL }),
    } satisfies AppShareStatus;
  }
  if (op === "dial") {
    if (
      envelope.port === undefined ||
      envelope.handle === undefined ||
      envelope.token === undefined
    ) {
      throw replyError(op, "invalid-reply");
    }
    return {
      ok: true,
      port: envelope.port,
      handle: envelope.handle,
      token: envelope.token,
    } satisfies AppShareDial;
  }
  return { ok: true } satisfies AppShareOk;
}

export interface AppShareNetworkService {
  readonly call: (request: AppShareRequest) => Effect.Effect<AppShareReply, AppShareError>;
  readonly status: () => Effect.Effect<AppShareStatus, AppShareError>;
  readonly dial: (peer: string) => Effect.Effect<AppShareDial, AppShareError>;
  readonly close: (handle: string) => Effect.Effect<void, AppShareError>;
}

export class AppShareNetwork extends Context.Service<AppShareNetwork, AppShareNetworkService>()(
  "@t3tools/client-runtime/connection/appshare/AppShareNetwork",
) {}

export const make = (bridge: AppShareBridge): AppShareNetworkService => {
  const call = (request: AppShareRequest) =>
    Effect.tryPromise({
      try: () => bridge.call(request),
      catch: (cause) =>
        new AppShareError({
          op: request.op,
          code: "bridge-unavailable",
          detail: cause instanceof Error ? cause.message : "The AppShare bridge did not answer.",
        }),
    }).pipe(
      Effect.flatMap((raw) =>
        Effect.try({
          try: () => parseReply(request.op, raw),
          catch: (cause) => cause as AppShareError,
        }),
      ),
    );

  const narrow = <A extends AppShareReply>(
    op: string,
    reply: AppShareReply,
    is: (value: AppShareReply) => value is A,
  ): Effect.Effect<A, AppShareError> =>
    is(reply) ? Effect.succeed(reply) : Effect.fail(replyError(op, "invalid-reply"));

  const status = () =>
    call({ op: "status" }).pipe(Effect.flatMap((reply) => narrow("status", reply, isStatus)));
  const dial = (peer: string) =>
    call({ op: "dial", peer }).pipe(Effect.flatMap((reply) => narrow("dial", reply, isDial)));
  const close = (handle: string) => call({ op: "close", handle }).pipe(Effect.asVoid);
  return { call, status, dial, close };
};

function isStatus(reply: AppShareReply): reply is AppShareStatus {
  return reply.ok && "state" in reply;
}

function isDial(reply: AppShareReply): reply is AppShareDial {
  return reply.ok && "port" in reply && "handle" in reply && "token" in reply;
}

export const layerFromBridge = (bridge: AppShareBridge) =>
  Layer.succeed(AppShareNetwork, AppShareNetwork.of(make(bridge)));

export const layerUnavailable = (detail: string) =>
  Layer.succeed(
    AppShareNetwork,
    AppShareNetwork.of({
      call: Effect.fn("AppShareNetwork.call")((request) =>
        Effect.fail(new AppShareError({ op: request.op, code: "bridge-unavailable", detail })),
      ),
      status: Effect.fn("AppShareNetwork.status")(() =>
        Effect.fail(new AppShareError({ op: "status", code: "bridge-unavailable", detail })),
      ),
      dial: Effect.fn("AppShareNetwork.dial")((_peer) =>
        Effect.fail(new AppShareError({ op: "dial", code: "bridge-unavailable", detail })),
      ),
      close: Effect.fn("AppShareNetwork.close")((_handle) =>
        Effect.fail(new AppShareError({ op: "close", code: "bridge-unavailable", detail })),
      ),
    }),
  );

// ---------------------------------------------------------------------------
// Session

export interface AppShareSessionDetails {
  readonly peer: string;
  /** The one-client bridge port returned by `dial`. */
  readonly port: number;
  readonly handle: string;
  /** 64 hex characters: the decoded proof presented before TLS. */
  readonly proof: string;
  /** The paired app identity saved at pairing. */
  readonly appId: string;
  /** The Mac's pinned public key identity saved at pairing. */
  readonly macKey: string;
}

export interface AppShareSessionHandle {
  readonly sessionId: string;
  readonly request: (method: string, payload?: unknown) => Effect.Effect<unknown, AppShareError>;
  readonly subscribe: (method: string, payload?: unknown) => Stream.Stream<unknown, AppShareError>;
  readonly inboundFrames: Effect.Effect<number>;
  readonly awaitingReply: Effect.Effect<boolean>;
  readonly closed: Effect.Effect<never, AppShareError>;
  readonly close: Effect.Effect<void>;
}

export interface AppShareSessionService {
  readonly open: (
    details: AppShareSessionDetails,
  ) => Effect.Effect<AppShareSessionHandle, AppShareError, Scope.Scope>;
}

export class AppShareSession extends Context.Service<AppShareSession, AppShareSessionService>()(
  "@t3tools/client-runtime/connection/appshare/AppShareSession",
) {}

const fromNative = <A>(op: string, run: (signal: AbortSignal) => Promise<A>) =>
  Effect.tryPromise({
    try: (signal) => run(signal),
    // The native message is never user text or a log line: only this fixed detail.
    catch: () =>
      new AppShareError({
        op,
        code: "bridge-unavailable",
        detail: `AppShare ${op} did not answer.`,
      }),
  });

/** Decodes the 64-hex proof into the 32 bytes the bridge consumes before TLS. */
export function decodeProof(proof: string): Effect.Effect<Uint8Array, AppShareError> {
  return Effect.gen(function* () {
    if (!/^[0-9a-fA-F]{64}$/.test(proof)) {
      return yield* new AppShareError({
        op: "openSession",
        code: "invalid-proof",
        detail: "The AppShare proof must be 32 bytes of hex.",
      });
    }
    const bytes = new Uint8Array(32);
    for (let index = 0; index < 32; index += 1) {
      bytes[index] = Number.parseInt(proof.slice(index * 2, index * 2 + 2), 16);
    }
    return bytes;
  });
}

function sessionReply(op: string, raw: string): unknown {
  const envelope = decodeEnvelope(raw);
  if (envelope === null) {
    throw new AppShareError({
      op,
      code: "invalid-reply",
      detail: `AppShare ${op} returned an invalid reply.`,
    });
  }
  if (!envelope.ok) {
    const code = envelope.error ?? "request-failed";
    throw new AppShareError({ op, code, detail: `AppShare ${op} failed (${code}).` });
  }
  return envelope.reply;
}

const encodeNativeRequest = (op: string, value: unknown) =>
  Schema.encodeEffect(Schema.fromJsonString(Schema.Unknown))(value).pipe(
    Effect.mapError(
      () =>
        new AppShareError({
          op,
          code: "invalid-request",
          detail: "AppShare could not encode the request.",
        }),
    ),
  );

export const makeSessionService = (native: AppShareNativeSession): AppShareSessionService => ({
  open: Effect.fn("AppShareSession.open")(function* (details) {
    const proof = yield* decodeProof(details.proof);
    const payload = yield* encodeNativeRequest("openSession", {
      peer: details.peer,
      port: details.port,
      handle: details.handle,
      proof: Array.from(proof),
      appId: details.appId,
      macKey: details.macKey,
    });
    const closed = yield* Deferred.make<never, AppShareError>();
    const state = {
      frames: 0,
      awaiting: false,
      closed: false,
      streams: new Set<Queue.Queue<unknown, AppShareError | Cause.Done>>(),
    };
    const closeSession = (sessionId: string) =>
      Effect.suspend(() => {
        if (state.closed) return Effect.void;
        state.closed = true;
        for (const stream of state.streams) Queue.endUnsafe(stream);
        state.streams.clear();
        return fromNative("closeSession", () => native.close(sessionId)).pipe(
          Effect.ignore,
          Effect.andThen(
            Deferred.fail(
              closed,
              new AppShareError({
                op: "closeSession",
                code: "session-closed",
                detail: "The AppShare session closed.",
              }),
            ).pipe(Effect.ignore),
          ),
        );
      });
    // The owner is registered before the interruptible wait. Cancellation marks
    // it closed, and any id delivered afterwards is closed by the promise callback.
    // Only the success-to-finalizer handoff is masked.
    const owner = { id: undefined as string | undefined, closed: false };
    const cancelOwner = () => {
      owner.closed = true;
      if (owner.id !== undefined) {
        void native.close(owner.id);
        owner.id = undefined;
      }
    };
    const sessionId = yield* Effect.uninterruptibleMask((restore) =>
      Effect.gen(function* () {
        const raw = yield* restore(
          fromNative("openSession", (signal) =>
            native.open(payload).then((reply) => {
              const envelope = decodeRaw(reply);
              if (owner.closed || signal.aborted) {
                if (envelope?.ok && envelope.session !== undefined) {
                  void native.close(envelope.session);
                }
                return reply;
              }
              if (envelope?.ok && envelope.session !== undefined) owner.id = envelope.session;
              return reply;
            }),
          ).pipe(Effect.onInterrupt(() => Effect.sync(cancelOwner))),
        );
        const envelope = decodeRaw(raw);
        if (envelope === null) {
          return yield* new AppShareError({
            op: "openSession",
            code: "invalid-reply",
            detail: "AppShare sent an unreadable open reply.",
          });
        }
        if (!envelope.ok) {
          // A well-formed refusal keeps its safe code: not-paired, identity-*, alpn-refused.
          const code = fieldOf(raw, "error");
          return yield* new AppShareError({
            op: "openSession",
            code: typeof code === "string" ? code : "request-failed",
            detail: "AppShare could not open a session to this Mac.",
          });
        }
        if (envelope.session === undefined) {
          return yield* new AppShareError({
            op: "openSession",
            code: "invalid-reply",
            detail: "AppShare did not return a session id.",
          });
        }
        const opened = envelope.session;
        // The release is registered before the id is handed out.
        yield* Effect.addFinalizer(() => closeSession(opened));
        owner.id = undefined;
        const macKey = fieldOf(raw, "macKey");
        const port = fieldOf(raw, "port");
        if (typeof macKey !== "string") {
          yield* closeSession(opened);
          return yield* new AppShareError({
            op: "openSession",
            code: "identity-unverified",
            detail: "The AppShare session did not report the Mac identity.",
          });
        }
        if (macKey !== details.macKey) {
          yield* closeSession(opened);
          return yield* new AppShareError({
            op: "openSession",
            code: "identity-mismatch",
            detail: "The Mac that answered is not the paired Mac.",
          });
        }
        if (port !== details.port) {
          yield* closeSession(opened);
          return yield* new AppShareError({
            op: "openSession",
            code: "invalid-reply",
            detail: "The AppShare session answered for another bridge port.",
          });
        }
        if (!isCompleteSuccess(raw)) {
          yield* closeSession(opened);
          return yield* new AppShareError({
            op: "openSession",
            code: "invalid-reply",
            detail: "The AppShare session reply had fields the transport does not accept.",
          });
        }
        const onClosed = native.onClosed;
        if (onClosed !== undefined) {
          const unsubscribe = onClosed(opened, () => {
            Deferred.doneUnsafe(
              closed,
              Effect.fail(
                new AppShareError({
                  op: "sessionEvent",
                  code: "session-closed",
                  detail: "The AppShare session closed.",
                }),
              ),
            );
          });
          yield* Effect.addFinalizer(() => Effect.sync(unsubscribe));
        }
        return opened;
      }),
    );
    const request = Effect.fn("AppShareSession.request")(
      function* (method: string, payload?: unknown) {
        const encoded = yield* encodeNativeRequest("sessionRequest", { method, payload });
        state.awaiting = true;
        const raw = yield* fromNative("sessionRequest", () => native.request(sessionId, encoded));
        state.frames += 1;
        state.awaiting = false;
        return yield* Effect.try({
          try: () => sessionReply("sessionRequest", raw),
          catch: (cause) => cause as AppShareError,
        });
      },
      Effect.onInterrupt(() =>
        Effect.sync(() => {
          state.awaiting = false;
        }),
      ),
    );
    const subscribe = (method: string, payload?: unknown): Stream.Stream<unknown, AppShareError> =>
      Stream.callback<unknown, AppShareError>(
        Effect.fnUntraced(function* (queue) {
          const encoded = yield* encodeNativeRequest("sessionSubscribe", { method, payload });
          state.streams.add(queue);
          const terminate = (error?: AppShareError) => {
            state.streams.delete(queue);
            if (error === undefined) Queue.endUnsafe(queue);
            else Queue.failCauseUnsafe(queue, Cause.fail(error));
          };
          yield* Effect.acquireRelease(
            Effect.sync(() =>
              native.subscribe(sessionId, encoded, (event) => {
                state.frames += 1;
                const reply = decodeEnvelope(event);
                if (reply === null) {
                  terminate(
                    new AppShareError({
                      op: "sessionEvent",
                      code: "invalid-reply",
                      detail: "AppShare sent an invalid session event.",
                    }),
                  );
                  return;
                }
                if (reply.end === true && reply.ok) {
                  terminate();
                  return;
                }
                if (!reply.ok) {
                  const error = new AppShareError({
                    op: "sessionEvent",
                    code: reply.error ?? "request-failed",
                    detail: "The AppShare subscription failed.",
                  });
                  if (reply.error === "session-closed") {
                    Deferred.doneUnsafe(closed, Effect.fail(error));
                  }
                  terminate(error);
                  return;
                }
                Queue.offerUnsafe(queue, reply.reply);
              }),
            ),
            (unsubscribe) =>
              Effect.sync(() => {
                terminate();
                unsubscribe();
              }),
          );
        }),
      );
    return {
      sessionId,
      request,
      subscribe,
      inboundFrames: Effect.sync(() => state.frames),
      awaitingReply: Effect.sync(() => state.awaiting),
      closed: Deferred.await(closed),
      close: closeSession(sessionId),
    } satisfies AppShareSessionHandle;
  }),
});

export const layerSessionFromNative = (native: AppShareNativeSession) =>
  Layer.succeed(AppShareSession, AppShareSession.of(makeSessionService(native)));

export const layerSessionUnavailable = (detail: string) =>
  Layer.succeed(
    AppShareSession,
    AppShareSession.of({
      open: Effect.fn("AppShareSession.open")(() =>
        Effect.fail(new AppShareError({ op: "openSession", code: "bridge-unavailable", detail })),
      ),
    }),
  );

// ---------------------------------------------------------------------------
// Pairing

export interface AppSharePairingResult {
  readonly peer: string;
  readonly appId: string;
  /** The Mac's pinned public key identity. */
  readonly macKey: string;
  readonly environmentId: string;
}

export interface AppSharePairingService {
  readonly scan: (
    options?: AppSharePairingOptions,
  ) => Effect.Effect<AppSharePairingResult, AppShareError>;
}

export class AppSharePairing extends Context.Service<AppSharePairing, AppSharePairingService>()(
  "@t3tools/client-runtime/connection/appshare/AppSharePairing",
) {}

const pairingUnavailable = () =>
  new AppShareError({
    op: "scanAndPair",
    code: "pairing-unavailable",
    detail: "The AppShare pairing screen is not available in this build.",
  });

/**
 * The fixed safe error codes the Apple presenter can resolve. Any other
 * string is projected to `invalid-reply`, so native text never becomes a code.
 */
const SAFE_PAIRING_ERRORS: ReadonlySet<string> = new Set([
  "pairing-unavailable",
  "camera-unconfigured",
  "invalid-request",
  "wrong-mac",
  "identity-mismatch",
  "not-paired",
  "proof-rejected",
  "denied",
  "timeout",
  "cancelled",
  "bridge-unavailable",
  "identity-unavailable",
  "busy",
  "refused",
  "refused-code",
  "refused-closed",
  "refused-expired",
  "refused-stopped",
  "refused-busy",
  "refused-declined",
]);

// Producer formats from the Apple module: node is [0-9A-Za-z_-]{1,128}
// (EmbeddedPairLink), appId is a 16-char Crockford MacID, macKey is the
// canonical base64url 32-byte pin, and environmentId is derived from the peer.
const PairingSuccessEnvelope = Schema.Struct({
  ok: Schema.Literal(true),
  peer: Schema.String.check(Schema.isPattern(/^[0-9A-Za-z_-]{1,128}$/)),
  appId: Schema.String.check(Schema.isPattern(/^[0-9ABCDEFGHJKMNPQRSTVWXYZ]{16}$/)),
  macKey: Schema.String.check(Schema.isPattern(/^[A-Za-z0-9_-]{43}$/)),
  environmentId: Schema.String.check(Schema.isPattern(/^appshare-[0-9A-Za-z_-]{1,128}$/)),
});

const PairingFailureEnvelope = Schema.Struct({
  ok: Schema.Literal(false),
  error: Schema.String,
});

/**
 * A pin is the canonical base64url encoding of the Mac's 32-byte SPKI
 * fingerprint. Any 43 characters decode, so re-encoding is the only check that
 * the last sextet's padding bits are zero (the producer always emits this form).
 */
const isCanonicalPin = (value: string): boolean => {
  const decoded = Base64Url.decode(value);
  return (
    Result.isSuccess(decoded) &&
    decoded.success.length === 32 &&
    Base64Url.encode(decoded.success) === value
  );
};

export type PairingReply =
  | { readonly _tag: "paired"; readonly result: AppSharePairingResult }
  | { readonly _tag: "failure"; readonly code: string };

/**
 * Decodes one native pairing reply. Exactly one of the two shapes is accepted,
 * with no extra fields; identity values must match what the producer emits,
 * and an unknown failure string is never surfaced.
 */
export function decodePairingReply(raw: string): PairingReply {
  let json: unknown;
  try {
    json = JSON.parse(raw);
  } catch {
    return { _tag: "failure", code: "invalid-reply" };
  }
  const failure = Schema.decodeUnknownOption(PairingFailureEnvelope, {
    onExcessProperty: "error",
  })(json);
  if (failure._tag === "Some") {
    return {
      _tag: "failure",
      code: SAFE_PAIRING_ERRORS.has(failure.value.error) ? failure.value.error : "invalid-reply",
    };
  }
  const success = Schema.decodeUnknownOption(PairingSuccessEnvelope, {
    onExcessProperty: "error",
  })(json);
  if (success._tag === "None") return { _tag: "failure", code: "invalid-reply" };
  const value = success.value;
  // The presenter derives the environment id from the peer. Any other value
  // could overwrite an unrelated saved environment, so it is refused.
  if (value.environmentId !== `appshare-${value.peer}` || !isCanonicalPin(value.macKey)) {
    return { _tag: "failure", code: "invalid-reply" };
  }
  return {
    _tag: "paired",
    result: {
      peer: value.peer,
      appId: value.appId,
      macKey: value.macKey,
      environmentId: value.environmentId,
    },
  };
}

export const makePairingService = (native: AppShareNativePairing): AppSharePairingService => ({
  scan: Effect.fn("AppSharePairing.scan")(function* (options) {
    // Checked here too: a build can lose the switch after the layer was built.
    if (!pairingAvailable(native)) {
      return yield* pairingUnavailable();
    }
    const raw = yield* fromNative("scanAndPair", () => native.scanAndPair!(options ?? {}));
    const reply = decodePairingReply(raw);
    if (reply._tag === "failure") {
      return yield* new AppShareError({
        op: "scanAndPair",
        code: reply.code,
        detail: "AppShare could not pair with this Mac.",
      });
    }
    return reply.result;
  }),
});

export const layerPairingFromNative = (native: AppShareNativePairing) =>
  Layer.succeed(AppSharePairing, AppSharePairing.of(makePairingService(native)));

export const layerPairingUnavailable = (detail: string) =>
  Layer.succeed(
    AppSharePairing,
    AppSharePairing.of({
      scan: Effect.fn("AppSharePairing.scan")(() =>
        Effect.fail(new AppShareError({ op: "scanAndPair", code: "pairing-unavailable", detail })),
      ),
    }),
  );

// ---------------------------------------------------------------------------

/**
 * The whole seam from the engine object and the AppShare link module. A missing
 * engine, link or pairing surface leaves only that service unavailable; it
 * never falls back to the upstream server.
 */
export const layerFromNative = (native: {
  readonly engine: AppShareNativeModule | undefined;
  readonly link: AppShareNativeSession | undefined;
}) => {
  const bridge = bridgeFromNative(native.engine);
  const pairing = pairingAvailable(native.engine) ? native.engine : undefined;
  const unavailable = "The AppShare network module is not available in this build.";
  return Layer.mergeAll(
    bridge === null ? layerUnavailable(unavailable) : layerFromBridge(bridge),
    native.link === undefined
      ? layerSessionUnavailable(unavailable)
      : layerSessionFromNative(native.link),
    pairing === undefined ? layerPairingUnavailable(unavailable) : layerPairingFromNative(pairing),
  );
};
