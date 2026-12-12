import { T, useGT } from "gt-react-native";

import { HeaderButton } from "@react-navigation/elements";
import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { EnvironmentId } from "@t3tools/contracts";
import { AsyncResult } from "effect/reactivity";
import { Fragment, useLayoutEffect, useReducer, useRef, useState } from "react";
import { Platform, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppBar } from "../../components/ui/AppBar";
import type { AppBarAction } from "../../components/ui/AppBar.types";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { home } from "../../connection/homePairing";
import { NativeStackScreenOptions } from "../../native/StackHeader";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import { ConnectionScrollView } from "./ConnectionScrollView";
import { HomeDiscoverySection } from "./HomeDiscoverySection";
import { type DraftUrls, LocalEnvironmentList } from "./LocalEnvironmentList";
import { LinkedEnvironmentsSection } from "./LinkedEnvironmentsSection";
import { LinkSeveralEnvironmentsAction } from "./LinkSeveralEnvironments";
import {
  canScanPairingCode,
  PairEnvironmentSheet,
  PairingUnavailable,
} from "./PairEnvironmentSheet";
import { SavedMacMirrorSection } from "./SavedMacMirrorSection";

type PinIntent = { readonly environmentId: EnvironmentId; readonly pinned: boolean };

function withoutDraft(drafts: DraftUrls, environmentId: EnvironmentId) {
  if (!(environmentId in drafts)) return drafts;
  const next = { ...drafts };
  delete next[environmentId];
  return next;
}

