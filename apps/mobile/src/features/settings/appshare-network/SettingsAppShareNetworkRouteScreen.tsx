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
  signOutAvailable,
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
        : gt`Couldn't confirm the sign-out. Check the status again.`;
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
  /** The logout was sent but its outcome is not authoritative yet. */
  const [unconfirmedSignOut, setUnconfirmedSignOut] = useState(false);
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

  const readIntoView = useCallback(
    async (clearNotice: boolean) => {
      const generation = ++readGeneration.current;
      if (clearNotice) setNotice(null);
      setRead(null);
      const next = await management.readStatus();
      if (!mounted.current || generation !== readGeneration.current) return;
      setRead(next);
      // A pending logout stays unconfirmed until status is authoritative for
      // it: signed out, or a native retry marker. A stale signed-in row must
      // not re-enable the destructive action.
      setUnconfirmedSignOut((previous) => {
        if (!previous || next.kind !== "status") return previous;
        return accountStateOf(next.status) === "signed-out" || next.status.canSignOut === true
          ? false
          : previous;
      });
    },
    [management],
  );

  const refresh = useCallback(() => readIntoView(true), [readIntoView]);

  // Status can change while this page stays mounted across background and
  // foreground, so read it again every time the page gets focus.
  useFocusEffect(
    useCallback(() => {
      void readIntoView(false);
    }, [readIntoView]),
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
    const resultStatus = result.kind === "unavailable" ? null : result.status;
    // Apply the authoritative reread, or invalidate the old row when the
    // request left no authoritative answer.
    readGeneration.current += 1;
    if (resultStatus) setRead({ kind: "status", status: resultStatus });
    else setRead(null);
    setUnconfirmedSignOut(
      result.kind === "pending" || (result.kind === "failed" && !resultStatus),
    );
    setNotice(signOutNotice(gt, result));
  }, [gt, management]);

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
            {!unconfirmedSignOut && signOutAvailable(status) ? (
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
        {unconfirmedSignOut ? (
          <Button
            label={gt`Check status`}
            icon="arrow.clockwise"
            tone="secondary"
            onPress={() => void refresh()}
          />
        ) : null}
        {notice ? (
          <Text
            textRole="footnote"
            className="px-4 text-foreground-muted"
            accessibilityLiveRegion="polite"
          >
            {notice}
          </Text>
        ) : null}
      </ScrollView>
    </SettingsScreen>
  );
}
