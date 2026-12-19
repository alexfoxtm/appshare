import { useNavigation } from "@react-navigation/native";
import { AppShareConnection } from "@t3tools/client-runtime/connection";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import {
  type ElementRef,
  type RefObject,
  use,
  useCallback,
  useLayoutEffect,
  useRef,
  useState,
} from "react";
import {
  AccessibilityInfo,
  AppState,
  type EventSubscription,
  findNodeHandle,
  Linking,
  Platform,
  Pressable,
  useWindowDimensions,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { alert } from "../../components/ui/Dialog";
import { useDuoEdgeRailInset } from "../../components/ui/DuoEdgeRail";
import { Sheet } from "../../components/ui/Sheet";
import { SheetOpenContext, SheetRetiredContext } from "../../components/ui/SheetOpenContext";
import {
  home,
  readLocalNetworkAccess,
  unsupportedAndroid,
  type Copy,
  type Failure,
} from "../../connection/homePairing";
import {
  cancelNetworkPairing,
  canScanPairingCode,
  scanPairing,
} from "../../connection/pairing-command";
import { m } from "../../i18n/messages";
import { duoFoldPage } from "../../lib/duoFold";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { useAtomCommand } from "../../state/use-atom-command";
import { createApprovalPromptQueue } from "./approvalPromptQueue";
import { ConnectionScrollView } from "./ConnectionScrollView";
import { confirmForgetSavedMac, forgetSavedMacResultText } from "./forgetSavedMac";
import { HomeDiscoverySection } from "./HomeDiscoverySection";
import { PairingAnchor, isPairingAnchorTag, newMountToken } from "./PairingAnchor";
import { PairingScanCard } from "./PairingScanCard";
import {
  appSharePairingErrorText,
  isPairingPathToggleDisabled,
  savedMacPairingAction,
  savedMacPairingActionLabel,
  savedMacPairingMessages,
  type SavedMacPairingAction,
} from "./pairing";
import { beginSavedMacIntent, savedMacForRefusal } from "./savedMacs";

const isAppShareError = Schema.is(AppShareConnection.AppShareError);

export function PairingUnavailable() {
  const gt = useGT();
  if (unsupportedAndroid) return gt`Wi-Fi pairing requires Android 14 or later.`;
  return (
    <T>Pairing isn't available in this build. Use a version of AppShare that supports pairing.</T>
  );
}

type SheetError = {
  readonly text: string;
  readonly attempt: symbol | null;
  readonly settings?: boolean;
  /** The native refusal, so a saved-Mac one can offer its action. */
  readonly code?: string;
};

type PairingRoute = "local" | "network";

/** One native presentation, identified by a fresh local UI handle. */
type PairingPrompt = {
  readonly pairingLinkId: string;
  readonly route: PairingRoute;
};

/** The native attempt this sheet currently owns; none once it settles or the sheet retires. */
type RequestOwner = {
  readonly id: string;
  readonly route: PairingRoute;
};

function PermissionSettings(props: { readonly disabled: boolean; readonly onPress: () => void }) {
  const gt = useGT();
  const open = use(SheetOpenContext);
  return (
    <Button
      label={gt`Open Settings`}
      disabled={!open || props.disabled}
      onPress={props.onPress}
      fullWidth
      tone="secondary"
    />
  );
}

function SettingsNotice({
  text,
  failure = false,
}: {
  readonly text: string;
  readonly failure?: boolean;
}) {
  const open = use(SheetOpenContext);
  const navigation = useNavigation();
  const last = useRef<string | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- VoiceOver needs an explicit cue after the open sheet commits
  useLayoutEffect(() => {
    if (last.current === text) return;
    last.current = text;
    if (
      open &&
      Platform.OS === "ios" &&
      AppState.currentState === "active" &&
      navigation.isFocused()
    ) {
      AccessibilityInfo.announceForAccessibility(text);
    }
  }, [navigation, open, text]);

  return (
    <Text
      accessibilityRole={failure ? "alert" : undefined}
      accessibilityLiveRegion="polite"
      className={failure ? "text-sm text-danger-foreground" : "text-sm text-foreground"}
    >
      {text}
    </Text>
  );
}

function PairingError({
  error,
  pendingRef,
  onAction,
  actionDisabled,
}: {
  readonly error: SheetError;
  readonly pendingRef: RefObject<symbol | null>;
  readonly onAction: (action: SavedMacPairingAction) => void;
  readonly actionDisabled: boolean;
}) {
  const open = use(SheetOpenContext);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- deliver once after the error commits, even if the sheet stays mounted while closing
  useLayoutEffect(() => {
    if (error.attempt === null || pendingRef.current !== error.attempt) return;
    pendingRef.current = null;
    if (open && AppState.currentState === "active") {
      AccessibilityInfo.announceForAccessibility(error.text);
    }
  }, [error, open, pendingRef]);
  const action = error.code === undefined ? null : savedMacPairingAction(error.code);

  return (
    <View className="gap-2">
      <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
        {error.text}
      </Text>
      {action ? (
        <Button
          label={savedMacPairingActionLabel(action)}
          disabled={actionDisabled}
          onPress={() => onAction(action)}
          fullWidth
        />
      ) : null}
    </View>
  );
}

/**
 * Pairs this app with a Mac through the native chooser. The QR payload, the
 * 6-digit entry, the comparison digits and the answer stay native, and JS only
 * passes safe copy out and reads the canonical envelope in.
 */
export function PairEnvironmentSheet(props: {
  readonly onClose: () => void;
  readonly onSaved: () => void;
  /** A result may have changed the saved list even when the pairing did not complete. */
  readonly onDevicesMayHaveChanged?: () => void;
  /** Show Saved Macs, with the Mac from the error selected when the list can name it. */
  readonly onShowSavedMac?: () => void;
  /** Open AppShare Network settings; the pairing sheet steps aside first. */
  readonly onOpenAppShareNetwork?: () => void;
  /**
   * On the Duo, draw the form as a page of the window instead of a system sheet:
   * a sheet spans the fold in both postures, while a page keeps to one side of
   * it (and above it in the laptop pose, where the keyboard lives below).
   */
  readonly inline?: boolean;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const window = useWindowDimensions();
  const nativeMetrics = useNativeLayoutMetrics();
  const insets = useSafeAreaInsets();
  const duoRailInset = useDuoEdgeRailInset();
  // The leading page is only abandoned when it cannot hold a readable card.
  const page = props.inline
    ? duoFoldPage({
        window,
        regions: nativeMetrics?.reservedRegions ?? [],
        minimumLeadingExtent: 320,
      })
    : null;
  const pageMode = page !== null;
  // The page can reach into the rail's band; the header has no safe area of its
  // own, so it reserves the band only when it overlaps.
  const railOverlap =
    pageMode && duoRailInset > 0
      ? Math.max(0, page.x + page.width - (window.width - duoRailInset))
      : 0;
  const local = home.isHomePairingAvailable();
  const scanAvailable = canScanPairingCode();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  // This mount's identity, never reused. It keys the command and rides the
  // anchor view, so a recycled Fabric tag cannot join or stand in for it.
  const [mountToken] = useState(() => newMountToken());
  const anchorRef = useRef<unknown>(null);
  // Scan and Close must exclude each other even before the next render.
  const busyRef = useRef(false);
  const request = useRef<RequestOwner | null>(null);
  const findButton = useRef<ElementRef<typeof Pressable>>(null);
  const scanButton = useRef<ElementRef<typeof PairingScanCard>>(null);
  // A nested presentation that settles without saving must hand focus back to
  // its trigger, but only after the sheet re-enables it (see the effect below).
  const restoreScanFocus = useRef(false);
  const currentTag = useRef<number | null>(null);
  const mountedRef = useRef(true);
  const [anchorTag, setAnchorTag] = useState<number | null>(null);
  const [closing, setClosing] = useState(false);
  const [pending, setPending] = useState<PairingRoute | null>(null);
  const scanning = pending !== null;
  const pathToggleDisabled = isPairingPathToggleDisabled({ pending, closing });
  const [error, setError] = useState<SheetError | null>(null);
  const [networkError, setNetworkError] = useState<SheetError | null>(null);
  const [access, setAccess] = useState(() => (local ? readLocalNetworkAccess() : "unknown"));
  const [discoveryDenied, setDiscoveryDenied] = useState(false);
  const openingSettings = useRef(false);
  // Only the return from our own Settings press may retire permission feedback.
  // Returning from the native chooser must keep a denial it just reported.
  const settingsTrip = useRef(false);
  const [settingsFailed, setSettingsFailed] = useState(false);
  const networkHelp =
    Platform.OS === "android"
      ? gt`In Settings, open AppShare → Permissions → Nearby devices → Allow. Then tap Find nearby Macs.`
      : gt`In Settings, turn on Local Network for AppShare. Then tap Find nearby Macs.`;
  const settingsFailure = gt`Couldn’t open Settings. Open your device settings and choose AppShare.`;
  const activitySubscription = useRef<EventSubscription | null>(null);
  const pendingAnnouncement = useRef<symbol | null>(null);
  // A saved-Mac action reads the list first; a second press must not start twice.
  const actingRef = useRef(false);
  const [acting, setActing] = useState(false);
  // The network screen opens only after the native sheet has dismissed.
  const openNetworkAfterClose = useRef(false);

  const presentRef = useRef<
    (prompt: PairingPrompt, answer: (outcome: "done" | "retry" | "later") => void) => void
  >(() => {});
  // oxlint-disable-next-line react/refs -- the queue outlives renders and reads the latest presenter through this ref
  const [queue] = useState(() =>
    createApprovalPromptQueue<PairingPrompt>((prompt, answer) => {
      presentRef.current(prompt, answer);
    }),
  );

  /**
   * Retires the exact offer the sheet owns. It does not free the busy guard or
   * the queue slot: the native attempt still owns them until it settles.
   */
  const retireRequest = useCallback(() => {
    const current = request.current;
    if (current === null) return;
    // The mount stops owning the outcome now; only native settlement frees the guard.
    request.current = null;
    queue.drop((prompt) => prompt.pairingLinkId === current.id);
    if (current.route === "local") {
      home.cancelHomePairing(current.id);
    } else {
      cancelNetworkPairing(current.id);
    }
  }, [queue]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps a ref in step with this mount's lifetime so a held native reply cannot dismiss a newer sheet
  useLayoutEffect(() => {
    mountedRef.current = true;
    const close = () => {
      pendingAnnouncement.current = null;
      openNetworkAfterClose.current = false;
      mountedRef.current = false;
      retireRequest();
      queue.drop(() => true);
    };
    const blur = navigation.addListener("blur", close);
    return () => {
      blur();
      close();
    };
  }, [navigation, queue, retireRequest]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- returning from system settings only refreshes guidance, never resumes a pairing attempt
  useLayoutEffect(() => {
    if (!local || !AppState.isAvailable) return;
    let backgrounded = false;
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "background") backgrounded = true;
      if (state !== "active" || !mountedRef.current || !navigation.isFocused()) return;
      setAccess(readLocalNetworkAccess());
      const fromSettings = backgrounded && settingsTrip.current;
      settingsTrip.current = false;
      if (fromSettings && !busyRef.current) {
        setError((previous) => (previous?.settings ? null : previous));
      }
      if (backgrounded && !busyRef.current) setSettingsFailed(false);
      backgrounded = false;
    });
    return () => subscription.remove();
  }, [local, navigation]);

  const openSettings = async () => {
    if (
      !mountedRef.current ||
      !navigation.isFocused() ||
      AppState.currentState !== "active" ||
      busyRef.current ||
      openingSettings.current
    )
      return;
    openingSettings.current = true;
    settingsTrip.current = true;
    setSettingsFailed(false);
    try {
      await Linking.openSettings();
    } catch {
      settingsTrip.current = false;
      if (mountedRef.current && navigation.isFocused()) setSettingsFailed(true);
    } finally {
      openingSettings.current = false;
    }
  };

  // The form sheet can attach its content after the parent mounts.
  const observeSurface = useCallback((node: unknown) => {
    activitySubscription.current?.remove();
    activitySubscription.current = null;
    pendingAnnouncement.current = null;
    if (node === null || Platform.OS !== "ios" || !AppState.isAvailable) return;
    activitySubscription.current = AppState.addEventListener("change", (state) => {
      if (state !== "active") pendingAnnouncement.current = null;
    });
  }, []);

  // The tag comes from the mounted Fabric view, never from a guess. A view
  // that unmounts or reports anything but a positive int32 disables Scan.
  const bindAnchor = useCallback(
    (node: unknown) => {
      const value = node === null ? null : findNodeHandle(node as never);
      const next = isPairingAnchorTag(value) ? value : null;
      if (request.current && (node !== anchorRef.current || next !== currentTag.current)) {
        retireRequest();
      }
      anchorRef.current = node;
      currentTag.current = next;
      setAnchorTag(next);
    },
    [retireRequest],
  );
  const readLayout = useCallback(() => bindAnchor(anchorRef.current), [bindAnchor]);

  // One guarded exit for the Android header, the Duo header and a saved Mac:
  // claim the mount synchronously so Find, Scan and a second press see it
  // before the next render, and let the native dismissal report back.
  const beginClose = () => {
    if (!mountedRef.current) return false;
    busyRef.current = true;
    setClosing(true);
    return true;
  };
  const requestClose = () => {
    if (busyRef.current) return;
    beginClose();
  };
  // A page has no native dismissal to report back, so the close retires the
  // request and tells the parent itself.
  const requestInlineClose = () => {
    if (busyRef.current) return;
    if (!beginClose()) return;
    pendingAnnouncement.current = null;
    props.onClose();
  };
  const finishSaved = () => {
    props.onSaved();
    if (pageMode) props.onClose();
  };

  const find = async (requestId: string) => {
    if (
      !mountedRef.current ||
      !navigation.isFocused() ||
      AppState.currentState !== "active" ||
      anchorTag === null ||
      anchorTag !== currentTag.current ||
      !local
    )
      return;
    // A new attempt supersedes any pending return from Settings.
    settingsTrip.current = false;
    const copy: Copy = {
      choose: gt`Choose one nearby Mac`,
      unverified: gt`Unverified`,
      scan: gt`Scan Mac QR`,
      cancel: gt`Cancel`,
      permission: gt`Allow camera access to scan your Mac’s QR code.`,
      compare: gt`Compare the digits. If they match, confirm here and press Trust on your Mac.`,
      accept: gt`Codes Match`,
      decline: gt`Don't Match`,
      waiting: gt`Waiting for Mac`,
      discovering: gt`Looking for Macs on your local network… Open Pair Device on your Mac.`,
      unconfirmed: gt`Pairing wasn’t confirmed here. Check Devices on your Mac and remove this device before trying a new code.`,
      code: gt`6-digit code`,
      codeSubmit: gt`Pair with Code`,
    };
    const result = await home.presentHomePairing({ anchorTag, mountToken, requestId, copy });
    if (!mountedRef.current || request.current?.id !== requestId) return;
    if (result.status === "saved") {
      request.current = null;
      if (navigation.isFocused() && beginClose()) finishSaved();
      return;
    }
    if (AppState.currentState === "active" && findButton.current) {
      const target = findNodeHandle(findButton.current);
      if (isPairingAnchorTag(target)) AccessibilityInfo.setAccessibilityFocus(target);
    }
    const latestAccess = readLocalNetworkAccess();
    setAccess(latestAccess);
    if (result.status !== "failed") return;
    if (result.code === "unconfirmed") props.onDevicesMayHaveChanged?.();
    const checkNearby =
      Platform.OS === "android" && result.code === "no-wifi" && latestAccess !== "granted";
    const messages: Record<Failure, string> = {
      "local-denied": networkHelp,
      "no-wifi": checkNearby
        ? latestAccess === "denied"
          ? networkHelp
          : gt`Check Wi-Fi and, if listed, allow Nearby devices in AppShare’s permissions. Then tap Find nearby Macs again.`
        : gt`Join the same Wi-Fi as your Mac and try again.`,
      none: gt`No Macs found. Wake and unlock your Mac, check that both devices are on the same Wi-Fi, then open AppShare → Pair Device… and try again.`,
      ambiguous: gt`Give the Macs distinct names and try again.`,
      "camera-denied": gt`Allow camera access in Settings, then reopen the scanner.`,
      "camera-restricted": gt`Camera access is restricted on this device. Check Screen Time or device management, then try again.`,
      "camera-unavailable": gt`Camera unavailable. Try again later.`,
      "wrong-code": gt`Use a Wi-Fi code from Pair Device… in the AppShare menu.`,
      expired: gt`Code expired. Get a new code on your Mac.`,
      declined: gt`Pairing declined. Get a new code on your Mac.`,
      busy: gt`Close the other pairing screen and try again.`,
      locked: gt`Unlock this device and try again.`,
      unavailable: gt`Wi-Fi pairing is unavailable. Try again later.`,
      unconfirmed: copy.unconfirmed,
      duplicate: m(savedMacPairingMessages.duplicate),
      "re-pair-required": m(savedMacPairingMessages["re-pair-required"]),
      "route-lost": gt`Lost contact with the Mac. Find it again on the same Wi-Fi.`,
    };
    const attempt =
      activitySubscription.current && AppState.currentState === "active" ? Symbol() : null;
    pendingAnnouncement.current = attempt;
    setError({
      text: messages[result.code],
      attempt,
      settings: checkNearby || result.code === "local-denied" || result.code === "camera-denied",
      code: result.code,
    });
  };

  const scan = async (requestId: string) => {
    if (
      !mountedRef.current ||
      !navigation.isFocused() ||
      anchorTag === null ||
      anchorTag !== currentTag.current ||
      !scanAvailable ||
      AppState.currentState !== "active"
    )
      return;
    // A new attempt supersedes any pending return from Settings.
    settingsTrip.current = false;
    const attempt =
      activitySubscription.current !== null && AppState.currentState === "active" ? Symbol() : null;
    pendingAnnouncement.current = attempt;
    const showError = (text: string, code?: string, announce = true) =>
      setNetworkError({ text, attempt: announce ? attempt : null, code });
    // Captured once: a tag that is lost mid-flight must not be reused.
    const anchorTagForCall = anchorTag;
    setNetworkError(null);
    const cameraPermission = gt`Allow camera access in Settings, then reopen the scanner.`;
    const result = await scanPairingMutation({
      requestId,
      anchorTag: anchorTagForCall,
      mountToken,
      copy: {
        screenTitle: gt`Pair a Mac`,
        cancel: gt`Cancel`,
        cameraPermission,
        permission: gt`Allow camera access to scan your Mac’s QR code.`,
        allowCamera: gt`Allow Camera`,
        deniedTitle: cameraPermission,
        deniedBody: gt`You can cancel and try again later.`,
        openSettings: gt`Open Settings`,
        done: gt`Done`,
        compareCaption: gt`Pair only if both screens show the same six digits. Accept here and on your Mac.`,
        codesMatch: gt`Codes Match`,
        dontMatch: gt`Don't Match`,
        succeededBody: gt`This Mac is saved. You can close this screen.`,
        failedBody: gt`Pairing didn't finish. Tap Done and reopen the scanner.`,
        // Every string the native scanner can show; its own defaults are English.
        tryAgain: gt`Try Again`,
        viewfinderLabel: gt`Camera allowed. Point it at the code on your Mac.`,
        listeningCaption: gt`Point at the code on your Mac.`,
        invalidCaption: gt`That’s not an AppShare code.`,
        notDeterminedTitle: gt`Allow Camera to scan the pairing code on your Mac.`,
        notDeterminedBody: gt`The camera stays off until you allow it. Nothing is scanned or sent before then.`,
        restrictedTitle: gt`Camera is restricted on this device.`,
        restrictedBody: gt`Camera access is restricted (for example by Screen Time or a device policy), so scanning isn’t available. You can still cancel.`,
        unsupportedTitle: gt`Scanning isn’t available on this device.`,
        unsupportedBody: gt`This device can’t scan QR codes. Pairing from a scan needs a device with a camera.`,
        unavailableTitle: gt`Pairing isn’t available.`,
        unavailableBody: gt`The pairing switch is off in this build, so the camera stays off.`,
        unconfiguredTitle: gt`The camera isn’t configured.`,
        unconfiguredBody: gt`This build is missing its camera description, so the camera stays off.`,
        hardwareUnavailableTitle: gt`The camera can’t start right now.`,
        hardwareUnavailableBody: gt`Something else may be using it. Try again, or cancel.`,
        startFailedTitle: gt`The scanner couldn’t start.`,
        startFailedBody: gt`Try again. If it keeps failing, cancel and reopen the screen.`,
        recognizedBody: gt`This build stops after the scan. Nothing was sent or saved.`,
        startingCaption: gt`Starting pairing…`,
        startingBody: gt`The code was accepted. Waiting for the Mac to show its comparison.`,
        checkingCamera: gt`Checking camera.`,
        compareWaitingCaption: gt`Now choose Trust on your Mac if it shows the same six digits.`,
        waitingForMac: gt`Waiting for your Mac…`,
        failedTitle: gt`Pairing failed.`,
        succeededTitle: gt`Paired.`,
        foundAnnouncement: gt`Code found.`,
        compareAnnouncement: gt`Compare the code with your Mac.`,
        pairedAnnouncement: gt`Paired.`,
        failedAnnouncement: gt`Pairing failed.`,
      },
    });
    // A completion that arrives after this sheet unmounted must not close
    // a newer sheet that the parent may have opened.
    if (!mountedRef.current || request.current?.id !== requestId) return;
    if (AsyncResult.isSuccess(result)) {
      // Native saved the Mac; the row list refresh is the whole projection.
      request.current = null;
      if (navigation.isFocused() && beginClose()) finishSaved();
      return;
    }
    // An interrupt settles nothing: the native screen may still be up.
    if (Cause.hasInterruptsOnly(result.cause)) return;
    // Nothing was saved and the scanner is gone: hand focus back to its
    // trigger after `settle` clears the pending state that disables it.
    restoreScanFocus.current = true;
    const cause = Cause.squash(result.cause);
    if (isAppShareError(cause)) {
      // The Mac may already trust this phone: show the list as it really is.
      if (cause.code === "unconfirmed") props.onDevicesMayHaveChanged?.();
      const text = appSharePairingErrorText(cause.code);
      // Only presentation failures are distinct from a failure already reported by the scanner.
      if (text !== null) {
        showError(
          text,
          cause.code,
          cause.code === "anchor-required" ||
            cause.code === "anchor-unavailable" ||
            cause.code === "not-presentable" ||
            cause.code === "pairing-unavailable" ||
            cause.code === "camera-unconfigured" ||
            cause.code === "camera-unavailable" ||
            cause.code === "busy",
        );
      }
      return;
    }
    showError(m(msg("Pairing didn't finish. Try again.")), undefined, false);
  };

  // The trigger is disabled while the scanner owns the sheet; focus returns once it settles.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- hands native accessibility focus back to the scan trigger after the scanner settles
  useLayoutEffect(() => {
    if (pending !== null || !restoreScanFocus.current) return;
    restoreScanFocus.current = false;
    if (!mountedRef.current || !navigation.isFocused()) return;
    const target = scanButton.current;
    if (target === null) return;
    const tag = findNodeHandle(target);
    if (isPairingAnchorTag(tag)) AccessibilityInfo.setAccessibilityFocus(tag);
  }, [navigation, pending]);

  // The once-created queue reads the current render's native handlers through this ref.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the once-created queue's presenter in step with this render's handlers
  useLayoutEffect(() => {
    presentRef.current = (prompt, answer) => {
      if (!mountedRef.current || busyRef.current) {
        answer("done");
        return;
      }
      // Synchronous ownership, taken before the native call can await: a
      // different scan is refused here instead of waiting and starting later.
      busyRef.current = true;
      request.current = { id: prompt.pairingLinkId, route: prompt.route };
      setPending(prompt.route);
      if (prompt.route === "local") {
        setError(null);
      } else {
        setNetworkError(null);
      }
      setSettingsFailed(false);
      settingsTrip.current = false;
      const settle = () => {
        queue.drop((item) => item.pairingLinkId === prompt.pairingLinkId);
        if (request.current?.id === prompt.pairingLinkId) request.current = null;
        busyRef.current = false;
        if (mountedRef.current) setPending(null);
        // One settlement, one answer: a vote or a scan is never retried.
        answer("done");
      };
      const run =
        prompt.route === "local" ? find(prompt.pairingLinkId) : scan(prompt.pairingLinkId);
      // A rejection settles like a failure; the queue is answered exactly once.
      void run.then(settle, settle);
    };
  });

  const offer = (route: PairingRoute) => {
    if (
      !mountedRef.current ||
      !navigation.isFocused() ||
      busyRef.current ||
      closing ||
      openingSettings.current ||
      AppState.currentState !== "active"
    )
      return;
    if (route === "local" ? !local || anchorTag === null : !scanAvailable || anchorTag === null) {
      return;
    }
    queue.offer([{ pairingLinkId: newMountToken(), route }]);
  };

  /** The saved row a native refusal is about, when the list can name exactly one. */
  const refusalRow = async (code: "duplicate" | "re-pair-required") => {
    try {
      const snapshot = await home.listHomeMacs();
      return snapshot.status === "ready" ? savedMacForRefusal(code, snapshot.rows) : null;
    } catch {
      return null;
    }
  };

  const goToSavedMacs = () => {
    if (!beginClose()) return;
    props.onShowSavedMac?.();
    // A page has no native dismissal to report back, so it closes itself.
    if (pageMode) props.onClose();
  };

  const showSavedMac = async () => {
    if (actingRef.current || !mountedRef.current || busyRef.current) return;
    actingRef.current = true;
    setActing(true);
    try {
      const row = await refusalRow("duplicate");
      if (!mountedRef.current) return;
      if (row !== null) {
        beginSavedMacIntent({ kind: "show", macId: row.macId, revision: row.revision });
      }
      goToSavedMacs();
    } finally {
      actingRef.current = false;
      if (mountedRef.current) setActing(false);
    }
  };

  const openAppShareNetwork = () => {
    if (!props.onOpenAppShareNetwork) {
      goToSavedMacs();
      return;
    }
    if (pageMode) {
      if (!beginClose()) return;
      props.onClose();
      props.onOpenAppShareNetwork();
      return;
    }
    openNetworkAfterClose.current = true;
    beginClose();
  };

  const forgetOldPairing = async () => {
    if (actingRef.current || !mountedRef.current || busyRef.current) return;
    actingRef.current = true;
    setActing(true);
    try {
      const row = await refusalRow("re-pair-required");
      if (!mountedRef.current) return;
      if (row === null) {
        alert(
          gt`Open Saved Macs to forget this Mac`,
          gt`Its saved pairing couldn't be found here. Open Saved Macs, forget it there, then pair again.`,
          [
            { text: gt`Cancel`, style: "cancel" },
            { text: gt`Show Saved Macs`, onPress: goToSavedMacs },
          ],
        );
        return;
      }
      if (row.source === "network") {
        alert(
          gt`Manage this Mac in AppShare Network`,
          gt`This Mac is managed by AppShare Network, so it has no local pairing to forget.`,
          [
            { text: gt`Cancel`, style: "cancel" },
            { text: gt`Open AppShare Network`, onPress: openAppShareNetwork },
          ],
        );
        return;
      }
      confirmForgetSavedMac({
        label: row.name,
        onConfirm: async () => {
          const result = await home.forgetHomeMac(row.macId, row.revision);
          if (!mountedRef.current) return;
          // The saved list may have changed even when the removal did not finish.
          props.onDevicesMayHaveChanged?.();
          if (result.status === "forgotten") {
            setError(null);
            setNetworkError(null);
            if (AppState.currentState === "active") {
              AccessibilityInfo.announceForAccessibility(
                gt`Old pairing forgotten. You can pair again.`,
              );
            }
            return;
          }
          alert(gt`Couldn't forget the old pairing`, forgetSavedMacResultText(result.status));
        },
      });
    } finally {
      actingRef.current = false;
      if (mountedRef.current) setActing(false);
    }
  };

  const runSavedMacAction = (action: SavedMacPairingAction) => {
    if (action === "show-saved") void showSavedMac();
    else void forgetOldPairing();
  };

  const showNetworkHelp =
    local && pending !== "local" && !error?.settings && (access === "denied" || discoveryDenied);

  const body = (
    <ConnectionScrollView
      ref={observeSurface}
      nestedScrollEnabled
      className="flex-1 bg-sheet-solid"
      contentContainerClassName="gap-5"
      contentContainerStyle={{ padding: 20 }}
    >
      {(!local && !scanAvailable) || PairingAnchor === null ? null : (
        <PairingAnchor
          collapsable={false}
          onLayout={readLayout}
          pointerEvents="none"
          ref={bindAnchor}
          style={{ position: "absolute", width: 1, height: 1 }}
          testID={mountToken}
        />
      )}
      {local ? (
        <View className="gap-3">
          <Text accessibilityRole="header" className="font-t3-bold text-foreground">
            {gt`Pair over Wi-Fi`}
          </Text>
          {/* No progress timeline: launching pairing marks nothing complete.
              The native presenter owns discovery, comparison and waiting. */}
          <Text className="text-sm text-foreground-muted">
            {Platform.OS === "android"
              ? gt`On your Mac, open AppShare → Pair Device… No account needed. Join the same Wi-Fi as your Mac and allow Nearby devices if asked.`
              : gt`On your Mac, open AppShare → Pair Device… No account needed. Join the same Wi-Fi as your Mac and allow Local Network access if asked.`}
          </Text>
          {anchorTag === null ? (
            <Text>{gt`Wi-Fi pairing is unavailable. Try again later.`}</Text>
          ) : (
            <>
              <Text className="text-sm text-foreground">
                {gt`Choose your Mac, then scan its Wi-Fi QR code or type the 6-digit code from Pair Device.`}
              </Text>
              <Pressable
                ref={findButton}
                accessibilityRole="button"
                disabled={pathToggleDisabled}
                accessibilityState={{ disabled: pathToggleDisabled }}
                onPress={() => offer("local")}
                className="mt-1 min-h-[48px] justify-center rounded-full bg-primary px-6 active:opacity-70"
              >
                <Text className="text-center font-t3-medium text-primary-foreground">{gt`Find nearby Macs`}</Text>
              </Pressable>
            </>
          )}
          {error ? (
            <PairingError
              error={error}
              pendingRef={pendingAnnouncement}
              onAction={runSavedMacAction}
              actionDisabled={acting || scanning || closing}
            />
          ) : null}
          {showNetworkHelp ? <SettingsNotice text={networkHelp} /> : null}
          {showNetworkHelp || error?.settings ? (
            <PermissionSettings
              disabled={scanning || closing}
              onPress={() => void openSettings()}
            />
          ) : null}
          {settingsFailed ? <SettingsNotice text={settingsFailure} failure /> : null}
        </View>
      ) : scanAvailable ? (
        <Text className="text-sm text-foreground-muted">{gt`Wi-Fi pairing is unavailable in this build.`}</Text>
      ) : null}
      {local || scanAvailable ? (
        <Text className="text-sm text-foreground-muted">
          {gt`Pair only devices you trust. A paired device can control your Mac and use Terminal.`}
        </Text>
      ) : null}
      {local && Platform.OS === "ios" ? (
        <HomeDiscoverySection hidden={error !== null} onPolicyDenied={setDiscoveryDenied} />
      ) : null}
      {scanAvailable && (scanning || anchorTag !== null || networkError !== null) ? (
        <View collapsable={false} className="gap-2">
          <Text accessibilityRole="header" className="font-t3-bold text-foreground">
            {gt`AppShare Network`}
          </Text>
          <Text className="text-sm text-foreground-muted">
            {gt`Already paired? Close Add Mac and sign in to AppShare Network with the same account on both devices.`}
          </Text>
          <Text className="text-sm text-foreground">
            {gt`On your Mac, open Settings → AppShare Network → Pair Device…`}
          </Text>
          <Text className="text-sm text-foreground-muted">
            {gt`Scanning connects to the Mac that shows the code. Allow camera access first.`}
          </Text>
          {networkError ? (
            <PairingError
              error={networkError}
              pendingRef={pendingAnnouncement}
              onAction={runSavedMacAction}
              actionDisabled={acting || scanning || closing}
            />
          ) : null}
          <PairingScanCard
            ref={scanButton}
            disabled={pathToggleDisabled || anchorTag === null}
            onScanPress={() => offer("network")}
          />
        </View>
      ) : local && !scanAvailable ? null : (
        <Text className="text-sm text-foreground-muted">
          {scanAvailable ? (
            <T>The scanner isn't ready. Close this sheet and try again.</T>
          ) : (
            <PairingUnavailable />
          )}
        </Text>
      )}
    </ConnectionScrollView>
  );

  // With no active fold (open flat, the cover) the sheet is already one page.
  if (pageMode) {
    // The backdrop keeps the rest of the window inert; only this page is live.
    return (
      <View
        testID="pair-environment-page"
        className="absolute inset-0"
        accessibilityViewIsModal
        onAccessibilityEscape={requestInlineClose}
      >
        <View
          testID="pair-environment-backdrop"
          className="absolute inset-0 bg-black/30"
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
        />
        <View
          testID="pair-environment-card"
          className="absolute bg-sheet-solid"
          style={{ left: page.x, top: page.y, width: page.width, height: page.height }}
        >
          <View
            testID="pair-environment-header"
            className="flex-row items-center gap-2 bg-sheet-solid px-5"
            style={{
              paddingTop: insets.top + 6,
              marginRight: railOverlap > 0 ? duoRailInset : 0,
            }}
          >
            <Text accessibilityRole="header" className="min-w-0 flex-1 font-t3-bold text-lg">
              {gt`Add Mac`}
            </Text>
            <Button label={gt`Close`} disabled={scanning || closing} onPress={requestInlineClose} />
          </View>
          <View style={{ flex: 1 }}>
            <SheetOpenContext value={true}>
              <SheetRetiredContext value={false}>{body}</SheetRetiredContext>
            </SheetOpenContext>
          </View>
        </View>
      </View>
    );
  }

  return (
    <Sheet
      title={gt`Add Mac`}
      onClose={() => {
        pendingAnnouncement.current = null;
        if (!mountedRef.current) return;
        mountedRef.current = false;
        retireRequest();
        queue.drop(() => true);
        props.onClose();
        if (openNetworkAfterClose.current) {
          openNetworkAfterClose.current = false;
          props.onOpenAppShareNetwork?.();
        }
      }}
      onAndroidCloseRequest={requestClose}
      onDuoHeaderCloseRequest={requestClose}
      closing={closing}
      dismissDisabled={scanning}
    >
      {body}
    </Sheet>
  );
}
