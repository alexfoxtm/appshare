import { useGT } from "gt-react-native";
import { AppearanceScrollView } from "./appearance/components/AppearanceScrollView";
import { Platform } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { nativeApplicationVersion, nativeBuildVersion } from "expo-application";
import { useCSSVariable } from "uniwind";

import { ListRowLayout } from "../../components/ui/ListRowLayout";
import { useNavigationContentClearance } from "../navigation/useNavigationContentClearance";
import { SettingsRow } from "./components/SettingsRow";
import { SettingsScreen } from "./components/SettingsScreen";
import { SettingsSection } from "./components/SettingsSection";
import { AndroidNavigationAppearanceSection } from "./appearance/sections/AndroidNavigationAppearanceSection";
import { MirrorAppearanceSection } from "./appearance/sections/MirrorAppearanceSection";
import { TerminalAppearanceSection } from "./appearance/sections/TerminalAppearanceSection";
import { TextAppearanceSection } from "./appearance/sections/TextAppearanceSection";
import { ThemeAppearanceSection } from "./appearance/sections/ThemeAppearanceSection";

export function SettingsAppearanceRouteScreen() {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const navigationClearance = useNavigationContentClearance();
  const [rowHover, groupedCard] = useCSSVariable(["--color-row-hover", "--color-grouped-card"]);
  const destinationHover =
    rowHover !== undefined && rowHover === groupedCard ? "bg-card" : undefined;

  return (
    <SettingsScreen title={gt`Appearance`}>
      <AppearanceScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerClassName="gap-6 px-5 pt-4"
        contentContainerStyle={{
          // The floating chrome owns the bottom edge on Android; elsewhere the
          // screen keeps its safe-area padding.
          paddingBottom:
            navigationClearance > 0 ? navigationClearance + 18 : Math.max(insets.bottom, 18) + 18,
        }}
      >
        <ThemeAppearanceSection />
        {Platform.OS === "android" ? <AndroidNavigationAppearanceSection /> : null}
        <TextAppearanceSection />
        <TerminalAppearanceSection />
        <MirrorAppearanceSection />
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
      </AppearanceScrollView>
    </SettingsScreen>
  );
}
