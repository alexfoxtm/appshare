import { msg, useGT, useMessages, type Msg } from "gt-react-native";
import { Pressable, View } from "react-native";
import { ScopedTheme, ScopedVariables } from "uniwind";

import { AppText as Text } from "../../../../components/ui/AppText";
import { ListChoiceRow as SettingsChoiceRow } from "../../../../components/ui/ListChoiceRow";
import type { MobileThemeAppearance, MobileThemeMode } from "../../../../lib/mobileTheme";
import { cn } from "../../../../lib/cn";
import { DEFAULT_MOBILE_THEME_ID } from "../../../../lib/mobileTheme";
import { SettingsSection } from "../../components/SettingsSection";
import { useAppearancePreferences } from "../AppearancePreferencesProvider";

const APPEARANCE_MODES: ReadonlyArray<{
  readonly id: MobileThemeMode;
  readonly label: string | Msg;
}> = [
  { id: "system", label: msg({ context: "system appearance" })`System` },
  { id: "light", label: msg({ context: "light appearance" })`Light` },
  { id: "dark", label: msg({ context: "dark appearance" })`Dark` },
];

function PreviewPane(props: { readonly compact?: boolean }) {
  return (
    <View className="flex-1 overflow-hidden bg-screen">
      <View
        className={cn("bg-card", props.compact ? "h-[18px] gap-0.5 px-1" : "h-[18px] gap-1 px-1.5")}
      >
        <View className="mt-2 flex-row items-center gap-1">
          <View className="size-1.5 rounded-full bg-primary" />
          <View className="h-1 flex-1 rounded-full bg-foreground-muted" />
        </View>
      </View>
      <View
        className={
          props.compact ? "flex-1 justify-between px-1 py-2" : "flex-1 justify-between px-1.5 py-2"
        }
      >
        <View className="gap-1">
          <View className="h-1.5 w-[72%] rounded-full bg-subtle-strong" />
          <View className="h-1.5 w-[46%] rounded-full bg-subtle-strong" />
        </View>
        <View className="items-end gap-1 pb-2">
          <View className="h-3 w-[78%] rounded-full bg-user-bubble" />
          <View className="h-1 w-[38%] rounded-full bg-foreground-muted" />
        </View>
      </View>
    </View>
  );
}

function ModePreview(props: { readonly mode: MobileThemeAppearance }) {
  const { themeVariablesByAppearance } = useAppearancePreferences();
  return (
    <ScopedTheme theme={props.mode}>
      <View className="h-24 w-14 self-center rounded-[16px] border-[1.5px] border-border bg-drawer p-[3px]">
        <View className="flex-1 flex-row overflow-hidden rounded-[11px]">
          <ScopedVariables variables={themeVariablesByAppearance[props.mode]}>
            <PreviewPane />
          </ScopedVariables>
        </View>
        <View className="absolute bottom-[6px] left-1/2 h-1 w-4 -translate-x-1/2 rounded-full bg-foreground-muted" />
      </View>
    </ScopedTheme>
  );
}

function ModeCard(props: {
  readonly disabled: boolean;
  readonly label: string;
  readonly mode: MobileThemeAppearance;
  readonly onPress: () => void;
  readonly selected: boolean;
}) {
  const gt = useGT();
  return (
    <Pressable
      accessibilityLabel={gt`${{ mode: props.label }} appearance`}
      accessibilityRole="radio"
      accessibilityState={{ checked: props.selected, disabled: props.disabled }}
      className={cn(
        "min-w-0 flex-1 gap-2 rounded-[24px] p-2 active:scale-[0.97]",
        props.selected
          ? "border-2 border-primary bg-subtle"
          : "border border-border bg-grouped-card",
      )}
      disabled={props.disabled}
      onPress={props.onPress}
    >
      <ModePreview mode={props.mode} />
      <Text
        className={
          props.selected
            ? "text-center text-base font-t3-bold text-foreground"
            : "text-center text-base text-foreground-muted"
        }
      >
        {props.label}
      </Text>
    </Pressable>
  );
}

function SectionLabel({ children }: { readonly children: string }) {
  return <Text className="px-2 text-sm font-t3-medium text-foreground-muted">{children}</Text>;
}

export function ThemeAppearanceSection() {
  const gt = useGT();
  const m = useMessages();
  const {
    isReady,
    setThemeIdForBothAppearances,
    setThemeMode,
    systemColorsActive,
    systemColorsAvailable,
    themeAppearance,
    themeMode,
  } = useAppearancePreferences();

  return (
    <View className="gap-6">
      <View className="gap-2">
        <SectionLabel>{gt`Color scheme`}</SectionLabel>
        <View accessibilityRole="radiogroup" className="flex-row gap-2">
          {APPEARANCE_MODES.map((mode) => (
            <ModeCard
              disabled={!isReady}
              key={mode.id}
              label={m(mode.label)}
              mode={mode.id === "system" ? themeAppearance : mode.id}
              onPress={() => setThemeMode(mode.id)}
              selected={mode.id === themeMode}
            />
          ))}
        </View>
      </View>
      {systemColorsAvailable ? (
        <SettingsSection title={gt({ context: "app color palette" })`Colors`}>
          <View accessibilityRole="radiogroup">
            <SettingsChoiceRow
              label="AppShare"
              description={gt`The AppShare palette.`}
              disabled={!isReady}
              selected={!systemColorsActive}
              onPress={() => setThemeIdForBothAppearances(DEFAULT_MOBILE_THEME_ID)}
            />
            <SettingsChoiceRow
              label="Material You"
              description={gt`Colors from your wallpaper.`}
              disabled={!isReady}
              selected={systemColorsActive}
              onPress={() => setThemeIdForBothAppearances("material-you")}
              separated
            />
          </View>
        </SettingsSection>
      ) : null}
    </View>
  );
}
