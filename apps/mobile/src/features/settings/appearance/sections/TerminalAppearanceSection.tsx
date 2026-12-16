import { useGT } from "gt-react-native";
import { MonospaceFontRow } from "./TextAppearanceSection";
import { useFormattingLocale } from "../../../../i18n/formattingLocale";
import {
  MAX_TERMINAL_FONT_SIZE,
  MIN_TERMINAL_FONT_SIZE,
  TERMINAL_FONT_SIZE_STEP,
} from "../../../../lib/appearancePreferences";
import { SettingsSection } from "../../components/SettingsSection";
import { SettingsSwitchRow } from "../../components/SettingsSwitchRow";
import { useAppearancePreferences } from "../AppearancePreferencesProvider";
import {
  AppearancePreviewSeparator,
  TerminalAppearancePreview,
} from "../components/AppearancePreviews";
import { FontSizeSliderRow } from "../components/FontSizeSliderRow";

export function TerminalAppearanceSection() {
  const gt = useGT();
  const locale = useFormattingLocale();
  const { isReady, appearance, setTerminalFontSize } = useAppearancePreferences();
  const fontSizeFormat = new Intl.NumberFormat(locale, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  });
  const title = gt({ context: "settings section for the terminal" })`Terminal`;
  const customLabel = gt`Custom font size`;
  const sizeLabel = gt`Font size`;
  const custom = appearance.isTerminalFontSizeCustom;

  const handleToggleCustom = (enabled: boolean) => {
    setTerminalFontSize(enabled ? appearance.terminalFontSize : null);
  };

  return (
    <SettingsSection titleAccessibilityRole="header" title={title}>
      <TerminalAppearancePreview fontSize={appearance.terminalFontSize} />
      <AppearancePreviewSeparator />
      <MonospaceFontRow />
      <SettingsSwitchRow
        disabled={!isReady}
        icon="terminal"
        label={customLabel}
        accessibilityLabel={[customLabel, title].join(", ")}
        onValueChange={handleToggleCustom}
        value={custom}
      />
      {custom ? (
        <FontSizeSliderRow
          disabled={!isReady}
          icon="textformat.size"
          label={sizeLabel}
          accessibilityLabel={[sizeLabel, title].join(", ")}
          max={MAX_TERMINAL_FONT_SIZE}
          min={MIN_TERMINAL_FONT_SIZE}
          onChange={setTerminalFontSize}
          step={TERMINAL_FONT_SIZE_STEP}
          value={appearance.terminalFontSize}
          formatValue={(size) => gt`${{ size: fontSizeFormat.format(size) }} pt`}
        />
      ) : null}
    </SettingsSection>
  );
}
