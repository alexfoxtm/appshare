/**
 * Subscribes the Mirror route to the existing connected session (§4.1–§4.3),
 * round 2/3: subscribe-before-read with stale/rejected getter protection.
 *
 * Ordering: listeners install first, then each getter is read on its own —
 * one rejected getter no longer skips the subscriptions, and a stop, close
 * or replacement landing between a getter and its subscription is caught by
 * the event and wins over the stale getter value.
 *
 * Ownership: every mutating action re-checks the live connection before each
 * native call and fails closed on mismatch, so a confirmation opened for Mac
 * A can never stop or disconnect Mac B — including when B replaces A between
 * the two awaited commands of Disconnect. Pending actions invalidate when
 * the connection identity or actionability changes. The module exposes no
 * native generation, so this is best-effort JS gating, not atomicity: true
 * ownership belongs to the native side (integration dependency).
 *
 * Connection: one connect attempt per mount or Retry, made only while the app
 * and route are active (`active`) and only when the read state is idle or
 * closed. Each attempt carries an opaque route tag; leaving releases only
 * that tag, so a newer viewer is never stopped or disconnected.
 *
 * No fake APIs: input-mode and key send stay absent, and Spaces come only
 * from what native puts in `Sources` (this hook never invents an offer).
 */

import { msg } from "gt-react-native";
import { useCallback, useEffect, useRef, useState } from "react";

import { m } from "../../i18n/messages";

import {
  getAppShareMirror,
  isMirrorError,
  type ConnectionState,
  type ShareState,
  type Sources,
  type WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  isConnectionActionable,
  shouldInvalidatePending,
} from "./mirrorGuards.ts";
import { describeMirrorError } from "./mirrorCopy.ts";

export type MirrorSessionSnapshot = {
  readonly connection: ConnectionState | null;
  readonly sources: Sources | null;
  readonly share: ShareState | null;
  readonly loading: boolean;
  /** Safe-to-show line, or null. */
  readonly error: string | null;
  readonly unavailableNotice: string | null;
};

/** The empty snapshot matches the contract shape (§4.3, incl. canControl). */
const emptySources: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
  siblings: [],
};

export type MirrorActionResult =
  | { readonly ok: true; readonly confirmed: ShareState | null }
  | { readonly ok: false; readonly message: string };

/**
 * Ownership captured when an intent starts (e.g. when the Disconnect dialog
 * opens). Checked synchronously before the confirm acts, so an observed
 * replacement — including same-Mac reattachment, whose close event already
 * bumped the generation — fails closed instead of tearing down the new
 * connection.
 */
export type MirrorActionToken = { readonly macId: string; readonly gen: number };

function toMessage(value: unknown): string {
  // The code is a stable literal; the bridge message is never rendered.
  if (isMirrorError(value)) return describeMirrorError(value.code);
  return m(msg("Something went wrong."));
}

function unavailableLine(sources: Sources): string | null {
  if (sources.unavailable === "macLocked") return m(msg("Mac is locked"));
  if (sources.unavailable === "otherUserOnScreen") return m(msg("Another user is on screen"));
  return null;
}

