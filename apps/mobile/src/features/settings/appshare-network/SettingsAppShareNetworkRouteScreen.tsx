import { useFocusEffect } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useRef, useState } from "react";
import { AccessibilityInfo, Platform } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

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
} from "./appshareNetworkManagement";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import { useAppShareNetworkManagement } from "./useAppShareNetworkManagement";

/** Honest one-line state for a sign-out attempt. */
function signOutNotice(gt: ReturnType<typeof useGT>, result: AppShareSignOutResult): string {
  switch (result.kind) {
    case "signed-out":
      switch (result.status.signOutFailure) {
        case "remote-revocation-unconfirmed":
          return gt`Signed out on this phone. Remote sign-out couldn't be confirmed.`;
        case "logout-preference":
          return gt`Signed out on this phone. Couldn't save the auto-start setting.`;
        default:
          return gt`Signed out on this phone.`;
      }
    case "pending":
      return gt`AppShare Network is still finishing. Check the status before trying again.`;
    case "not-signed-out":
      return accountStateOf(result.status) === "signed-in"
        ? gt`Still signed in. AppShare Network didn't confirm the sign-out.`
        : gt`Couldn't confirm the sign-out. Check the account state again.`;
    case "failed":
      return gt`Couldn't sign out. Try again.`;
    case "unavailable":
      return gt`AppShare Network isn't available in this build.`;
  }
}

export function SettingsAppShareNetworkRouteScreen() {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const management = useAppShareNetworkManagement();
  const [read, setRead] = useState<AppShareStatusRead | null>(null);
  const [signingOut, setSigningOut] = useState(false);
  /** A logout ticket kept until exact terminal evidence or explicit recovery. */
  const [pendingSignOut, setPendingSignOut] = useState<{ readonly generation: number | null } | null>(
    null,
  );
  const [notice, setNotice] = useState<string | null>(null);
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

  useEffect(() => {
    if (notice) AccessibilityInfo.announceForAccessibility(notice);
  }, [notice]);

  const applyStatus = useCallback((status: AppShareAccountStatus) => {
    readGeneration.current += 1;
    setRead({ kind: "status", status });
  }, []);

  const refresh = useCallback(async () => {
    const generation = ++readGeneration.current;
    setNotice(null);
    setRead(null);
    const next = await management.readStatus();
    if (!mounted.current || generation !== readGeneration.current) return;
    setRead(next);
  }, [management]);

  // Status can change while this page stays mounted across background and
  // foreground, so read it again every time the page gets focus.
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
    const result = await management.signOut();
    signingOutRef.current = false;
    if (!mounted.current) return;
    setSigningOut(false);

    switch (result.kind) {
      case "unavailable":
        // Settle immediately: a spinner with nothing checking is a lie.
        readGeneration.current += 1;
        setRead({ kind: "unavailable" });
        setPendingSignOut(null);
        break;
      case "failed":
        if (result.status) applyStatus(result.status);
        else {
          readGeneration.current += 1;
          setRead({ kind: "failed", code: result.code });
        }
        setPendingSignOut(null);
        break;
      case "pending":
        if (result.status) applyStatus(result.status);
        setPendingSignOut({ generation: result.generation });
        break;
      case "signed-out":
      case "not-signed-out":
        applyStatus(result.status);
        setPendingSignOut(null);
        break;
    }
    setNotice(signOutNotice(gt, result));
  }, [applyStatus, gt, management]);

  const checkStatus = useCallback(async () => {
    if (!pendingSignOut) return;
    const generation = ++readGeneration.current;
    const next = await management.readStatus();
    if (!mounted.current || generation !== readGeneration.current) return;
    setRead(next);
    const recovery = recoverPendingSignOut(pendingSignOut.generation, next);
    switch (recovery.kind) {
      case "confirmed":
        setPendingSignOut(null);
        setNotice(gt`Signed out on this phone.`);
        break;
      case "failed":
        setPendingSignOut(null);
        setNotice(gt`Couldn't sign out. Try again.`);
        break;
      case "superseded":
        setPendingSignOut(null);
        setNotice(gt`A newer network change replaced the sign-out. Check the account state.`);
        break;
      case "unavailable":
        setPendingSignOut(null);
        break;
      case "unreadable":
        setNotice(gt`Couldn't read the account. Try again.`);
        break;
      case "waiting":
        setNotice(gt`The sign-out hasn't finished yet. Check again in a moment.`);
        break;
    }
  }, [gt, management, pendingSignOut]);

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
          <SettingsSection title={gt`This phone`}>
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
            <SettingsSection title={gt`This phone`}>
              <ListRowLayout
                icon="exclamationmark.triangle"
                label={gt`Couldn't read the account`}
                description={gt`AppShare Network didn't answer. Nothing was changed.`}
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
                    ? gt`AppShare Network has this phone's sign-in.`
                    : accountKind === "signed-out"
                      ? gt`This phone has no AppShare Network sign-in.`
                      : gt`AppShare Network didn't report a sign-in state.`)
                }
                detail={status?.name ?? undefined}
              />
            </SettingsSection>
            {!pendingSignOut && signOutAvailable(status) ? (
              <SettingsSection
                footer={gt`Signing out removes this phone's AppShare sign-in. Saved Macs stay on this phone.`}
              >
                <RowPressable
                  accessibilityRole="button"
                  accessibilityLabel={gt`Sign out of AppShare Network`}
                  accessibilityHint={gt`Removes this phone's sign-in. Saved Macs stay.`}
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
