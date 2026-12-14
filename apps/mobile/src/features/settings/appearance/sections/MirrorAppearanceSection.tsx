import { useGT } from "gt-react-native";
import { View } from "react-native";

import { ListChoiceRow } from "../../../../components/ui/ListChoiceRow";
import {
  MIRROR_FRAME_RATE_CHOICES,
  type MirrorFrameRate,
} from "../../../../lib/mirrorFrameRate";
import { SettingsSection } from "../../components/SettingsSection";
import { useAppearancePreferences } from "../AppearancePreferencesProvider";

function choiceLabel(gt: ReturnType<typeof useGT>, choice: MirrorFrameRate): string {
  return choice === "auto" ? gt`Auto` : gt`${{ rate: choice }} fps`;
}

export function MirrorAppearanceSection() {
  const gt = useGT();
  const { isReady, mirrorFrameRate, setMirrorFrameRate } = useAppearancePreferences();
  return (
    <SettingsSection
      title={gt`Mirror frame rate`}
      footer={gt`The frame rate this phone asks a mirrored Mac screen for. Window shares don't send a viewport, so they ignore it.`}
    >
      <View accessibilityRole="radiogroup">
        {MIRROR_FRAME_RATE_CHOICES.map((choice, index) => (
          <ListChoiceRow
            key={choice}
            label={choiceLabel(gt, choice)}
            description={choice === "auto" ? gt`Let the device choose.` : undefined}
            selected={mirrorFrameRate === choice}
            separated={index > 0}
            disabled={!isReady}
            onPress={() => setMirrorFrameRate(choice)}
          />
        ))}
      </View>
    </SettingsSection>
  );
}
