import { useFocusEffect } from "@react-navigation/native";
import type { NativeStackNavigationProp } from "@react-navigation/native-stack";
import * as Network from "expo-network";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { AccessibilityInfo, AppState } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../../Stack";
import { AppActivityIndicator } from "../../../components/ui/AppActivityIndicator";
import { AppText as Text } from "../../../components/ui/AppText";
import { Button } from "../../../components/ui/Button";
import { confirm } from "../../../components/ui/Dialog";
import { useDuoEdgeRail } from "../../../components/ui/DuoEdgeRail";
import { ListRowLayout } from "../../../components/ui/ListRowLayout";
import { RowPressable } from "../../../components/ui/RowPressable";
import { ScreenScrollView as ScrollView } from "../../../components/ui/ScreenScrollView";
import { MOBILE_LIST_TEXT_COLUMN } from "../../../lib/designTokens";
import { useNavigationContentClearance } from "../../navigation/useNavigationContentClearance";
import { SettingsScreen } from "../components/SettingsScreen";
import { SettingsSection } from "../components/SettingsSection";
import {
  accountStateOf,
  APP_SHARE_SAMPLE_FRESH_MS,
  presentAppShareAccount,
  presentAppSharePath,
  recoverPendingSignOut,
  signOutAvailable,
  type AppShareAccountStatus,
  type AppSharePathInterface,
  type AppSharePathPresentation,
  type AppSharePathTransport,
  type AppShareSignInAttempt,
  type AppShareSignOutResult,
  type AppShareStatusRead,
  type PendingSignOutRecovery,
} from "./appshareNetworkManagement";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import { useAppShareNetworkManagement } from "./useAppShareNetworkManagement";

/** Honest one-line state for a sign-out attempt. */
function signOutNotice(gt: ReturnType<typeof useGT>, result: AppShareSignOutResult): string {
  switch (result.kind) {
    case "signed-out":
      switch (result.removal.marker) {
        case "remote-revocation-unconfirmed":
          return gt`The sign-out completed on this device. Remote sign-out couldn't be confirmed.`;
        case "logout-preference":
          return gt`The sign-out completed on this device. Couldn't save the auto-start setting.`;
        default:
          return gt`The sign-out completed on this device.`;
      }
    case "pending":
      return gt`AppShare Network is still finishing. Check the status before trying again.`;
    case "not-signed-out":
      return accountStateOf(result.status) === "signed-in"
        ? gt`Still signed in. AppShare Network didn't confirm the sign-out.`
        : gt`Couldn't confirm the sign-out. Check the account state again.`;
    case "superseded":
      return gt`A newer network change replaced the sign-out. Check the account state.`;
    case "failed":
      return gt`Couldn't sign out. Try again.`;
    case "unavailable":
      return gt`AppShare Network isn't available in this build.`;
  }
}

function interfaceLabel(gt: ReturnType<typeof useGT>, kind: AppSharePathInterface): string {
  switch (kind) {
    case "wifi":
      return gt`Wi-Fi`;
    case "cellular":
      return gt`Cellular`;
    case "ethernet":
      return gt`Ethernet`;
    case "unknown":
      return gt`Unknown`;
  }
}

/**
 * The route in use, exactly as native reported it. A reported relay or
 * direct route names itself with its region; otherwise only the reported kind
 * remains, and a path native never described says the Mac path is unavailable.
 * No relay or direct route is ever inferred from the kind or the underlay.
 */
function connectionPathLabel(gt: ReturnType<typeof useGT>, path: AppSharePathPresentation): string {
  // A stale record is dropped whole by the projection: its kind, route and
  // addresses are no longer evidence. Say that instead of a route name.
  if (path.unconfirmed) return gt`Not confirmed`;
  if (path.via === "derp") {
    return path.region ? gt`DERP relay · ${{ region: path.region }}` : gt`DERP relay`;
  }
  if (path.via === "direct") {
    return path.kind === "local" ? gt`Local network · Direct` : gt`Direct`;
  }
  if (path.kind === "local") return gt`Local network`;
  if (path.kind === "overlay") return gt`AppShare Network`;
  return gt`No Mac connection reported`;
}

function DiagnosticValue({ children }: { children: string }) {
  return (
    <Text selectable textRole="footnote" className="text-foreground-muted">
      {children}
    </Text>
  );
}

