import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Schema from "effect/Schema";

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

/** The object a native module exposes before JSON encoding is applied. */
export interface AppShareNativeModule {
  readonly call?: (request: string) => Promise<string>;
}

/**
 * Builds the seam's bridge from a native module. Returns null when the module
 * is not linked, so the caller can report configuration instead of dialing.
 */
export const bridgeFromNative = (
  native: AppShareNativeModule | undefined,
): AppShareBridge | null =>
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
});

function replyError(op: string, code: string): AppShareError {
  // The native envelope carries safe codes only, never backend error text.
  return new AppShareError({
    op,
    code,
    detail: `AppShare network request failed (${code}).`,
  });
}

function parseReply(op: string, raw: string): AppShareReply {
  let decoded: unknown;
  try {
    decoded = JSON.parse(raw);
  } catch {
    throw replyError(op, "invalid-reply");
  }
  const parsed = Schema.decodeUnknownOption(ReplyEnvelope)(decoded);
  if (parsed._tag === "None") throw replyError(op, "invalid-reply");
  const envelope = parsed.value;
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
    if (envelope.port === undefined || envelope.handle === undefined || envelope.token === undefined) {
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

  const narrow = <A>(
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
      call: (request) =>
        Effect.fail(new AppShareError({ op: request.op, code: "bridge-unavailable", detail })),
      status: () =>
        Effect.fail(new AppShareError({ op: "status", code: "bridge-unavailable", detail })),
      dial: (_peer) =>
        Effect.fail(new AppShareError({ op: "dial", code: "bridge-unavailable", detail })),
      close: (_handle) =>
        Effect.fail(new AppShareError({ op: "close", code: "bridge-unavailable", detail })),
    }),
  );