export function useMirrorSession(macId: string, active = true) {
  const [snapshot, setSnapshot] = useState<MirrorSessionSnapshot>({
    connection: null,
    sources: null,
    share: null,
    loading: true,
    error: null,
    unavailableNotice: null,
  });
  const [acting, setActing] = useState(false);
  const [disconnecting, setDisconnecting] = useState(false);
  const [retry, setRetry] = useState(0);
  const genRef = useRef(0);
  /** Latest connection seen by an event or a getter, across effect runs. */
  const connectionRef = useRef<ConnectionState | null>(null);
  /** The opaque attempt this route admitted, if any. Native compares it. */
  const attemptRef = useRef<string | null>(null);
  const activeRef = useRef(active);
  const connectAttemptedRef = useRef(false);
  const tryConnectRef = useRef<() => void>(() => {});

  // One connect attempt per mount or Retry, and only while the app and route
  // are active. Blur fences a queued attempt and releases an in-flight one.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the connect gate in step with the active prop
  useEffect(() => {
    activeRef.current = active;
    if (active) {
      tryConnectRef.current();
      return;
    }
    const attempt = attemptRef.current;
    const live = connectionRef.current;
    if (attempt !== null && (live === null || live.phase === "connecting")) {
      attemptRef.current = null;
      void releaseAttempt(attempt);
    }
  }, [active]);

  // Route removed (not a Retry or a Mac switch): release exactly the attempt
  // this route admitted. A newer viewer is left untouched by the native guard.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- releases the native attempt when the route unmounts
  useEffect(() => {
    return () => {
      const attempt = attemptRef.current;
      attemptRef.current = null;
      if (attempt !== null) void releaseAttempt(attempt);
    };
  }, []);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native session subscription in step while the route mounts
  useEffect(() => {
    let alive = true;
    let snapshotReady = false;
    genRef.current += 1;
    connectAttemptedRef.current = false;
    // Channels that received an event after subscribing; stale getter values
    // for those channels are dropped in favour of the event state.
    const eventSeen = { connection: false, sources: false, share: false };
    let api: ReturnType<typeof getAppShareMirror>;
    try {
      api = getAppShareMirror();
    } catch (value) {
      setSnapshot((prev) => ({ ...prev, loading: false, error: toMessage(value) }));
      return;
    }
    const listeners = [
      api.addListener("onConnectionStateChanged", (connection) => {
        if (!alive) return;
        eventSeen.connection = true;
        if (shouldInvalidatePending(connectionRef.current, connection, macId)) {
          genRef.current += 1;
        }
        connectionRef.current = connection;
        setSnapshot((prev) => ({ ...prev, connection }));
      }),
      api.addListener("onSourcesChanged", (sources) => {
        if (!alive) return;
        eventSeen.sources = true;
        setSnapshot((prev) => ({
          ...prev,
          sources,
          unavailableNotice: unavailableLine(sources),
        }));
      }),
      api.addListener("onShareStateChanged", (share) => {
        if (!alive) return;
        eventSeen.share = true;
        setSnapshot((prev) => ({ ...prev, share }));
      }),
    ];
    const tryConnect = () => {
      if (!alive || !snapshotReady || connectAttemptedRef.current || !activeRef.current) return;
      const current = connectionRef.current;
      if (current === null) return;
      if (current.phase !== "idle" && current.phase !== "closed") {
        // A live connection, this route's or a newer viewer's, is never replaced.
        connectAttemptedRef.current = true;
        return;
      }
      connectAttemptedRef.current = true;
      const attempt = mintAttempt();
      attemptRef.current = attempt;
      void api.connect(macId, attempt).catch((error: unknown) => {
        // A superseded or blurred attempt cannot overwrite the current viewer.
        if (!alive || attemptRef.current !== attempt) return;
        // Fixed local copy keyed by the native code; never the bridge message.
        setSnapshot((prev) => ({ ...prev, error: toMessage(error) }));
      });
    };
    tryConnectRef.current = tryConnect;
    // Each getter stands alone: one rejection must not skip the others.
    void (async () => {
      const [connection, sources, share] = await Promise.all([
        api.getConnectionState().catch(() => null),
        api.getSources().catch(() => null),
        api.getShareState().catch(() => null),
      ]);
      if (!alive) return;
      // Fresh only: a failed getter with no event never admits a connect from
      // a value retained by an earlier run.
      const nextConnection = eventSeen.connection ? connectionRef.current : connection;
      if (nextConnection !== null) connectionRef.current = nextConnection;
      snapshotReady = nextConnection !== null;
      setSnapshot((prev) => {
        const nextSources = eventSeen.sources || sources === null ? prev.sources : sources;
        const nextShare = eventSeen.share || share === null ? prev.share : share;
        const failed = connection === null || sources === null || share === null;
        return {
          connection: nextConnection ?? prev.connection,
          sources: nextSources,
          share: nextShare,
          loading: false,
          error: failed ? "Could not load the session. Some controls may be stale." : null,
          unavailableNotice: nextSources ? unavailableLine(nextSources) : null,
        };
      });
      tryConnect();
    })();
    return () => {
      alive = false;
      // Invalidate pending work synchronously at unmount: a check captured
      // before this cleanup must not act after the route is gone.
      genRef.current += 1;
      tryConnectRef.current = () => {};
      for (const listener of listeners) listener.remove();
    };
  }, [macId, retry]);

  const reload = useCallback(() => {
    setSnapshot((prev) => ({ ...prev, loading: true, error: null }));
    setRetry((value) => value + 1);
  }, []);

  /** Capture the current ownership for an intent that confirms later. */
  const captureToken = useCallback((): MirrorActionToken => {
    return { macId, gen: genRef.current };
  }, [macId]);

  /** Fail closed: verify this route still owns the live connection. */
  const checkOwnership = useCallback(
    async (token: { readonly macId: string; readonly gen: number }): Promise<string | null> => {
      if (genRef.current !== token.gen) {
        return "The connection changed. Nothing was sent.";
      }
      let current: ConnectionState;
      try {
        current = await getAppShareMirror().getConnectionState();
      } catch {
        return "Could not confirm the connection. Nothing was sent.";
      }
      if (!isConnectionActionable(current, token.macId)) {
        return "This Mac is no longer connected. Nothing was sent.";
      }
      return null;
    },
    [],
  );

  const runAction = useCallback(
    async (work: (token: { macId: string; gen: number }) => Promise<ShareState | null>) => {
      const token = { macId, gen: genRef.current };
      const blocked = await checkOwnership(token);
      if (blocked !== null) return { ok: false as const, message: blocked };
      setActing(true);
      try {
        const confirmed = await work(token);
        return { ok: true as const, confirmed };
      } catch (value) {
        return { ok: false as const, message: toMessage(value) };
      } finally {
        setActing(false);
      }
    },
    [checkOwnership, macId],
  );

  const confirmShare = useCallback(async (): Promise<ShareState | null> => {
    try {
      return await getAppShareMirror().getShareState();
    } catch {
      return null;
    }
  }, []);

  const shareScreen = useCallback(
    (displayId?: string): Promise<MirrorActionResult> =>
      runAction(async () => {
        await getAppShareMirror().shareScreen(displayId ? { displayId } : undefined);
        return confirmShare();
      }),
    [confirmShare, runAction],
  );

  const shareWindowId = useCallback(
    (windowId: number): Promise<MirrorActionResult> =>
      runAction(async () => {
        await getAppShareMirror().shareWindowId({ windowId });
        return confirmShare();
      }),
    [confirmShare, runAction],
  );

  const shareWindowChoice = useCallback(
    (opts: { offerId: string; choiceId: string }): Promise<MirrorActionResult> =>
      runAction(async () => {
        await getAppShareMirror().shareWindowChoice(opts);
        return confirmShare();
      }),
    [confirmShare, runAction],
  );

  const requestWindowChoices = useCallback(
    async (opts?: { catalog?: "running" | "installed"; page?: number }) => {
      const fallback: WindowOffer = {
        offerId: "",
        phase: "denied",
        catalog: opts?.catalog ?? "running",
        choices: [],
        page: 0,
        pageCount: 0,
      };
      try {
        return await getAppShareMirror().requestWindowChoices(opts);
      } catch {
        return fallback;
      }
    },
    [],
  );

  /**
   * Disconnect fails closed: the captured token is checked synchronously
   * first (a replacement observed after the dialog opened aborts here,
   * including same-Mac reattachment), then ownership is re-checked before
   * `stopSharing`, and re-checked again before `disconnect`, so Mac B is
   * never stopped or disconnected by Mac A's stale confirmation. Teardown
   * stays out of the share-action lane: a pending first frame never blocks
   * this path, and this path never blocks share switches. A rejected stop
   * skips disconnect and leaves the explicit Disconnect usable for a retry.
   */
  const stopAndDisconnect = useCallback(
    async (token?: MirrorActionToken): Promise<string | null> => {
      if (token !== undefined) {
        if (token.macId !== macId || token.gen !== genRef.current) {
          return "The connection changed. Nothing was sent.";
        }
      }
      const live = { macId, gen: genRef.current };
      const blocked = await checkOwnership(live);
      if (blocked !== null) return blocked;
      const attempt = attemptRef.current;
      const scoped = attempt === null ? undefined : { attempt };
      setDisconnecting(true);
      try {
        try {
          await getAppShareMirror().stopSharing(scoped);
        } catch (value) {
          return toMessage(value);
        }
        const reblocked = await checkOwnership(live);
        if (reblocked !== null) return reblocked;
        await getAppShareMirror().disconnect(scoped);
        attemptRef.current = null;
        return null;
      } catch (value) {
        return toMessage(value);
      } finally {
        setDisconnecting(false);
      }
    },
    [checkOwnership, macId],
  );

  const sources = snapshot.sources ?? emptySources;
  return {
    ...snapshot,
    sources,
    acting,
    disconnecting,
    reload,
    captureToken,
    shareScreen,
    shareWindowId,
    shareWindowChoice,
    requestWindowChoices,
    stopAndDisconnect,
  };
}

let attemptSequence = 0;

/** Opaque and route-scoped: only the native attempt guard compares it. */
function mintAttempt(): string {
  attemptSequence += 1;
  return `mirror-${attemptSequence.toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
}

/**
 * Release exactly one native attempt. The native side compares the tag at
 * mutation time (no read-before-await in JS), so stale cleanup can neither
 * close a newer same-Mac viewer nor leave its own open behind.
 */
async function releaseAttempt(attempt: string): Promise<void> {
  try {
    await getAppShareMirror().stopSharing({ attempt });
  } catch {
    // A rejected stop must not keep the link alive; disconnect still runs.
  }
  try {
    await getAppShareMirror().disconnect({ attempt });
  } catch {
    // Native owns the final state; the close event reports it.
  }
}