export function ConnectionsRouteScreen() {
  const [draftUrls, setDraftUrls] = useState<DraftUrls>({});
  const gt = useGT();
  const {
    connectedEnvironments,
    onReconnectEnvironment,
    onRemoveEnvironmentPress,
    onSetEnvironmentEnabled,
    onSetEnvironmentPinned,
    onUpdateEnvironment,
  } = useRemoteConnections((environmentId) => {
    // A newer edit can have the same text, even after re-adding the same peer.
    const removedDraft = draftUrls[environmentId];
    setDraftUrls((prev) =>
      removedDraft && prev[environmentId] === removedDraft
        ? withoutDraft(prev, environmentId)
        : prev,
    );
  });
  const pinnedEnvironments = connectedEnvironments.filter((environment) => environment.isPinned);
  const unpinnedEnvironments = connectedEnvironments.filter((environment) => !environment.isPinned);
  const navigation = useNavigation();
  const insets = useSafeAreaInsets();
  const [expandedId, setExpandedId] = useState<EnvironmentId | null>(null);
  const [pairingOpen, setPairingOpen] = useState(false);
  const [policyDenied, setPolicyDenied] = useState(false);
  const pinIntent = useRef<PinIntent | null>(null);
  const [pinFailure, setPinFailure] = useState<PinIntent | null>(null);
  const focused = useIsFocused();
  const [savedMacsVersion, refreshSavedMacs] = useReducer((version: number) => version + 1, 0);
  const [discoveryVersion, refreshAfterDiscovery] = useReducer((version: number) => version + 1, 0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire the sheet and saved read even when blur and refocus are batched
  useLayoutEffect(() => {
    const unsubscribe = navigation.addListener("blur", () => {
      pinIntent.current = null;
      setPinFailure(null);
      setPairingOpen(false);
      setPolicyDenied(false);
      refreshSavedMacs();
    });
    return () => {
      pinIntent.current = null;
      unsubscribe();
    };
  }, [navigation]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a removed or moved row no longer owns the pending result
  useLayoutEffect(() => {
    const intent = pinIntent.current;
    if (!intent) return;
    const row = connectedEnvironments.find((item) => item.environmentId === intent.environmentId);
    if (!row || row.isPinned === intent.pinned) {
      pinIntent.current = null;
      setPinFailure(null);
    }
  }, [connectedEnvironments]);
  const handleSetPinned = async (environmentId: EnvironmentId, pinned: boolean) => {
    const intent = { environmentId, pinned };
    pinIntent.current = navigation.isFocused() ? intent : null;
    setPinFailure(null);
    const result = await onSetEnvironmentPinned(environmentId, pinned);
    if (pinIntent.current === intent && navigation.isFocused() && AsyncResult.isFailure(result)) {
      setPinFailure(intent);
    }
  };
  const local = home.isHomePairingAvailable();
  const offerPairing = local || canScanPairingCode();
  const openPairing = () => {
    if (navigation.isFocused() && offerPairing) setPairingOpen(true);
  };
  // Invalidate pending saves at the event, even if React batches a collapse and reopen.
  const editorRevision = useRef(0);
  const getEditorRevision = () => editorRevision.current;
  const handleToggle = (environmentId: EnvironmentId) => {
    editorRevision.current++;
    setExpandedId((prev) => (prev === environmentId ? null : environmentId));
  };
  const handleDraftUrlChange = (environmentId: EnvironmentId, nextUrl: string | undefined) => {
    editorRevision.current++;
    setDraftUrls((prev) =>
      nextUrl === undefined
        ? withoutDraft(prev, environmentId)
        : { ...prev, [environmentId]: { url: nextUrl } },
    );
  };

  const actions: Array<AppBarAction & { icon: string }> = [
    {
      accessibilityLabel: gt`Appearance settings`,
      icon: "gearshape",
      onPress: () => navigation.navigate("SettingsAppearance"),
    },
  ];
  if (offerPairing) {
    actions.push({
      accessibilityLabel: gt`Add Mac`,
      icon: "plus",
      onPress: openPairing,
    });
  }

  return (
    <View collapsable={false} className="flex-1 bg-sheet">
      <AppBar
        title={gt`Environments`}
        onClose={focused && navigation.canGoBack() ? () => navigation.goBack() : undefined}
        closeAccessibilityLabel={gt`Close environments`}
        actions={Platform.OS === "android" ? undefined : actions}
      />
      {Platform.OS === "android" ? (
        // Android's native stack accepts a headerRight view, while AppBar toolbar items use UIKit.
        <NativeStackScreenOptions
          options={{
            headerRight: ({ tintColor }) => (
              <View style={{ flexDirection: "row", gap: 8 }}>
                {actions.map(({ accessibilityLabel, icon, onPress }) => (
                  <HeaderButton
                    key={icon}
                    accessibilityLabel={accessibilityLabel}
                    onPress={onPress}
                    style={{ minHeight: 48, minWidth: 48, justifyContent: "center" }}
                  >
                    <SymbolView name={icon} size={24} tintColor={tintColor} />
                  </HeaderButton>
                ))}
              </View>
            ),
          }}
        />
      ) : null}
      <ConnectionScrollView
        className="flex-1"
        showsVerticalScrollIndicator={false}
        contentContainerStyle={{
          paddingBottom: Platform.OS === "android" ? Math.max(insets.bottom, 18) + 18 : 18,
          paddingHorizontal: 20,
          paddingTop: 16,
        }}
      >
        <View collapsable={false} className="gap-5">
          {pinnedEnvironments.length > 0 ? (
            <View collapsable={false} className="gap-3">
              <View className="px-1">
                <Text
                  accessibilityRole="header"
                  className="text-sm font-t3-bold uppercase text-foreground-muted"
                >
                  <T context="section heading for pinned environments">Pinned</T>
                </Text>
              </View>
              <LocalEnvironmentList
                environments={pinnedEnvironments}
                getEditorRevision={getEditorRevision}
                expandedId={expandedId}
                draftUrls={draftUrls}
                onDraftUrlChange={handleDraftUrlChange}
                onToggle={handleToggle}
                onReconnect={onReconnectEnvironment}
                onRemove={onRemoveEnvironmentPress}
                onSetEnabled={onSetEnvironmentEnabled}
                onSetPinned={handleSetPinned}
                pinFailureId={pinFailure?.pinned === false ? pinFailure.environmentId : null}
                onUpdate={onUpdateEnvironment}
              />
            </View>
          ) : null}
          {unpinnedEnvironments.length > 0 ? (
            <View
              collapsable={false}
              className={pinnedEnvironments.length > 0 ? "gap-3" : undefined}
            >
              {pinnedEnvironments.length > 0 ? (
                <View className="px-1">
                  <Text
                    accessibilityRole="header"
                    className="text-sm font-t3-bold uppercase text-foreground-muted"
                  >
                    <T context="section heading for unpinned environments">Other environments</T>
                  </Text>
                </View>
              ) : null}
              <LocalEnvironmentList
                environments={unpinnedEnvironments}
                getEditorRevision={getEditorRevision}
                expandedId={expandedId}
                draftUrls={draftUrls}
                onDraftUrlChange={handleDraftUrlChange}
                onToggle={handleToggle}
                onReconnect={onReconnectEnvironment}
                onRemove={onRemoveEnvironmentPress}
                onSetEnabled={onSetEnvironmentEnabled}
                onSetPinned={handleSetPinned}
                pinFailureId={pinFailure?.pinned ? pinFailure.environmentId : null}
                onUpdate={onUpdateEnvironment}
              />
            </View>
          ) : null}
          {offerPairing ? null : (
            <Text className="text-center text-sm leading-5 text-foreground-muted">
              <PairingUnavailable />
            </Text>
          )}
        </View>
        {focused && !pairingOpen ? (
          <SavedMacMirrorSection
            key={savedMacsVersion}
            refreshVersion={discoveryVersion}
            emptyAction={
              offerPairing ? (
                <View className="gap-2">
                  <Button
                    fullWidth
                    icon="plus"
                    label={gt`Add Mac`}
                    onPress={openPairing}
                    scaleOnPress
                    tone="primary"
                  />
                  <Text className="text-center text-sm leading-5 text-foreground-muted">
                    {local
                      ? gt`On your Mac, open AppShare → Pair Device… No account needed.`
                      : gt`Wi-Fi pairing is unavailable in this build.`}
                  </Text>
                </View>
              ) : undefined
            }
          />
        ) : null}
        {focused && Platform.OS === "ios" ? (
          <HomeDiscoverySection
            pairingOpen={pairingOpen}
            onUpdate={refreshAfterDiscovery}
            onPolicyDenied={setPolicyDenied}
          />
        ) : null}
        {connectedEnvironments
          .filter((environment) => environment.connectionState === "connected")
          .map((environment) => (
            <Fragment key={environment.environmentId}>
              <LinkedEnvironmentsSection
                environmentId={environment.environmentId}
                environmentLabel={environment.environmentLabel}
              />
              <LinkSeveralEnvironmentsAction
                environmentId={environment.environmentId}
                environmentLabel={environment.environmentLabel}
              />
            </Fragment>
          ))}
      </ConnectionScrollView>
      {focused && pairingOpen ? (
        <PairEnvironmentSheet
          policyDenied={policyDenied}
          onSaved={refreshSavedMacs}
          onClose={() => {
            setPairingOpen(false);
            refreshSavedMacs();
          }}
        />
      ) : null}
    </View>
  );
}