function ConnectionPathSection({ path }: { path: AppSharePathPresentation }) {
  const gt = useGT();
  const footer = path.unconfirmed
    ? gt`Open a saved Mac to check the connection.`
    : path.kind === "local"
      ? gt`Connected locally.`
      : path.kind === "overlay"
        ? gt`Your Mac is connected through AppShare Network.`
        : gt`Open a saved Mac or add one. Can’t connect? Wake your Mac and check both accounts.`;
  return (
    <SettingsSection footer={footer} footerAccessibilityLiveRegion="polite">
      <ListRowLayout
        icon="point.3.connected.trianglepath.dotted"
        label={gt`Connection`}
        labelAccessibilityRole="header"
        meta={<DiagnosticValue>{connectionPathLabel(gt, path)}</DiagnosticValue>}
      />
    </SettingsSection>
  );
}

function ConnectionDetails({ path }: { path: AppSharePathPresentation }) {
  const gt = useGT();
  if (
    !path.interface &&
    !path.tailnetAddress &&
    !path.peerEndpoint &&
    !path.localAddress &&
    !path.peerAddress
  )
    return null;
  return (
    <SettingsSection title={gt`Connection path`}>
      {path.interface ? (
        <ListRowLayout label={gt`Interface`} detail={interfaceLabel(gt, path.interface)} />
      ) : null}
      {path.tailnetAddress ? (
        <ListRowLayout
          label={gt`Tailnet IP`}
          meta={<DiagnosticValue>{path.tailnetAddress}</DiagnosticValue>}
        />
      ) : null}
      {path.peerEndpoint ? (
        <ListRowLayout
          label={gt`Peer endpoint`}
          meta={<DiagnosticValue>{path.peerEndpoint}</DiagnosticValue>}
        />
      ) : null}
      {path.localAddress ? (
        <ListRowLayout
          label={gt`This device`}
          meta={<DiagnosticValue>{path.localAddress}</DiagnosticValue>}
        />
      ) : null}
      {path.peerAddress ? (
        <ListRowLayout
          label={gt`Mac`}
          meta={<DiagnosticValue>{path.peerAddress}</DiagnosticValue>}
        />
      ) : null}
    </SettingsSection>
  );
}

/** Compact duration for a native-reported age; never a predicted value. */
function durationText(ageMs: number): string {
  if (ageMs < 10_000) return `${Math.round(ageMs)} ms`;
  if (ageMs < 60_000) return `${Math.round(ageMs / 1_000)} s`;
  if (ageMs < 3_600_000) return `${Math.round(ageMs / 60_000)} min`;
  return `${Math.round(ageMs / 3_600_000)} h`;
}

function transportLabel(gt: ReturnType<typeof useGT>, transport: AppSharePathTransport): string {
  switch (transport) {
    case "tcp":
      return gt`TCP`;
    case "udp":
      return gt`UDP`;
    case "unknown":
      return gt`Unknown`;
  }
}

/**
 * The latency native measured for the path in use. Values are shown exactly as
 * reported: a missing metric is Unavailable, a missing transport is Unknown.
 * An old sample never reaches this section: the projection above drops it
 * before render, so nothing here is estimated.
 */
function ConnectionQualitySection({ path }: { path: AppSharePathPresentation }) {
  const gt = useGT();
  const hasSample = path.rttMs !== null && path.sampleAgeMs !== null;
  if (!hasSample) return null;
  const footer = gt`Measured while opening the connection to your Mac.`;
  return (
    <SettingsSection title={gt`Connection quality`} footer={footer}>
      <ListRowLayout
        icon="timer"
        label={gt`Round trip`}
        detail={path.rttMs === null ? gt`Unavailable` : gt`${{ ms: Math.round(path.rttMs) }} ms`}
      />
      <ListRowLayout
        label={gt`Sample age`}
        detail={
          path.sampleAgeMs === null
            ? gt`Unavailable`
            : gt`${{ age: durationText(path.sampleAgeMs) }} ago`
        }
      />
      <ListRowLayout label={gt`Transport`} detail={transportLabel(gt, path.transport)} />
    </SettingsSection>
  );
}

// A stale or expired observation is dropped whole by presentAppSharePath:
// no interface, route, region, address, endpoint or measured value survives.

