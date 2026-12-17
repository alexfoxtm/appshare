import { useGT } from "gt-react-native";
import { View } from "react-native";

import { ListChoiceRow as SettingsChoiceRow } from "../../../../components/ui/ListChoiceRow";
import { SettingsSection } from "../../components/SettingsSection";
import { useAppearancePreferences } from "../AppearancePreferencesProvider";

export function AndroidNavigationAppearanceSection() {
  const gt = useGT();
  const { isReady, androidNavigationStyle, setAndroidNavigationStyle } = useAppearancePreferences();
  return (
    <SettingsSection
      titleAccessibilityRole="header"
      title={gt({ context: "navigation bar style" })`Navigation`}
    >
      <View
        accessibilityRole="radiogroup"
        accessibilityLabel={gt({ context: "navigation bar style" })`Navigation`}
      >
        <SettingsChoiceRow
          label="One UI"
          description={gt`A floating navigation bar, as on Galaxy phones.`}
          disabled={!isReady}
          selected={androidNavigationStyle === "one-ui"}
          onPress={() => setAndroidNavigationStyle("one-ui")}
        />
        <SettingsChoiceRow
          label="Material"
          description={gt`A bottom bar or side rail, depending on available space.`}
          disabled={!isReady}
          selected={androidNavigationStyle === "material"}
          onPress={() => setAndroidNavigationStyle("material")}
          separated
        />
      </View>
    </SettingsSection>
  );
}
