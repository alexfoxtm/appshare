import { T, useGT } from "gt-react-native";
import { ScreenScrollView as ScrollView } from "../../components/ui/ScreenScrollView";

import { HeaderButton } from "@react-navigation/elements";
import { useNavigation } from "@react-navigation/native";
import type { EnvironmentId } from "@t3tools/contracts";
import { Fragment, useState } from "react";
import { Platform, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppBar } from "../../components/ui/AppBar";
import type { AppBarAction } from "../../components/ui/AppBar.types";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { NativeStackScreenOptions } from "../../native/StackHeader";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import { LocalEnvironmentList } from "./LocalEnvironmentList";
import { LinkedEnvironmentsSection } from "./LinkedEnvironmentsSection";
import { LinkSeveralEnvironmentsAction } from "./LinkSeveralEnvironments";
import { PairEnvironmentSheet } from "./PairEnvironmentSheet";
import { SavedMacMirrorSection } from "./SavedMacMirrorSection";

export function ConnectionsRouteScreen() {
  const gt = useGT();
  const {
    connectedEnvironments,
    onReconnectEnvironment,
    onRemoveEnvironmentPress,
    onSetEnvironmentEnabled,
    onSetEnvironmentPinned,
    onUpdateEnvironment,
  } = useRemoteConnections();
  const pinnedEnvironments = connectedEnvironments.filter((environment) => environment.isPinned);
  const unpinnedEnvironments = connectedEnvironments.filter((environment) => !environment.isPinned);
  const navigation = useNavigation();
  const insets = useSafeAreaInsets();
  const [expandedId, setExpandedId] = useState<EnvironmentId | null>(null);
  const [pairingOpen, setPairingOpen] = useState(false);
  const [draftUrls, setDraftUrls] = useState<Readonly<Partial<Record<EnvironmentId, string>>>>({});
  const handleToggle = (environmentId: EnvironmentId) => {
    setExpandedId((prev) => (prev === environmentId ? null : environmentId));
  };
  const handleDraftUrlChange = (environmentId: EnvironmentId, nextUrl: string | undefined) => {
    setDraftUrls((prev) => {
      if (nextUrl === undefined) {
        if (!(environmentId in prev)) return prev;
        const next = { ...prev };
        delete next[environmentId];
        return next;
      }
      return prev[environmentId] === nextUrl ? prev : { ...prev, [environmentId]: nextUrl };
    });
  };

  const actions = [
    {
      accessibilityLabel: gt`Appearance settings`,
      icon: "gearshape",
      onPress: () => navigation.navigate("SettingsAppearance"),
    },
    {
      accessibilityLabel: gt`Add environment`,
      icon: "plus",
      onPress: () => setPairingOpen(true),
    },
  ] satisfies ReadonlyArray<AppBarAction>;

  return (
    <View collapsable={false} className="flex-1 bg-sheet">
      <AppBar
        title={gt`Environments`}
        onClose={() => navigation.goBack()}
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
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerStyle={{
          paddingBottom: Math.max(insets.bottom, 18) + 18,
          paddingHorizontal: 20,
          paddingTop: 16,
        }}
      >
        <View collapsable={false} className="gap-5">
          {pinnedEnvironments.length > 0 ? (
            <View collapsable={false} className="gap-3">
              <View className="px-1">
                <Text className="text-sm font-t3-bold uppercase text-foreground-muted">
                  <T context="section heading for pinned environments">Pinned</T>
                </Text>
              </View>
              <LocalEnvironmentList
                environments={pinnedEnvironments}
                expandedId={expandedId}
                draftUrls={draftUrls}
                onDraftUrlChange={handleDraftUrlChange}
                onToggle={handleToggle}
                onReconnect={onReconnectEnvironment}
                onRemove={onRemoveEnvironmentPress}
                onSetEnabled={onSetEnvironmentEnabled}
                onSetPinned={onSetEnvironmentPinned}
                onUpdate={onUpdateEnvironment}
              />
            </View>
          ) : null}
          {unpinnedEnvironments.length > 0 || pinnedEnvironments.length === 0 ? (
            <View
              collapsable={false}
              className={pinnedEnvironments.length > 0 ? "gap-3" : undefined}
            >
              {pinnedEnvironments.length > 0 ? (
                <View className="px-1">
                  <Text className="text-sm font-t3-bold uppercase text-foreground-muted">
                    <T context="section heading for unpinned environments">Other environments</T>
                  </Text>
                </View>
              ) : null}
              <LocalEnvironmentList
                environments={unpinnedEnvironments}
                expandedId={expandedId}
                draftUrls={draftUrls}
                onDraftUrlChange={handleDraftUrlChange}
                onToggle={handleToggle}
                onReconnect={onReconnectEnvironment}
                onRemove={onRemoveEnvironmentPress}
                onSetEnabled={onSetEnvironmentEnabled}
                onSetPinned={onSetEnvironmentPinned}
                onUpdate={onUpdateEnvironment}
              />
            </View>
          ) : null}
        </View>
        <SavedMacMirrorSection />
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
      </ScrollView>
      {pairingOpen ? <PairEnvironmentSheet onClose={() => setPairingOpen(false)} /> : null}
    </View>
  );
}