export function SettingsAppShareNetworkRouteScreen({
  navigation,
}: {
  navigation?: NativeStackNavigationProp<RootStackParamList, "SettingsAppShareNetwork">;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  // The Duo's page body is already narrowed by the rail's one right band.
  // Charging the window's right safe area again inside it would double the
  // inset, so the content keeps only its own gutter there.
  const duoRail = useDuoEdgeRail();
  const contentInsets = duoRail ? { ...insets, right: 0 } : insets;
  const navigationClearance = useNavigationContentClearance();
  const management = useAppShareNetworkManagement();
  const [read, setRead] = useState<AppShareStatusRead | null>(null);
  /** When [read] was received from native; a reported sample ages from here. */
  const readReceivedAt = useRef(0);
  /** Identifies the exact read an expiry timer belongs to. */
  const observation = useRef(0);
  /** The shown sample outlived its freshness window while the screen idled. */
  const [pathExpired, setPathExpired] = useState(false);
  const [focused, setFocused] = useState(false);
  const [offline, setOffline] = useState(false);
  const confirmation = useRef<{ status: AppShareAccountStatus } | null>(null);
  const applyRead = useCallback((next: AppShareStatusRead) => {
    const target = confirmation.current?.status;
    if (
      target &&
      (next.kind !== "status" ||
        !signOutAvailable(next.status) ||
        target.account !== next.status.account ||
        target.tailnet !== next.status.tailnet ||
        target.selfID !== next.status.selfID ||
        target.generation !== next.status.generation)
    ) {
      confirmation.current = null;
    }
    observation.current += 1;
    readReceivedAt.current = Date.now();
    setPathExpired(false);
    setRead(next);
  }, []);
  const [signingOut, setSigningOut] = useState(false);
  /** A logout ticket kept until exact terminal evidence or explicit recovery. */
  const [pendingSignOut, setPendingSignOut] = useState<{
    readonly generation: number | null;
  } | null>(null);
  /** Async callbacks read the ticket here, so focus refresh is not re-triggered by it. */
  const pendingSignOutRef = useRef<{ readonly generation: number | null } | null>(null);
  const updatePendingSignOut = useCallback(
    (next: { readonly generation: number | null } | null) => {
      pendingSignOutRef.current = next;
      setPendingSignOut(next);
    },
    [],
  );
  const [notice, setNoticeText] = useState<string | null>(null);
  const canAnnounce = useRef<(() => boolean) | null>(null);
  const pendingAnnouncement = useRef<string | null>(null);
  const setNotice = useCallback((text: string | null) => {
    // Resume or gesture cancellation can precede the commit of an already stale notice.
    pendingAnnouncement.current = text && canAnnounce.current?.() ? text : null;
    setNoticeText(text);
  }, []);
  const mounted = useRef(true);
  /** Only the newest status read may update the page. */
  const readGeneration = useRef(0);
  /** Synchronous ownership: two taps in one frame cannot both send logout. */
  const signingOutRef = useRef(false);
  const [signingIn, setSigningIn] = useState<AppShareSignInAttempt | null>(null);
  const [stopping, setStopping] = useState(false);
  /** The one live sign-in wait; a newer attempt or blur retires it by owner. */
  const signInAttempt = useRef<AppShareSignInAttempt | null>(null);
  const signInOwner = useRef(0);
  const signingInRef = useRef(false);
  const stoppingRef = useRef(false);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- native dialogs and network calls can return after unmount
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- native Back can start and cancel while the route stays focused
  useLayoutEffect(() => {
    if (!navigation) return;
    let closing = false;
    canAnnounce.current = () =>
      !closing && navigation.isFocused() && AppState.currentState === "active";
    const stopTransition = navigation.addListener("transitionStart", ({ data }) => {
      closing = data.closing;
      if (closing) pendingAnnouncement.current = null;
    });
    const stopCancel = navigation.addListener("gestureCancel", () => {
      closing = false;
    });
    return () => {
      canAnnounce.current = null;
      pendingAnnouncement.current = null;
      stopTransition();
      stopCancel();
    };
  }, [navigation]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- announce only once the notice is on screen
  useEffect(() => {
    if (!notice || pendingAnnouncement.current !== notice) return;
    pendingAnnouncement.current = null;
    if (canAnnounce.current?.()) AccessibilityInfo.announceForAccessibility(notice);
  }, [notice]);

  const applyStatus = useCallback(
    (status: AppShareAccountStatus) => {
      readGeneration.current += 1;
      applyRead({ kind: "status", status });
    },
    [applyRead],
  );

  /** Retires the pending wait. A late native reply is discarded by owner. */
  const cancelSignIn = useCallback((expected?: AppShareSignInAttempt) => {
    if (expected && expected !== signInAttempt.current) return false;
    signInOwner.current += 1;
    signInAttempt.current?.cancel();
    signInAttempt.current = null;
    signingInRef.current = false;
    setSigningIn(null);
    return true;
  }, []);

  const settleSignOut = useCallback(
    (recovery: PendingSignOutRecovery) => {
      switch (recovery.kind) {
        case "confirmed":
          updatePendingSignOut(null);
          setNotice(
            signOutNotice(gt, {
              kind: "signed-out",
              status: recovery.status,
              removal: recovery.removal,
            }),
          );
          break;
        case "failed":
          updatePendingSignOut(null);
          setNotice(gt`Couldn't sign out. Try again.`);
          break;
        case "superseded":
          updatePendingSignOut(null);
          setNotice(signOutNotice(gt, recovery));
          break;
        case "unconfirmed":
          updatePendingSignOut(null);
          setNotice(gt`Couldn't confirm the sign-out. Check the account state.`);
          break;
        case "unavailable":
          updatePendingSignOut(null);
          // The Unavailable section speaks for itself; an older notice is noise.
          setNotice(null);
          break;
        case "unreadable":
          setNotice(gt`Couldn't read the account. Try again.`);
          break;
        case "waiting":
          setNotice(gt`The sign-out hasn't finished yet. Check again in a moment.`);
          break;
      }
    },
    [gt, setNotice, updatePendingSignOut],
  );

  const refresh = useCallback(async () => {
    const generation = ++readGeneration.current;
    setNotice(null);
    const next = await management.readStatus();
    // A read that overlaps a sign-in, stop or logout attempt must not speak
    // for it: it may predate the attempt or the ticket it would settle.
    if (
      !mounted.current ||
      generation !== readGeneration.current ||
      signingOutRef.current ||
      signingInRef.current ||
      stoppingRef.current
    ) {
      return;
    }
    applyRead(next);
    // A retained ticket must reconcile on focus too, not only on Check status.
    const pending = pendingSignOutRef.current;
    if (pending) settleSignOut(recoverPendingSignOut(pending.generation, next));
  }, [applyRead, management, setNotice, settleSignOut]);

  // Opening the browser may leave the navigation screen focused throughout,
  // and a Wi-Fi/cellular handover neither blurs this screen nor backgrounds
  // the app. The platform path monitor is the event that reports it; every
  // trigger performs a fresh readStatus, never applying a cached value.
  useFocusEffect(
    useCallback(() => {
      setFocused(true);
      setOffline(false);
      void refresh();
      const unsubscribeStatus = management.subscribeStatus?.(() => {
        void refresh();
      });
      const subscription = AppState.addEventListener("change", (next) => {
        if (next === "active") void refresh();
        else {
          readGeneration.current += 1;
          confirmation.current = null;
          cancelSignIn();
        }
      });
      // The monitor reports the current path once when it starts; only a later
      // change can make the shown status stale.
      let lastPath: string | undefined;
      let networkSubscription: { remove(): void } | undefined;
      try {
        networkSubscription = Network.addNetworkStateListener((state) => {
          const disconnected = state.isConnected === false || state.isInternetReachable === false;
          setOffline(disconnected);
          const next = disconnected ? "offline" : (state.type ?? "unknown");
          if (lastPath === undefined) {
            lastPath = next;
            return;
          }
          if (next === lastPath) return;
          lastPath = next;
          void refresh();
        });
      } catch {
        // No path monitor in this build: focus and foreground refresh remain.
      }
      return () => {
        confirmation.current = null;
        setFocused(false);
        subscription.remove();
        networkSubscription?.remove();
        unsubscribeStatus?.();
        readGeneration.current += 1;
        cancelSignIn();
      };
    }, [refresh, cancelSignIn, management]),
  );

  // A sample ages in real time, but the screen only learns its age when native
  // answers. While focused, flip a fresh sample to stale at the freshness
  // window instead of showing the age captured at the last read indefinitely.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the timer is the only way an idle screen learns the sample expired
  useEffect(() => {
    if (!focused || pathExpired) return;
    const sampleAgeMs = read?.kind === "status" ? read.status.path.sampleAgeMs : null;
    if (sampleAgeMs === null || sampleAgeMs > APP_SHARE_SAMPLE_FRESH_MS) return;
    // The timer belongs to this observation only: a newer read owns the
    // display even if this callback runs before React clears it.
    const scheduled = observation.current;
    const remainingMs =
      APP_SHARE_SAMPLE_FRESH_MS - sampleAgeMs - (Date.now() - readReceivedAt.current);
    const timer = setTimeout(
      () => {
        if (observation.current === scheduled) setPathExpired(true);
      },
      Math.max(0, remainingMs),
    );
    return () => clearTimeout(timer);
  }, [focused, pathExpired, read]);

  const signOut = useCallback(async () => {
    if (
      signingOutRef.current ||
      signingInRef.current ||
      stoppingRef.current ||
      pendingSignOutRef.current
    )
      return;
    signingOutRef.current = true;
    setSigningOut(true);
    setNotice(null);
    // A read begun before this attempt cannot speak for its result.
    readGeneration.current += 1;
    const result = await management.signOut();
    signingOutRef.current = false;
    if (!mounted.current) return;
    setSigningOut(false);
    // A read begun during the attempt is stale once it settles, even when the
    // result carries no status to apply.
    readGeneration.current += 1;

    switch (result.kind) {
      case "unavailable":
        readGeneration.current += 1;
        applyRead({ kind: "unavailable" });
        updatePendingSignOut(null);
        break;
      case "failed":
        if (result.status) applyStatus(result.status);
        else {
          readGeneration.current += 1;
          applyRead({ kind: "failed", code: result.code });
        }
        updatePendingSignOut(null);
        break;
      case "pending":
        if (result.status) applyStatus(result.status);
        updatePendingSignOut({ generation: result.generation });
        break;
      case "signed-out":
      case "not-signed-out":
      case "superseded":
        applyStatus(result.status);
        updatePendingSignOut(null);
        break;
    }
    setNotice(signOutNotice(gt, result));
  }, [applyRead, applyStatus, gt, management, setNotice, updatePendingSignOut]);

  const checkStatus = useCallback(async () => {
    const pending = pendingSignOutRef.current;
    if (!pending) return;
    const generation = ++readGeneration.current;
    const next = await management.readStatus();
    if (!mounted.current || generation !== readGeneration.current) return;
    applyRead(next);
    settleSignOut(recoverPendingSignOut(pending.generation, next));
  }, [applyRead, management, settleSignOut]);

  /**
   * One explicit sign-in attempt. Native owns the login URL and the browser
   * handoff; this screen owns only the wait and its exact cancellation.
   */
  const startSignIn = useCallback(async () => {
    const begin = management.beginSignIn;
    if (
      !begin ||
      !mounted.current ||
      (navigation && !navigation.isFocused()) ||
      AppState.currentState !== "active" ||
      signingInRef.current ||
      stoppingRef.current ||
      signingOutRef.current ||
      pendingSignOutRef.current
    )
      return;
    signingInRef.current = true;
    setNotice(null);
    readGeneration.current += 1;
    const owner = ++signInOwner.current;
    const attempt = begin();
    signInAttempt.current = attempt;
    setSigningIn(attempt);
    const result = await attempt.result;
    if (!mounted.current || owner !== signInOwner.current) return;
    signInAttempt.current = null;
    signingInRef.current = false;
    setSigningIn(null);

    if (result.kind !== "cancelled" && result.kind !== "unavailable") {
      const generation = ++readGeneration.current;
      const next = await management.readStatus();
      if (
        !mounted.current ||
        owner !== signInOwner.current ||
        generation !== readGeneration.current
      )
        return;
      applyRead(next);
      if (
        next.kind !== "status" ||
        next.status.state === "needsApproval" ||
        next.status.state === "running"
      )
        return;
    }

    switch (result.kind) {
      case "connected":
        // The service footer already states the connected service: a second
        // success notice would announce the same change twice, and a later
        // read that contradicts it must not be overridden by this phase.
        break;
      case "opened":
        setNotice(gt`Continue in your browser to finish signing in.`);
        break;
      case "waiting":
        setNotice(gt`Sign-in hasn't finished. Check the account state in a moment.`);
        break;
      case "backgrounded":
        setNotice(gt`Keep the app open to finish signing in.`);
        break;
      case "cancelled":
        break;
      case "failed":
        setNotice(
          result.code === "browser-unavailable"
            ? gt`Set a default browser and try again.`
            : gt`Couldn't start AppShare Network. Try again.`,
        );
        break;
      case "unavailable":
        readGeneration.current += 1;
        applyRead({ kind: "unavailable" });
        break;
    }
  }, [applyRead, gt, management, navigation, setNotice]);

  const stopNetwork = useCallback(async () => {
    const stop = management.stop;
    if (
      !stop ||
      !mounted.current ||
      (navigation && !navigation.isFocused()) ||
      AppState.currentState !== "active" ||
      stoppingRef.current ||
      signingInRef.current ||
      signingOutRef.current ||
      pendingSignOutRef.current
    )
      return;
    stoppingRef.current = true;
    setStopping(true);
    setNotice(null);
    readGeneration.current += 1;
    const result = await stop();
    stoppingRef.current = false;
    if (!mounted.current) return;
    setStopping(false);
    readGeneration.current += 1;

    switch (result.kind) {
      case "stopped":
        if (result.status) applyStatus(result.status);
        else {
          readGeneration.current += 1;
          applyRead({ kind: "unavailable" });
        }
        setNotice(gt`AppShare Network is stopped.`);
        break;
      case "failed":
        if (result.status) applyStatus(result.status);
        setNotice(gt`Couldn't stop AppShare Network. Try again.`);
        break;
      case "unavailable":
        readGeneration.current += 1;
        applyRead({ kind: "unavailable" });
        break;
    }
  }, [applyRead, applyStatus, gt, management, navigation, setNotice]);

  const status = read?.kind === "status" ? read.status : null;
  const path = status ? presentAppSharePath(status.path, pathExpired) : null;
  const accountKind = status ? accountStateOf(status) : "unknown";
  // A retained login can require sign-out before native will open a fresh login.
  const needsReauthentication = status?.state === "needsLogin" && accountKind === "signed-in";
  // Identity only: the presenter reads no path or interface fact, so the same
  // account renders identically on Wi-Fi and on cellular.
  const identity = status ? presentAppShareAccount(status) : null;
  // The account line is private identity: only a signed-in account shows it.
  const accountLine =
    accountKind === "signed-in" && identity
      ? identity.login && identity.tailnet
        ? gt`${{ login: identity.login }} · ${{ tailnet: identity.tailnet }}`
        : (identity.login ??
          (identity.tailnet ? gt`Tailnet · ${{ tailnet: identity.tailnet }}` : null))
      : null;
  const deviceLabel = identity?.device ? gt`This device · ${{ device: identity.device }}` : null;
  // A reported route, a stale one that must say so, or a connected service with
  // no observed Mac route all have something to say. A starting, stopped,
  // signed-out or failed service with no route is already explained above.
  const showPath =
    path !== null && (path.unconfirmed || path.kind !== "unknown" || status?.state === "running");
  const busy = signingIn !== null || stopping || signingOut;
  const canSignIn =
    management.beginSignIn !== undefined &&
    status !== null &&
    !busy &&
    !pendingSignOut &&
    ((accountKind === "signed-out" && status.state !== "starting") ||
      status.state === "stopped" ||
      status.state === "error");
  const canStop =
    management.stop !== undefined &&
    status !== null &&
    !signingIn &&
    !signingOut &&
    !pendingSignOut &&
    (status.state === "starting" || status.state === "needsApproval" || status.state === "running");
  const retrying = status?.state === "error";
  // The one action the button will actually offer, so the state detail below
  // can never tell someone to Start when only Sign In is on screen.
  const primaryAction = !canSignIn
    ? null
    : retrying
      ? "retry"
      : accountKind === "signed-in"
        ? "start"
        : "signIn";
  // One honest service state, independent of identity: a running service is
  // not proof that a Mac is reachable, and a stopped one does not mean the LAN
  // is gone. Causes native never reported (a taken port, a down tunnel) are
  // not named; the engine only says it failed.
  function accountFooter() {
    if (!status || pendingSignOut || signingOut) return undefined;
    if (offline) return gt`Check your internet connection to reach your Mac remotely.`;
    if (needsReauthentication) return gt`Sign out, then sign in again. Your saved Macs stay here.`;
    if (primaryAction === "signIn") return gt`For remote access, use the same account as your Mac.`;
    switch (status.state) {
      case "needsApproval":
        return gt`Ask your network administrator to approve this device.`;
      case "starting":
        return gt`Connecting to AppShare Network…`;
      case "stopped":
        return primaryAction === "start"
          ? gt`Start AppShare Network for remote access.`
          : gt`AppShare Network is stopped.`;
      case "error":
        return gt`AppShare Network reported an error.`;
      case "needsLogin":
        return gt`Sign-in required.`;
      case "running":
        return gt`Connected to AppShare Network.`;
      default:
        return gt`Network status unavailable.`;
    }
  }

  const visiblePath =
    showPath && !busy && !pendingSignOut && (!offline || path.kind === "local") ? path : null;
  const pathSummary = visiblePath ? <ConnectionPathSection path={visiblePath} /> : null;
  const running = status?.state === "running";
  const canSignOut = !pendingSignOut && !signingIn && !stopping && signOutAvailable(status);

  return (
    <SettingsScreen title={gt`AppShare Network`}>
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerClassName="gap-6 pt-4"
        contentContainerStyle={appShareNetworkContentPadding(contentInsets, navigationClearance)}
      >
        {notice ? (
          <Text
            textRole="footnote"
            className="text-foreground-muted"
            style={MOBILE_LIST_TEXT_COLUMN.style}
          >
            {notice}
          </Text>
        ) : null}
        {pendingSignOut ? (
          <Button
            label={gt`Check status`}
            icon="arrow.clockwise"
            tone="secondary"
            onPress={() => void checkStatus()}
          />
        ) : null}
        {read === null ? (
          <SettingsSection title={gt`Account`}>
            <ListRowLayout
              icon="person.crop.circle"
              label={gt`Checking AppShare Network…`}
              labelAccessibilityRole="header"
              labelAccessibilityLiveRegion="polite"
              accessory={<AppActivityIndicator />}
            />
          </SettingsSection>
        ) : read.kind === "unavailable" ? (
          <SettingsSection
            title={gt`This device`}
            footer={gt`AppShare Network isn't available in this build.`}
            footerAccessibilityLiveRegion="polite"
          >
            <ListRowLayout
              icon="wifi.slash"
              label={gt`Unavailable`}
              labelAccessibilityRole="header"
              labelAccessibilityLiveRegion="polite"
            />
          </SettingsSection>
        ) : read.kind === "failed" ? (
          <>
            <SettingsSection
              title={gt`This device`}
              footer={gt`AppShare Network didn't report the account state.`}
              footerAccessibilityLiveRegion="polite"
            >
              <ListRowLayout
                icon="exclamationmark.triangle"
                label={gt`Couldn't read the account`}
                labelAccessibilityRole="header"
                labelAccessibilityLiveRegion="polite"
              />
            </SettingsSection>
            {pendingSignOut ? null : (
              <Button
                label={gt`Try again`}
                icon="arrow.clockwise"
                tone="secondary"
                onPress={() => void refresh()}
              />
            )}
          </>
        ) : (
          <>
            {running && !offline ? pathSummary : null}
            {signingIn ? (
              <>
                <SettingsSection
                  title={gt`Account`}
                  footer={gt`Cancel stops waiting. You can disconnect separately.`}
                  footerAccessibilityLiveRegion="polite"
                >
                  <ListRowLayout
                    icon="timer"
                    label={gt`Connecting to AppShare Network…`}
                    labelAccessibilityRole="header"
                    labelAccessibilityLiveRegion="polite"
                    accessory={<AppActivityIndicator />}
                  />
                </SettingsSection>
                <Button
                  label={gt`Cancel`}
                  accessibilityLabel={gt`Cancel sign-in`}
                  icon="xmark"
                  tone="secondary"
                  fullWidth
                  onPress={() => {
                    if (cancelSignIn(signingIn)) void refresh();
                  }}
                />
              </>
            ) : (
              <SettingsSection
                title={gt`Account`}
                footer={accountFooter()}
                footerAccessibilityLiveRegion="polite"
              >
                <ListRowLayout
                  icon="person.crop.circle"
                  label={
                    needsReauthentication
                      ? gt`Sign-in required.`
                      : accountKind === "signed-in"
                        ? gt`Signed in`
                        : accountKind === "signed-out"
                          ? gt`Not signed in`
                          : gt`Account state unknown`
                  }
                  labelAccessibilityRole="header"
                  labelAccessibilityLiveRegion="polite"
                  meta={
                    accountLine || deviceLabel ? (
                      <>
                        {accountLine ? <DiagnosticValue>{accountLine}</DiagnosticValue> : null}
                        {deviceLabel ? <DiagnosticValue>{deviceLabel}</DiagnosticValue> : null}
                      </>
                    ) : undefined
                  }
                />
              </SettingsSection>
            )}
            {primaryAction ? (
              <Button
                label={
                  primaryAction === "retry"
                    ? gt`Try again`
                    : primaryAction === "start"
                      ? gt`Start`
                      : gt`Sign In`
                }
                accessibilityHint={
                  primaryAction === "retry"
                    ? gt`Starts AppShare Network again.`
                    : primaryAction === "start"
                      ? gt`Starts AppShare Network with your saved account.`
                      : gt`Opens your browser to sign in.`
                }
                icon="point.3.connected.trianglepath.dotted"
                tone="primary"
                fullWidth
                onPress={() => void startSignIn()}
              />
            ) : null}
            {!busy &&
            !pendingSignOut &&
            (status?.state === "needsApproval" || status?.state === "starting") ? (
              <Button
                label={gt`Check status`}
                icon="arrow.clockwise"
                tone="secondary"
                onPress={() => void refresh()}
              />
            ) : null}
            {canStop || canSignOut ? (
              <SettingsSection>
                {canStop ? (
                  <RowPressable
                    accessibilityRole="button"
                    accessibilityLabel={gt`Stop AppShare Network`}
                    accessibilityHint={
                      accountKind === "signed-in" ? gt`Stopping keeps you signed in.` : undefined
                    }
                    accessibilityState={{ disabled: stopping, busy: stopping }}
                    disabled={stopping}
                    onPress={() => void stopNetwork()}
                  >
                    <ListRowLayout
                      icon="stop.circle.fill"
                      label={gt`Stop AppShare Network`}
                      description={
                        accountKind === "signed-in" ? gt`Stopping keeps you signed in.` : undefined
                      }
                      accessory={stopping ? <AppActivityIndicator /> : undefined}
                    />
                  </RowPressable>
                ) : null}
                {canSignOut && status ? (
                  <RowPressable
                    accessibilityRole="button"
                    accessibilityLabel={gt`Sign out of AppShare Network`}
                    accessibilityHint={gt`Removes this device's sign-in. Saved Macs stay.`}
                    accessibilityState={{ disabled: signingOut, busy: signingOut }}
                    disabled={signingOut}
                    onPress={() => {
                      if (confirmation.current) return;
                      const prompt = { status };
                      confirmation.current = prompt;
                      confirm({
                        title: gt`Sign out of AppShare Network?`,
                        message: gt`Removes this device's sign-in. Saved Macs stay.`,
                        confirmText: gt`Sign Out`,
                        destructive: true,
                        onCancel: () => {
                          if (confirmation.current === prompt) confirmation.current = null;
                        },
                        onConfirm: () => {
                          if (confirmation.current !== prompt || !mounted.current) return;
                          confirmation.current = null;
                          void signOut();
                        },
                      });
                    }}
                  >
                    <ListRowLayout
                      icon="person.fill.xmark"
                      label={gt`Sign Out`}
                      tone="danger"
                      accessory={signingOut ? <AppActivityIndicator /> : undefined}
                    />
                  </RowPressable>
                ) : null}
              </SettingsSection>
            ) : null}
            {!running || offline ? pathSummary : null}
            {visiblePath ? (
              <>
                <ConnectionDetails path={visiblePath} />
                <ConnectionQualitySection path={visiblePath} />
              </>
            ) : null}
          </>
        )}
      </ScrollView>
    </SettingsScreen>
  );
}
