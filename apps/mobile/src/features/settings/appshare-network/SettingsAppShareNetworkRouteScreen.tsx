import { useFocusEffect } from "@react-navigation/native";
import type { NativeStackNavigationProp } from "@react-navigation/native-stack";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { AccessibilityInfo, AppState, Platform } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../../Stack";
import { AppActivityIndicator } from "../../../components/ui/AppActivityIndicator";
import { AppText as Text } from "../../../components/ui/AppText";
import { Button } from "../../../components/ui/Button";
import { ListRowLayout } from "../../../components/ui/ListRowLayout";
import { RowPressable } from "../../../components/ui/RowPressable";
import { ScreenScrollView as ScrollView } from "../../../components/ui/ScreenScrollView";
import { SettingsScreen } from "../components/SettingsScreen";
import { SettingsSection } from "../components/SettingsSection";
import {
  accountStateOf,
  recoverPendingSignOut,
  signOutAvailable,
  type AppShareAccountStatus,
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

export function SettingsAppShareNetworkRouteScreen({
  navigation,
}: {
  navigation?: NativeStackNavigationProp<RootStackParamList, "SettingsAppShareNetwork">;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const management = useAppShareNetworkManagement();
  const [read, setRead] = useState<AppShareStatusRead | null>(null);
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

  const applyStatus = useCallback((status: AppShareAccountStatus) => {
    readGeneration.current += 1;
    setRead({ kind: "status", status });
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
    [gt, updatePendingSignOut],
  );

  const refresh = useCallback(async () => {
    const generation = ++readGeneration.current;
    setNotice(null);
    const next = await management.readStatus();
    // A read that overlaps a logout attempt must not speak for it: it may
    // predate the attempt or the ticket it would settle.
    if (!mounted.current || generation !== readGeneration.current || signingOutRef.current) return;
    setRead(next);
    // A retained ticket must reconcile on focus too, not only on Check status.
    const pending = pendingSignOutRef.current;
    if (pending) settleSignOut(recoverPendingSignOut(pending.generation, next));
  }, [management, settleSignOut]);

  // Refresh on navigation focus.
  useFocusEffect(
    useCallback(() => {
      void refresh();
    }, [refresh]),
  );

  const signOut = useCallback(async () => {
    if (signingOutRef.current) return;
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
        setRead({ kind: "unavailable" });
        updatePendingSignOut(null);
        break;
      case "failed":
        if (result.status) applyStatus(result.status);
        else {
          readGeneration.current += 1;
          setRead({ kind: "failed", code: result.code });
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
  }, [applyStatus, gt, management, updatePendingSignOut]);

  const checkStatus = useCallback(async () => {
    const pending = pendingSignOutRef.current;
    if (!pending) return;
    const generation = ++readGeneration.current;
    const next = await management.readStatus();
    if (!mounted.current || generation !== readGeneration.current) return;
    setRead(next);
    settleSignOut(recoverPendingSignOut(pending.generation, next));
  }, [management, settleSignOut]);

  const status = read?.kind === "status" ? read.status : null;
  const accountKind = status ? accountStateOf(status) : "unknown";

  return (
    <SettingsScreen title={gt`AppShare Network`}>
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerClassName="gap-6 pt-4"
        contentContainerStyle={appShareNetworkContentPadding(insets)}
      >
        {read === null ? (
          <SettingsSection title={gt`Account`}>
            <ListRowLayout
              icon="person.crop.circle"
              label={gt`Checking AppShare Network…`}
              accessory={<AppActivityIndicator />}
            />
          </SettingsSection>
        ) : read.kind === "unavailable" ? (
          <SettingsSection title={gt`This device`}>
            <ListRowLayout
              icon="wifi.slash"
              label={gt`Unavailable`}
              description={
                Platform.OS === "android"
                  ? gt`AppShare Network isn't enabled on Android yet.`
                  : gt`AppShare Network isn't available in this build.`
              }
            />
          </SettingsSection>
        ) : read.kind === "failed" ? (
          <>
            <SettingsSection title={gt`This device`}>
              <ListRowLayout
                icon="exclamationmark.triangle"
                label={gt`Couldn't read the account`}
                description={gt`AppShare Network didn't report the account state.`}
              />
            </SettingsSection>
            <Button
              label={gt`Try again`}
              icon="arrow.clockwise"
              tone="secondary"
              onPress={() => void refresh()}
            />
          </>
        ) : (
          <>
            <SettingsSection title={gt`Account`}>
              <ListRowLayout
                icon="person.crop.circle"
                label={
                  accountKind === "signed-in"
                    ? gt`Signed in`
                    : accountKind === "signed-out"
                      ? gt`Not signed in`
                      : gt`Account state unknown`
                }
                description={
                  status?.account ??
                  (accountKind === "signed-in"
                    ? gt`AppShare Network has this device's sign-in.`
                    : accountKind === "signed-out"
                      ? gt`This device has no AppShare Network sign-in.`
                      : gt`AppShare Network didn't report a sign-in state.`)
                }
                detail={status?.name ?? undefined}
              />
            </SettingsSection>
            {!pendingSignOut && signOutAvailable(status) ? (
              <SettingsSection
                footer={gt`Signing out removes this device's AppShare sign-in. Saved Macs stay on this device.`}
              >
                <RowPressable
                  accessibilityRole="button"
                  accessibilityLabel={gt`Sign out of AppShare Network`}
                  accessibilityHint={gt`Removes this device's sign-in. Saved Macs stay.`}
                  accessibilityState={{ disabled: signingOut, busy: signingOut }}
                  disabled={signingOut}
                  onPress={() => void signOut()}
                >
                  <ListRowLayout
                    icon="person.fill.xmark"
                    label={gt`Sign Out`}
                    tone="danger"
                    accessory={signingOut ? <AppActivityIndicator /> : undefined}
                  />
                </RowPressable>
              </SettingsSection>
            ) : null}
          </>
        )}
        {pendingSignOut ? (
          <Button
            label={gt`Check status`}
            icon="arrow.clockwise"
            tone="secondary"
            onPress={() => void checkStatus()}
          />
        ) : null}
        {notice ? (
          <Text textRole="footnote" className="px-4 text-foreground-muted">
            {notice}
          </Text>
        ) : null}
      </ScrollView>
    </SettingsScreen>
  );
}
