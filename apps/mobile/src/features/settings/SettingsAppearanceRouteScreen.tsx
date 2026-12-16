import { useGT } from "gt-react-native";
import { AppearanceScrollView } from "./appearance/components/AppearanceScrollView";
import { Platform, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { nativeApplicationVersion, nativeBuildVersion } from "expo-application";
import { useCSSVariable } from "uniwind";

import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { ListRowLayout } from "../../components/ui/ListRowLayout";
import { useNavigationContentClearance } from "../navigation/useNavigationContentClearance";
import { SettingsRow } from "./components/SettingsRow";
import { SettingsScreen } from "./components/SettingsScreen";
import { SettingsSection } from "./components/SettingsSection";
import { useAppearancePreferences } from "./appearance/AppearancePreferencesProvider";
import { AndroidNavigationAppearanceSection } from "./appearance/sections/AndroidNavigationAppearanceSection";
import { MirrorAppearanceSection } from "./appearance/sections/MirrorAppearanceSection";
import { TerminalAppearanceSection } from "./appearance/sections/TerminalAppearanceSection";
import { TextAppearanceSection } from "./appearance/sections/TextAppearanceSection";
import { ThemeAppearanceSection } from "./appearance/sections/ThemeAppearanceSection";

export function SettingsAppearanceRouteScreen() {
  const gt = useGT();
  const {
    isReady,
    preferencesLoadState,
    retryPreferencesLoad,
    preferencesSaveState,
    retryPreferencesSave,
  } = useAppearancePreferences();
  const failure =
    preferencesSaveState.status === "failed"
      ? {
          message: gt`Couldn't save settings.`,
          label: gt`Try again`,
          retry: preferencesSaveState.canRetry ? retryPreferencesSave : null,
        }
      : !isReady && preferencesLoadState.status === "failed"
        ? {
            message: gt`Couldn't load settings.`,
            label: gt`Reload settings`,
            retry: preferencesLoadState.canRetry ? retryPreferencesLoad : null,
          }
        : null;
  const insets = useSafeAreaInsets();
  const navigationClearance = useNavigationContentClearance();
  const [rowHover, groupedCard] = useCSSVariable(["--color-row-hover", "--color-grouped-card"]);
  const destinationHover =
    rowHover !== undefined && rowHover === groupedCard ? "bg-card" : undefined;

  return (
    <SettingsScreen title={gt`Settings`}>
      <AppearanceScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        stickyHeaderIndices={failure ? [0] : undefined}
        className="flex-1"
        contentContainerClassName="gap-6 pt-4"
        contentContainerStyle={{
          // The iOS scroll wrapper already excludes both horizontal safe areas.
          paddingLeft: Platform.OS === "android" ? Math.max(20, insets.left) : 20,
          paddingRight: Platform.OS === "android" ? Math.max(20, insets.right) : 20,
          // The floating chrome owns the bottom edge on Android; elsewhere the
          // screen keeps its safe-area padding.
          paddingBottom:
            navigationClearance > 0 ? navigationClearance + 18 : Math.max(insets.bottom, 18) + 18,
        }}
      >
        {failure ? (
          <SettingsSection>
            <View className="flex-row flex-wrap items-center justify-between gap-2 px-4 py-3">
              <AppText
                accessibilityRole="alert"
                accessibilityLiveRegion="polite"
                textRole="body"
                className="shrink text-danger-foreground"
              >
                {failure.message}
              </AppText>
              {failure.retry ? (
                <Button
                  label={failure.label}
                  icon="arrow.clockwise"
                  tone="secondary"
                  onPress={failure.retry}
                />
              ) : null}
            </View>
          </SettingsSection>
        ) : !isReady ? (
          <SettingsSection>
            <ListRowLayout label={gt`Loading settings…`} labelAccessibilityLiveRegion="polite" />
          </SettingsSection>
        ) : null}
        <SettingsSection>
          <SettingsRow
            icon="point.3.connected.trianglepath.dotted"
            label={gt`AppShare Network`}
            target="SettingsAppShareNetwork"
            interactionClassName={destinationHover}
          />
        </SettingsSection>
        <ThemeAppearanceSection />
        {Platform.OS === "android" ? <AndroidNavigationAppearanceSection /> : null}
        <TextAppearanceSection />
        <TerminalAppearanceSection />
        <MirrorAppearanceSection />
        <SettingsSection titleAccessibilityRole="header" title={gt`About`}>
          <ListRowLayout
            label={gt`App version`}
            detail={nativeApplicationVersion ?? gt`Unavailable`}
          />
          <ListRowLayout
            label={gt({ context: "installed app build number" })`Build`}
            detail={nativeBuildVersion ?? gt`Unavailable`}
          />
          <SettingsRow
            icon="info.circle"
            label={gt`Open source licenses`}
            target="SettingsOpenSourceLicenses"
            interactionClassName={destinationHover}
          />
        </SettingsSection>
      </AppearanceScrollView>
    </SettingsScreen>
  );
}
