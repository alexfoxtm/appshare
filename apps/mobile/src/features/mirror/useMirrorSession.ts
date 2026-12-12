import { msg } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from "react";

import { m } from "../../i18n/messages";

import {
  getAppShareMirror,
  getOptionalAppShareMirrorView,
  isMirrorError,
  type ConnectionState,
  type MirrorStartOutcome,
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
  readonly pendingWindow?: MirrorActionToken | null;
  readonly loading: boolean;
  readonly displaced?: boolean;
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

type ScreenPicture = { owner: string; id: string; label: string };

export type MirrorActionToken = {
  readonly macId: string;
  readonly gen: number;
  readonly owner: string | undefined;
};

type ConnectionFeedback = {
  owner?: string;
  phase: "preparing" | "connecting" | "connected" | "failed" | "closed";
  announced?: boolean;
};

type HomeFailureReader = NonNullable<ReturnType<typeof getAppShareMirror>["currentHomeRouteFailure"]>;
type HomeFailureCode = NonNullable<ReturnType<HomeFailureReader>>;

function isHomeFailure(code: string): code is HomeFailureCode {
  return (
    code === "homeIdentityUnavailable" ||
    code === "homePinMismatch" ||
    code === "homeRouteAmbiguous"
  );
}

type StartReader = ReturnType<typeof getAppShareMirror>["currentMirrorStartOutcome"];
type StartRejection = "superseded" | "homeRouteUnavailable" | "homeProtocolMismatch";

function startMessage(outcome: MirrorStartOutcome): string {
  switch (outcome) {
    case "emptyOffer":
      return m(msg("The Mac is not offering a mirror right now."));
    case "offerTimeout":
      return m(
        msg("No screen offer arrived in time. Check AppShare on your Mac and try again."),
      );
    case "screenLocked":
      return m(msg("Check that your Mac is unlocked and try again."));
    case "homeRouteUnavailable":
      return describeMirrorError(outcome);
    case "homeProtocolMismatch":
      return m(
        msg("The connection protocol didn’t match. Update AppShare on both devices and try again."),
      );
  }
}

// A notification can prompt a read, but only the dispatched call supplies its identity.
function createHomeDiagnosis() {
  let current: {
    macId: string;
    attempt: string;
    read: HomeFailureReader | undefined;
    readStart: StartReader;
    announced: boolean;
    mayAct: () => boolean;
    refused: boolean;
    rejected?: HomeFailureCode | StartRejection;
  } | null = null;
  let notify: (() => void) | undefined;

  function retire() {
    if (!current) return;
    current = null;
    notify?.();
  }

  return {
    subscribe(listener: () => void) {
      notify = listener;
      return () => {
        notify = undefined;
      };
    },
    retire,
    dispatch(
      macId: string,
      attempt: string,
      read: HomeFailureReader | undefined,
      readStart: StartReader,
      mayAct: () => boolean,
    ) {
      current = { macId, attempt, read, readStart, mayAct, refused: false, announced: false };
    },
    observe(connection: ConnectionState) {
      if (!current) return;
      if (connection.phase === "idle" || connection.macId !== current.macId || !current.mayAct()) {
        retire();
      } else if (
        connection.phase === "closed" &&
        connection.reason === "refused" &&
        connection.willRetry === false &&
        ownerOf(connection) === undefined
      ) {
        current.refused = true;
        notify?.();
      } else if (
        connection.phase === "connected" &&
        connection.owner === current.attempt &&
        current.readStart
      ) {
        current.read = undefined;
      } else if (connection.phase !== "connecting" || connection.owner !== current.attempt) {
        retire();
      }
    },
    settle(attempt: string, rejected?: HomeFailureCode | StartRejection, opened = false) {
      if (current?.attempt !== attempt) return;
      if (opened && current.readStart && current.mayAct()) {
        current.read = undefined;
        return;
      }
      if (!rejected || !current.mayAct()) return retire();
      current.rejected = rejected;
      notify?.();
    },
    takeAnnouncement(macId: string, mayAct: () => boolean, outcome: MirrorStartOutcome) {
      if (!current || current.announced || this.snapshot(macId, mayAct) !== outcome) return false;
      current.announced = true;
      return true;
    },
    snapshot(macId: string, mayAct: () => boolean) {
      if (
        !current ||
        current.macId !== macId ||
        current.mayAct !== mayAct ||
        !mayAct() ||
        (!current.refused && !current.rejected)
      ) {
        return null;
      }
      const start = current.readStart?.(macId, current.attempt);
      if (start) {
        const expected =
          start === "homeRouteUnavailable" || start === "homeProtocolMismatch" ? start : "superseded";
        return current.rejected && current.rejected !== expected ? false : start;
      }
      // Admission can reject before opening, without a matching close or a native record.
      if (current.rejected && !isHomeFailure(current.rejected) && !current.refused) {
        return "connectionFailed" as const;
      }
      const code = current.read?.(macId, current.attempt) ?? null;
      // A rejected call must still wake generic failure feedback when proof is unavailable.
      return current.rejected && current.rejected !== code ? false : code;
    },
  };
}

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
  revision: string,
  active = true,
  isRouteActive?: () => boolean,
  subscribeToRouteInactive?: (retire: () => void) => () => void,
  readerEnabled: boolean | null = false,
  announce?: (text: string) => void,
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
  const [diagnosis] = useState(createHomeDiagnosis);
  const [acting, setActing] = useState(false);
  const [confirmed, setConfirmed] = useState<ScreenPicture | null>(null);
  const [switchingTo, setSwitchingTo] = useState<string | null>(null);
  const shareRef = useRef<{ dispatched: boolean; silent: boolean } | null>(null);
  const macWindowRef = useRef<MirrorActionToken | null>(null);
  const resultRef = useRef<MirrorActionResult | null>(null);
  const teardownRef = useRef(false);
  const [disconnecting, setDisconnecting] = useState(false);
  const [retry, setRetry] = useState<symbol | null>(null);
  const pendingRetryRef = useRef<symbol | null>(null);
  const genRef = useRef(0);
  // React may batch a revoke and reoffer into a single offered render.
  const windowEpochRef = useRef(0);
  const getWindowEpoch = useCallback(() => windowEpochRef.current, []);
  /** Latest connection seen by an event or a getter, across effect runs. */
  const connectionRef = useRef<ConnectionState | null>(null);
  // A default start has no display ID. Bind it to the native snapshot the user saw.
  const sourcesRef = useRef<Sources | null>(null);
  const feedbackRef = useRef<ConnectionFeedback | null>(null);
  const attemptRef = useRef<string | null>(null);
  const routeFocusRef = useRef<string | undefined>(undefined);
  const activeRef = useRef(active);
  const connectAttemptedRef = useRef(false);

  const mayAct = useCallback(
    () => activeRef.current && (isRouteActive?.() ?? true),
    [isRouteActive],
  );

  const homeFailure = useSyncExternalStore(diagnosis.subscribe, () =>
    active ? diagnosis.snapshot(macId, mayAct) : null,
  );

  const startOutcome =
    homeFailure && homeFailure !== "connectionFailed" && !isHomeFailure(homeFailure)
      ? homeFailure
      : null;
  const startLine = startOutcome && !snapshot.error ? startMessage(startOutcome) : null;

  // Blur revokes unsent work. A sent request still owns the next native settlement.
  const silenceShare = useCallback(() => {
    resultRef.current = null;
    setSwitchingTo(null);
    if (shareRef.current?.dispatched) {
      shareRef.current.silent = true;
    } else {
      shareRef.current = null;
      setActing(false);
    }
  }, []);

  const retireWindow = useCallback(() => {
    if (!macWindowRef.current) return;
    macWindowRef.current = null;
    sourcesRef.current = null;
    setSnapshot((prev) => ({
      ...prev,
      pendingWindow: null,
      share: { phase: "ended", reason: "stopped" },
      sources: null,
    }));
  }, []);

  const retireShare = useCallback(() => {
    retireWindow();
    shareRef.current = null;
    silenceShare();
    setConfirmed(null);
  }, [retireWindow, silenceShare]);

  const retireRouteFocus = useCallback(() => {
    activeRef.current = false;
    diagnosis.retire();
    retireShare();
    pendingRetryRef.current = null;
    feedbackRef.current = null;
    genRef.current += 1;
    const focus = routeFocusRef.current;
    routeFocusRef.current = undefined;
    if (focus !== undefined) getAppShareMirror().endRouteFocus(focus);
    const attempt = attemptRef.current;
    attemptRef.current = null;
    if (attempt !== null) releaseAttempt(attempt);
  }, [retireShare, diagnosis]);

  const retire = useCallback(() => {
    retireRouteFocus();
    connectionRef.current = null;
    sourcesRef.current = null;
    setSnapshot((prev) => ({
      ...prev, connection: null, sources: null, share: null, loading: false,
      error: null, unavailableNotice: null,
    }));
  }, [retireRouteFocus]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a new selected revision owns a new native attempt
  useLayoutEffect(() => {
    activeRef.current = isRouteActive?.() ?? true;
    return retireRouteFocus;
  }, [macId, revision, isRouteActive, retireRouteFocus]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- React can batch a blur and refocus, so also retire at the event
  useLayoutEffect(() => {
    if (!active) retire();
  }, [active, retire]);

  useLayoutEffect(
    () => subscribeToRouteInactive?.(retire),
    [retire, subscribeToRouteInactive],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native session subscription in step while the route mounts
  useEffect(() => {
    let alive = true;
    let snapshotReady = false;
    genRef.current += 1;
    connectAttemptedRef.current = false;
    // Channels that received an event after subscribing; stale getter values
    // for those channels are dropped in favour of the event state.
    let connectionSeen = false;
    let api: ReturnType<typeof getAppShareMirror>;
    try {
      api = getAppShareMirror();
    } catch (value) {
      setSnapshot((prev) => ({ ...prev, loading: false, error: toMessage(value) }));
      return;
    }
    const foreign = (state: ConnectionState) =>
      state.phase !== "idle" && state.phase !== "closed" &&
      (state.macId !== macId || !state.owner || state.owner !== attemptRef.current);
    const rejectForeign = () => {
      retireRouteFocus();
      connectionRef.current = null;
      sourcesRef.current = null;
      setSnapshot((prev) => ({
        ...prev, loading: false, connection: null, sources: null, share: null,
        displaced: true, error: describeMirrorError("busy"), unavailableNotice: null,
      }));
    };
    const acceptConnection = (connection: ConnectionState) => {
      if (
        ownerOf(connectionRef.current) !== ownerOf(connection) ||
        !isConnectionActionable(connection, macId) ||
        (connection.phase !== "connected" && macWindowRef.current !== null)
      ) {
        retireShare();
      }
      if (connection.phase !== "connected" && sourcesRef.current?.window.macApproval) {
        sourcesRef.current = null;
        setSnapshot((prev) => ({ ...prev, sources: null }));
      }
      connectionRef.current = connection;
    };
    const listeners = [
      api.addListener("onConnectionStateChanged", (connection) => {
        if (!alive || !mayAct()) return;
        connectionSeen = true;
        if (foreign(connection)) return rejectForeign();
        if (ownerOf(connection) !== undefined) pendingRetryRef.current = null;
        if (shouldInvalidatePending(connectionRef.current, connection, macId)) {
          genRef.current += 1;
        }
        const feedback = feedbackRef.current;
        if (feedback) {
          const previous = connectionRef.current;
          if (connection.phase === "idle" || connection.macId !== macId || !mayAct()) {
            feedbackRef.current = null;
          } else if (connection.phase === "closed") {
            // Close carries no owner. Consume the edge from our live attempt only once.
            if (feedback.phase !== "failed" && feedback.phase !== "closed") {
              const failed =
                feedback.owner &&
                ownerOf(previous) === feedback.owner &&
                connection.reason !== "userDisconnected" &&
                connection.reason !== "cancelled";
              feedbackRef.current = failed
                ? { phase: feedback.phase === "connected" ? "closed" : "failed" }
                : null;
            }
          } else if (!feedback.owner || connection.owner !== feedback.owner) {
            feedbackRef.current = null;
          } else if (connection.phase === "connecting" && feedback.phase === "preparing") {
            feedback.phase = "connecting";
          } else if (connection.phase === "connected" && feedback.phase !== "connected") {
            feedbackRef.current = { phase: "connected", owner: feedback.owner };
          }
        }
        diagnosis.observe(connection);
        acceptConnection(connection);
        setSnapshot((prev) => ({ ...prev, connection }));
      }),
      api.addListener("onSourcesChanged", (sources) => {
        if (!alive || !mayAct() || !attemptRef.current) return;
        if (macWindowRef.current) {
          if (!sources.unavailable) return;
          retireShare();
        }
        if (
          sources.window.macApproval !== undefined &&
          (sources.window.macApproval !== true ||
            sources.window.offered !== false ||
            sources.window.offer !== undefined ||
            sources.siblings.length !== 0)
        ) {
          sources = { ...sources, window: { offered: false }, siblings: [] };
        }
        sourcesRef.current = sources;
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
        if (!alive || !mayAct() || !attemptRef.current) return;
        if (share.phase === "none" || share.phase === "ended") {
          retireShare();
        } else {
          // Window events have no owner. Only the dispatched promise can confirm this picture.
          if (macWindowRef.current) return;
          if ("target" in share && share.target === "window" && !sourcesRef.current?.window.offered)
            return;
          if (sourcesRef.current?.window.macApproval) windowEpochRef.current += 1;
        }
        if (share.phase === "sharing" && share.target === "window") setConfirmed(null);
        setSnapshot((prev) => ({ ...prev, share }));
      }),
    ];
    const tryConnect = () => {
      if (!alive || !snapshotReady || connectAttemptedRef.current || !mayAct()) return;
      const current = connectionRef.current;
      if (current === null) return;
      connectAttemptedRef.current = true;
      if (ownerOf(current) !== undefined) return;
      // Blur or a newer owner can come and go while Retry waits for its snapshot.
      if (retry !== pendingRetryRef.current) {
        if (current.phase === "idle") {
          setSnapshot((prev) => ({
            ...prev,
            error: m(msg("Mirror paused. Try again to connect.")),
          }));
        }
        return;
      }
      const readFailure = api.currentHomeRouteFailure;
      const readStart = api.currentMirrorStartOutcome;
      const feedback: ConnectionFeedback = { phase: "preparing" };
      feedbackRef.current = feedback;
      const generation = genRef.current;
      void (async () => {
        let attempt: string | undefined;
        try {
          attempt = await api.prepareHomeRoute(macId, revision);
          if (typeof attempt !== "string" || !attempt.trim()) {
            attempt = undefined;
            throw { code: "notConnected" };
          }
          if (
            !alive ||
            retry !== pendingRetryRef.current ||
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
          feedback.owner = attempt;
          attemptRef.current = attempt;
          if ((readFailure || readStart) && attempt) {
            diagnosis.dispatch(macId, attempt, readFailure, readStart, mayAct);
          }
          await api.connectRoute(macId, attempt);
          if (alive && (readFailure || readStart)) diagnosis.settle(attempt, undefined, true);
        } catch (error) {
          if (!alive || !mayAct()) return;
          if (attempt !== undefined && attemptRef.current !== attempt) return;
          if (attempt !== undefined) attemptRef.current = null;
          const rejected =
            readFailure && isMirrorError(error) && isHomeFailure(error.code) ? error.code : undefined;
          const startRejection =
            readStart &&
            attempt &&
            isMirrorError(error) &&
            (error.code === "homeRouteUnavailable" ||
              error.code === "homeProtocolMismatch" ||
              error.code === "superseded")
              ? error.code
              : undefined;
          if (attempt !== undefined && (readFailure || readStart)) {
            diagnosis.settle(attempt, rejected ?? startRejection);
          }
          const latest = connectionRef.current;
          if (latest !== current && (attempt === undefined || ownerOf(latest) !== attempt)) return;
          if (attempt === undefined && genRef.current !== generation) return;
          if (feedbackRef.current === feedback) feedbackRef.current = { phase: "failed" };
          if ((rejected && attempt !== undefined) || startRejection) return;
          setSnapshot((prev) => ({ ...prev, error: toMessage(error) }));
        }
      })();
    };

    // Each getter stands alone: one rejection must not skip the others.
    void (async () => {
      const [connection, sources, share] = await Promise.all([
        api.getConnectionState().catch(() => null),
        api.getSources().catch(() => null),
        api.getShareState().catch(() => null),
      ]);
      if (!alive || !mayAct()) return;
      // Fresh only: a failed getter with no event never admits a connect from
      // a value retained by an earlier run.
      const nextConnection = connectionSeen ? connectionRef.current : connection;
      if (nextConnection && foreign(nextConnection)) return rejectForeign();
      if (!connectionSeen && connection !== null) diagnosis.observe(connection);
      if (!connectionSeen && nextConnection !== null) acceptConnection(nextConnection);
      snapshotReady = nextConnection !== null;
      // Initial singleton getters can describe a previous viewer. Only the new attempt supplies offers.
      sourcesRef.current = null;
      setSnapshot((prev) => ({
        ...prev,
        connection: nextConnection,
        sources: null,
        share: null,
        loading: false,
        error: connection === null || sources === null || share === null
          ? "Could not load the session. Some controls may be stale." : null,
        unavailableNotice: null,
      }));
      tryConnect();
    })();
    return () => {
      alive = false;
      diagnosis.retire();
      retireShare();
      feedbackRef.current = null;
      // Invalidate pending work synchronously at unmount: a check captured
      // before this cleanup must not act after the route is gone.
      genRef.current += 1;

      for (const listener of listeners) listener.remove();
    };
  }, [macId, revision, retry, mayAct, retireShare, diagnosis, retireRouteFocus]);

  const renderedOwner = ownerOf(snapshot.connection);
  useEffect(() => {
    const feedback = feedbackRef.current;
    if (readerEnabled === null || !mayAct() || !announce) return;
    if (startOutcome && startLine) {
      if (feedback) feedback.announced = true;
      if (diagnosis.takeAnnouncement(macId, mayAct, startOutcome) && readerEnabled) announce(startLine);
      return;
    }
    if (!feedback || feedback.announced) return;
    if (feedback.phase === "preparing") return;
    if (feedback.phase !== "connected") {
      feedback.announced = true;
      if (!readerEnabled) return;
      if (feedback.phase === "connecting") announce(m(msg("Connecting…")));
      else if (feedback.phase === "failed") announce(m(msg("Connection failed")));
      else announce(m(msg("The mirror connection closed.")));
      return;
    }
    if (
      snapshot.share?.phase !== "sharing" ||
      snapshot.connection?.phase !== "connected" ||
      renderedOwner !== feedback.owner
    )
      return;
    if (!readerEnabled || !getOptionalAppShareMirrorView()) {
      feedback.announced = true;
      return;
    }
    // Share events and frame callbacks lack an owner. Confirm the local session once.
    let current = true;
    const windowOwner = macWindowRef.current;
    const api = getAppShareMirror();
    void (async () => {
      const share = await api.getShareState().catch(() => null);
      if (!current || share?.phase !== "sharing" || feedbackRef.current !== feedback) return;
      const live = await api.getConnectionState().catch(() => null);
      if (
        current &&
        mayAct() &&
        feedbackRef.current === feedback &&
        macWindowRef.current === windowOwner &&
        (!windowOwner || share.target === "window") &&
        live?.phase === "connected" &&
        live.macId === macId &&
        live.owner === feedback.owner
      ) {
        feedback.announced = true;
        announce(m(msg("Mirror is ready.")));
      }
    })();
    return () => {
      current = false;
    };
  }, [
    announce,
    macId,
    mayAct,
    readerEnabled,
    snapshot.connection?.phase,
    renderedOwner,
    snapshot.error,
    homeFailure,
    diagnosis,
    startOutcome,
    startLine,
    snapshot.share?.phase,
  ]);

  const reload = useCallback(() => {
    if (!mayAct() || ownerOf(connectionRef.current) !== undefined) return;
    diagnosis.retire();
    feedbackRef.current = null;
    const attempt = attemptRef.current;
    if (attempt !== null) {
      attemptRef.current = null;
      releaseAttempt(attempt);
    }
    setSnapshot((prev) => ({ ...prev, loading: true, error: null }));
    pendingRetryRef.current = Symbol();
    setRetry(pendingRetryRef.current);
  }, [mayAct, diagnosis]);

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
    async (token: MirrorActionToken, requireConnected = false): Promise<string | null> => {
      if (!isActionCurrent(token)) {
        return "The connection changed. Nothing was sent.";
      }
      let current: ConnectionState;
      try {
        current = await getAppShareMirror().getConnectionState();
      } catch {
        return "Could not confirm the connection. Nothing was sent.";
      }
      if (
        !isConnectionActionable(current, token.macId) || token.owner === undefined ||
        (requireConnected && current.phase !== "connected")
      ) {
        return "This Mac is no longer connected. Nothing was sent.";
      }
      if (!isActionCurrent(token) || ownerOf(current) !== token.owner) {
        return "The connection changed. Nothing was sent.";
      }
      return null;
    },
    [isActionCurrent],
  );

  const shownScreen =
    confirmed?.owner === renderedOwner &&
    isConnectionActionable(snapshot.connection, macId) &&
    snapshot.share?.phase === "sharing" &&
    snapshot.share.target === "screen"
      ? confirmed
      : null;

  // Settlement and the picker continuation run in separate microtasks.
  const isCurrentShareResult = useCallback(
    (result: MirrorActionResult) => resultRef.current === result && mayAct(),
    [mayAct],
  );

  const canRequestWindow =
    active &&
    !acting &&
    !disconnecting &&
    !snapshot.loading &&
    snapshot.connection?.phase === "connected" &&
    snapshot.connection.macId === macId &&
    !!renderedOwner &&
    (snapshot.share === null || snapshot.share.phase === "none") &&
    snapshot.sources?.unavailable === undefined &&
    snapshot.sources?.window.macApproval === true &&
    snapshot.sources.screen.canControl === false &&
    snapshot.sources.screen.canSelectSpaces !== true &&
    snapshot.sources.screen.spacesOwnership === undefined &&
    getOptionalAppShareMirrorView() !== null;

  const shareRoute = useCallback(
    async (selection: RouteShareSelection, label?: string): Promise<MirrorActionResult | null> => {
      if (shareRef.current || teardownRef.current || macWindowRef.current) return null;
      const macWindow = selection.target === "macWindow";
      if (macWindow && (!canRequestWindow || Object.keys(selection).length !== 1)) return null;
      const token = captureToken();
      const { owner } = token;
      const windowRevoked = () =>
        selection.target !== "screen" && snapshot.windowEpoch !== windowEpochRef.current;
      const staleStart = () =>
        selection.target === "screen" &&
        selection.displayId === undefined &&
        (snapshot.sources === null || snapshot.sources !== sourcesRef.current);
      const eligible = () =>
        isActionCurrent(token) &&
        isConnectionActionable(connectionRef.current, token.macId) &&
        (!macWindow ||
          (connectionRef.current?.phase === "connected" &&
            attemptRef.current === owner &&
            snapshot.sources === sourcesRef.current)) &&
        !staleStart() &&
        !windowRevoked();
      if (owner === undefined || owner !== renderedOwner || !eligible()) return null;

      const request = { dispatched: false, silent: false };
      shareRef.current = request;
      resultRef.current = null;
      setActing(true);
      const finish = (result: MirrorActionResult) => {
        if (shareRef.current !== request) return null;
        if (!request.silent && isActionCurrent(token)) resultRef.current = result;
        return result;
      };
      try {
        const blocked = await checkOwnership(token, macWindow);
        if (shareRef.current !== request || !eligible()) return null;
        if (blocked !== null) return finish({ ok: false, message: blocked });
        const api = getAppShareMirror();
        const focus = routeFocusRef.current ?? api.beginRouteFocus(token.macId);
        if (shareRef.current !== request || !eligible()) {
          if (focus !== undefined && routeFocusRef.current !== focus) api.endRouteFocus(focus);
          return null;
        }
        if (focus === undefined || (macWindow && (typeof focus !== "string" || !focus.trim()))) {
          return finish({ ok: false, message: "Could not confirm the connection. Nothing was sent." });
        }
        routeFocusRef.current = focus;
        const picture =
          selection.target === "screen" && selection.displayId !== undefined && label?.trim()
            ? { owner, id: selection.displayId, label }
            : null;
        request.dispatched = true;
        if (picture && shownScreen && picture.id !== shownScreen.id) setSwitchingTo(picture.label);
        if (macWindow) {
          macWindowRef.current = token;
          sourcesRef.current = null;
          setSnapshot((prev) => ({
            ...prev,
            pendingWindow: token,
            sources: null,
            share: { phase: "starting", target: "window" },
          }));
        }
        await api.shareRoute(owner, focus, macWindow ? { target: "macWindow" } : selection);
        // Native resolves after surface acceptance or a regrant of the running picture.
        if (shareRef.current !== request) return null;
        if (macWindow) {
          const share = await api.getShareState();
          const lostOwner = await checkOwnership(token, true);
          if (shareRef.current !== request || macWindowRef.current !== token) return null;
          if (
            lostOwner !== null || routeFocusRef.current !== focus ||
            share?.phase !== "sharing" || share.target !== "window" ||
            typeof share.app !== "string" || typeof share.title !== "string" ||
            !Number.isFinite(share.picture?.width) || !Number.isFinite(share.picture?.height) ||
            share.picture.width <= 0 || share.picture.height <= 0
          ) {
            throw { code: "noPicture" };
          }
          setSnapshot((prev) => ({ ...prev, pendingWindow: null, share }));
        }
        setConfirmed(picture);
        return finish({ ok: true });
      } catch (value) {
        if (macWindowRef.current === token) {
          retireWindow();
          void getAppShareMirror().stopSharingRoute(owner).catch(() => releaseAttempt(owner));
        }
        return finish({ ok: false, message: toMessage(value) });
      } finally {
        if (shareRef.current === request) {
          shareRef.current = null;
          setSwitchingTo(null);
          setActing(false);
        }
      }
    },
    [
      canRequestWindow,
      captureToken,
      checkOwnership,
      retireWindow,
      isActionCurrent,
      renderedOwner,
      shownScreen,
      snapshot.sources,
      snapshot.windowEpoch,
    ],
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

  const cancelWindow = useCallback(() => {
    const token = snapshot.pendingWindow;
    if (
      !token?.owner ||
      macWindowRef.current !== token ||
      !shareRef.current ||
      teardownRef.current ||
      !isActionCurrent(token)
    ) return;
    retireShare();
    const api = getAppShareMirror();
    // Revoke queued admission as well as a start already waiting on the Mac.
    const focus = routeFocusRef.current;
    routeFocusRef.current = undefined;
    if (focus !== undefined) api.endRouteFocus(focus);
    const owner = token.owner;
    void api.stopSharingRoute(owner).catch(() => releaseAttempt(owner));
  }, [snapshot.pendingWindow, isActionCurrent, retireShare]);

  const stopAndDisconnect = useCallback(
    async (token = captureToken()): Promise<string | null> => {
      if (token.macId !== macId) return "The connection changed. Nothing was sent.";
      const blocked = await checkOwnership(token);
      if (blocked !== null) return blocked;
      const { owner } = token;
      if (owner === undefined) return "This Mac is no longer connected. Nothing was sent.";
      if (!isActionCurrent(token) || teardownRef.current) {
        return "The connection changed. Nothing was sent.";
      }
      teardownRef.current = true;
      if (macWindowRef.current) retireShare();
      else silenceShare();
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
        teardownRef.current = false;
        setDisconnecting(false);
      }
    },
    [captureToken, checkOwnership, isActionCurrent, macId, retireShare, silenceShare],
  );

  const sources = snapshot.sources ?? emptySources;
  return {
    ...snapshot,
    error: snapshot.error ?? startLine ?? (homeFailure ? describeMirrorError(homeFailure) : null),
    sources,
    acting,
    shownScreen,
    canRequestWindow,
    cancelWindow,
    switchingTo: shownScreen ? switchingTo : null,
    isCurrentShareResult,
    disconnecting,
    reload,
    captureToken,
    getWindowEpoch,
    shareRoute,
    requestWindowChoices,
    stopAndDisconnect,
  };
}
