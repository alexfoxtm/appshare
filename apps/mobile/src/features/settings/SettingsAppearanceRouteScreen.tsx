import { useAtomValue } from "@effect/atom-react";
import { saveMobilePreferences, usageLimitsShowUsedAtom } from "../../state/preferences";
import { useAtomCommand } from "../../state/use-atom-command";
import { SettingsSwitchRow } from "./components/SettingsSwitchRow";
import { useGT } from "gt-react-native";
import { Platform } from "react-native";
import { AndroidNavigationAppearanceSection } from "./appearance/sections/AndroidNavigationAppearanceSection";
import { ScreenScrollView as ScrollView } from "../../components/ui/ScreenScrollView";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { nativeApplicationVersion, nativeBuildVersion } from "expo-application";
import { useCSSVariable } from "uniwind";

import { ListRowLayout } from "../../components/ui/ListRowLayout";
import { SettingsRow } from "./components/SettingsRow";
import { SettingsScreen } from "./components/SettingsScreen";
import { SettingsSection } from "./components/SettingsSection";
import { CodeAppearanceSection } from "./appearance/sections/CodeAppearanceSection";
import { TerminalAppearanceSection } from "./appearance/sections/TerminalAppearanceSection";
import { TextAppearanceSection } from "./appearance/sections/TextAppearanceSection";
import { ThemeAppearanceSection } from "./appearance/sections/ThemeAppearanceSection";
import { ToolCallsAppearanceSection } from "./appearance/sections/ToolCallsAppearanceSection";

export function SettingsAppearanceRouteScreen() {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const showUsed = useAtomValue(usageLimitsShowUsedAtom);
  const savePreferences = useAtomCommand(saveMobilePreferences);
  const [rowHover, groupedCard] = useCSSVariable(["--color-row-hover", "--color-grouped-card"]);
  const destinationHover =
    rowHover !== undefined && rowHover === groupedCard ? "bg-card" : undefined;

  return (
    <SettingsScreen title={gt`Appearance`}>
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerClassName="gap-6 px-5 pt-4"
        contentContainerStyle={{
          paddingBottom: Math.max(insets.bottom, 18) + 18,
        }}
      >
        <ThemeAppearanceSection />
        {Platform.OS === "android" ? <AndroidNavigationAppearanceSection /> : null}
        <TextAppearanceSection />
        <TerminalAppearanceSection />
        <CodeAppearanceSection />
        <ToolCallsAppearanceSection />
        <SettingsSection>
          <SettingsSwitchRow
            label={gt`Show usage consumed`}
            subtitle={gt`Fill usage limit bars from 0% to 100% used instead of draining the remaining allowance.`}
            disabled={showUsed === null}
            value={showUsed === true}
            onValueChange={(value) => void savePreferences({ usageLimitsShowUsed: value })}
          />
        </SettingsSection>
        <SettingsSection>
          <SettingsRow
            icon="point.3.connected.trianglepath.dotted"
            label={gt`AppShare Network`}
            target="SettingsAppShareNetwork"
            interactionClassName={destinationHover}
          />
        </SettingsSection>
        <SettingsSection title={gt`About`}>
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
      </ScrollView>
    </SettingsScreen>
  );
}
