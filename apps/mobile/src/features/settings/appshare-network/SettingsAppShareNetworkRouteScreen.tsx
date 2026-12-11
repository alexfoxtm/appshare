import { useGT } from "gt-react-native";
import { useCallback, useEffect, useRef, useState } from "react";
import { Platform } from "react-native";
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
  type AppShareStatusRead,
  type AppShareSignOutResult,
} from "./appshareNetworkManagement";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import { useAppShareNetworkManagement } from "./useAppShareNetworkManagement";

/** Honest one-line state for a sign-out attempt that did not confirm. */
function signOutNotice(
  gt: ReturnType<typeof useGT>,
  result: AppShareSignOutResult,
): string | null {
  switch (result.kind) {
    case "signed-out":
      return gt`Signed out on this phone.`;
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
  const [notice, setNotice] = useState<string | null>(null);
  const mounted = useRef(true);

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  const refresh = useCallback(async () => {
    setRead(null);
    const next = await management.readStatus();
    if (mounted.current) setRead(next);
  }, [management]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  const signOut = useCallback(async () => {
    if (signingOut) return;
    setSigningOut(true);
    setNotice(null);
    const result = await management.signOut();
    if (!mounted.current) return;
    setSigningOut(false);
    // The acknowledgement never becomes a success claim by itself: the
    // page only shows what the reread account state says.
    if (result.kind === "signed-out" || result.kind === "not-signed-out") {
      setRead({ kind: "status", status: result.status });
    }
    setNotice(signOutNotice(gt, result));
  }, [gt, management, signingOut]);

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
            {accountKind === "signed-in" ? (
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
        {notice ? (
          <Text textRole="footnote" className="px-4 text-foreground-muted">
            {notice}
          </Text>
        ) : null}
      </ScrollView>
    </SettingsScreen>
  );
}
