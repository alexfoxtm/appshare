import { msg } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";

import { m } from "../../i18n/messages";

import {
  getAppShareMirror,
  isMirrorError,
  type ConnectionState,
  type RouteShareSelection,
  type ShareState,
  type Sources,
  type WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { isConnectionActionable, shouldInvalidatePending } from "./mirrorGuards.ts";
import { describeMirrorError } from "./mirrorCopy.ts";

export type MirrorSessionSnapshot = {
  readonly connection: ConnectionState | null;
  readonly sources: Sources | null;
  readonly windowEpoch: number;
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

type MirrorActionResult =
  | { readonly ok: true }
  | { readonly ok: false; readonly message: string };

export type MirrorActionToken = {
  readonly macId: string;
  readonly gen: number;
  readonly owner: string | undefined;
};

function ownerOf(connection: ConnectionState | null): string | undefined {
  return connection && "owner" in connection ? connection.owner : undefined;
}

function releaseAttempt(attempt: string): void {
  void getAppShareMirror()
    .releaseRoute(attempt)
    .catch(() => {});
}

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

export function useMirrorSession(
  macId: string,
  active = true,
  isRouteActive?: () => boolean,
  subscribeToRouteInactive?: (retire: () => void) => () => void,
) {
  const [snapshot, setSnapshot] = useState<MirrorSessionSnapshot>({
    connection: null,
    sources: null,
    windowEpoch: 0,
    share: null,
    loading: true,
    error: null,
    unavailableNotice: null,
  });
  const [acting, setActing] = useState(false);
  const [disconnecting, setDisconnecting] = useState(false);
  const [retry, setRetry] = useState(0);
  const genRef = useRef(0);
  // React may batch a revoke and reoffer into a single offered render.
  const windowEpochRef = useRef(0);
  const getWindowEpoch = useCallback(() => windowEpochRef.current, []);
  /** Latest connection seen by an event or a getter, across effect runs. */
  const connectionRef = useRef<ConnectionState | null>(null);
  const attemptRef = useRef<string | null>(null);
  const routeFocusRef = useRef<string | undefined>(undefined);
  const activeRef = useRef(active);
  const connectAttemptedRef = useRef(false);
  const tryConnectRef = useRef<() => void>(() => {});
  const mayAct = useCallback(
    () => activeRef.current && (isRouteActive?.() ?? true),
    [isRouteActive],
  );

  const retireRouteFocus = useCallback(() => {
    genRef.current += 1;
    const focus = routeFocusRef.current;
    routeFocusRef.current = undefined;
    if (focus !== undefined) getAppShareMirror().endRouteFocus(focus);
  }, []);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- synchronizes native route admission with focus
  useLayoutEffect(() => {
    activeRef.current = active;
    if (active) {
      tryConnectRef.current();
      return;
    }
    retireRouteFocus();
    const attempt = attemptRef.current;
    const live = connectionRef.current;
    if (attempt !== null && !(live?.phase === "connected" && live.owner === attempt)) {
      attemptRef.current = null;
      releaseAttempt(attempt);
      setSnapshot((prev) => ({ ...prev, error: m(msg("Mirror paused. Try again to connect.")) }));
    }
  }, [active, macId, retireRouteFocus]);

  useLayoutEffect(
    () => subscribeToRouteInactive?.(retireRouteFocus),
    [retireRouteFocus, subscribeToRouteInactive],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- releases the exact native attempt on removal
  useLayoutEffect(() => {
    return () => {
      activeRef.current = false;
      retireRouteFocus();
      const attempt = attemptRef.current;
      attemptRef.current = null;
      if (attempt !== null) releaseAttempt(attempt);
    };
  }, [macId, retireRouteFocus]);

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
        if (!sources.window.offered) windowEpochRef.current += 1;
        const windowEpoch = windowEpochRef.current;
        setSnapshot((prev) => ({
          ...prev,
          sources,
          windowEpoch,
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
      if (!alive || !snapshotReady || connectAttemptedRef.current || !mayAct()) return;
      const current = connectionRef.current;
      if (current === null) return;
      connectAttemptedRef.current = true;
      if (ownerOf(current) !== undefined) return;
      const generation = genRef.current;
      void (async () => {
        let attempt: string | undefined;
        try {
          attempt = await api.prepareRoute(macId);
          if (
            !alive ||
            generation !== genRef.current ||
            !mayAct() ||
            ownerOf(connectionRef.current)
          ) {
            releaseAttempt(attempt);
            if (alive && connectionRef.current === current) {
              setSnapshot((prev) => ({
                ...prev,
                error: m(msg("Mirror paused. Try again to connect.")),
              }));
            }
            return;
          }
          attemptRef.current = attempt;
          await api.connectRoute(macId, attempt);
        } catch (error) {
          if (!alive || !mayAct()) return;
          if (attempt !== undefined && attemptRef.current !== attempt) return;
          if (attempt !== undefined) attemptRef.current = null;
          const latest = connectionRef.current;
          if (latest !== current && (attempt === undefined || ownerOf(latest) !== attempt)) return;
          if (attempt === undefined && genRef.current !== generation) return;
          setSnapshot((prev) => ({ ...prev, error: toMessage(error) }));
        }
      })();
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
      if (!eventSeen.sources && sources !== null && !sources.window.offered) {
        windowEpochRef.current += 1;
      }
      const windowEpoch = windowEpochRef.current;
      setSnapshot((prev) => {
        const nextSources = eventSeen.sources || sources === null ? prev.sources : sources;
        const nextShare = eventSeen.share || share === null ? prev.share : share;
        const failed = connection === null || sources === null || share === null;
        return {
          connection: nextConnection ?? prev.connection,
          sources: nextSources,
          windowEpoch,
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
  }, [macId, retry, mayAct]);

  const reload = useCallback(() => {
    const live = connectionRef.current;
    const attempt = attemptRef.current;
    if (attempt !== null && !(live?.phase === "connected" && live.owner === attempt)) {
      attemptRef.current = null;
      releaseAttempt(attempt);
    }
    setSnapshot((prev) => ({ ...prev, loading: true, error: null }));
    setRetry((value) => value + 1);
  }, []);

  /** Capture the current ownership for an intent that confirms later. */
  const captureToken = useCallback((): MirrorActionToken => {
    return { macId, gen: genRef.current, owner: ownerOf(connectionRef.current) };
  }, [macId]);

  const isActionCurrent = useCallback(
    (token: MirrorActionToken) =>
      mayAct() && genRef.current === token.gen && ownerOf(connectionRef.current) === token.owner,
    [mayAct],
  );

  /** Fail closed: verify this route still owns the live connection. */
  const checkOwnership = useCallback(
    async (token: MirrorActionToken): Promise<string | null> => {
      if (!isActionCurrent(token)) {
        return "The connection changed. Nothing was sent.";
      }
      let current: ConnectionState;
      try {
        current = await getAppShareMirror().getConnectionState();
      } catch {
        return "Could not confirm the connection. Nothing was sent.";
      }
      if (!isConnectionActionable(current, token.macId) || token.owner === undefined) {
        return "This Mac is no longer connected. Nothing was sent.";
      }
      if (!isActionCurrent(token) || ownerOf(current) !== token.owner) {
        return "The connection changed. Nothing was sent.";
      }
      return null;
    },
    [isActionCurrent],
  );

  const renderedOwner = ownerOf(snapshot.connection);
  const shareRoute = useCallback(
    async (selection: RouteShareSelection): Promise<MirrorActionResult> => {
      const token = captureToken();
      const windowRevoked = () =>
        selection.target !== "screen" && snapshot.windowEpoch !== windowEpochRef.current;
      if (token.owner !== renderedOwner || windowRevoked()) {
        return { ok: false, message: "The connection changed. Nothing was sent." };
      }
      const blocked = await checkOwnership(token);
      if (blocked !== null) return { ok: false, message: blocked };
      if (!isActionCurrent(token) || windowRevoked()) {
        return { ok: false, message: "The connection changed. Nothing was sent." };
      }
      if (token.owner === undefined) {
        return { ok: false, message: "This Mac is no longer connected. Nothing was sent." };
      }
      setActing(true);
      try {
        const api = getAppShareMirror();
        const focus = (routeFocusRef.current ??= api.beginRouteFocus(token.macId));
        if (focus === undefined) {
          return { ok: false, message: "Could not confirm the connection. Nothing was sent." };
        }
        await api.shareRoute(token.owner, focus, selection);
        return { ok: true };
      } catch (value) {
        return { ok: false, message: toMessage(value) };
      } finally {
        setActing(false);
      }
    },
    [captureToken, checkOwnership, isActionCurrent, renderedOwner, snapshot.windowEpoch],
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

  const stopAndDisconnect = useCallback(
    async (token = captureToken()): Promise<string | null> => {
      if (token.macId !== macId) return "The connection changed. Nothing was sent.";
      const blocked = await checkOwnership(token);
      if (blocked !== null) return blocked;
      const { owner } = token;
      if (owner === undefined) return "This Mac is no longer connected. Nothing was sent.";
      setDisconnecting(true);
      try {
        const api = getAppShareMirror();
        await api.stopSharingRoute(owner);
        // Stop may retire this connection. The same token fences the second call.
        await api.disconnectRoute(owner);
        return null;
      } catch (value) {
        return toMessage(value);
      } finally {
        setDisconnecting(false);
      }
    },
    [captureToken, checkOwnership, macId],
  );

  const sources = snapshot.sources ?? emptySources;
  return {
    ...snapshot,
    sources,
    acting,
    disconnecting,
    reload,
    captureToken,
    getWindowEpoch,
    shareRoute,
    requestWindowChoices,
    stopAndDisconnect,
  };
}
