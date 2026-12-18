import { msg, useGT, useMessages, type Msg } from "gt-react-native";
import { useState } from "react";
import { Pressable, useWindowDimensions, View } from "react-native";
import { ScopedTheme, ScopedVariables } from "uniwind";

import { AppText as Text } from "../../../../components/ui/AppText";
import { ListChoiceRow as SettingsChoiceRow } from "../../../../components/ui/ListChoiceRow";
import type { MobileThemeAppearance, MobileThemeMode } from "../../../../lib/mobileTheme";
import { cn } from "../../../../lib/cn";
import { MOBILE_LIST_TEXT_COLUMN } from "../../../../lib/designTokens";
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

function PreviewPane(props: { readonly compact: boolean }) {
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
          props.compact ? "flex-1 justify-between px-1 pt-1" : "flex-1 justify-between px-1.5 py-2"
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

function ModePreview(props: { readonly mode: MobileThemeMode; readonly stacked: boolean }) {
  const { themeVariablesByAppearance } = useAppearancePreferences();
  const panes: readonly MobileThemeAppearance[] =
    props.mode === "system" ? ["light", "dark"] : [props.mode];
  return (
    <View
      className={cn(
        "self-center rounded-[16px] border-[1.5px] border-border bg-drawer p-[3px]",
        props.stacked ? "h-20 w-12" : "h-24 w-14",
      )}
    >
      <View className="flex-1 flex-row overflow-hidden rounded-[11px]">
        {panes.map((appearance) => (
          <ScopedTheme key={appearance} theme={appearance}>
            <ScopedVariables variables={themeVariablesByAppearance[appearance]}>
              <PreviewPane compact={props.stacked || props.mode === "system"} />
            </ScopedVariables>
          </ScopedTheme>
        ))}
      </View>
      <View className="absolute bottom-[6px] left-1/2 h-1 w-4 -translate-x-1/2 rounded-full bg-foreground-muted" />
    </View>
  );
}

function ModeCard(props: {
  readonly disabled: boolean;
  readonly label: string;
  readonly mode: MobileThemeMode;
  readonly stacked: boolean;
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
        "min-w-0 rounded-[24px] p-2 active:scale-[0.97]",
        props.stacked ? "w-full flex-row items-center gap-3" : "flex-1 gap-2",
        props.selected
          ? "border-2 border-primary bg-subtle"
          : "border border-border bg-grouped-card",
      )}
      disabled={props.disabled}
      onPress={props.onPress}
    >
      <ModePreview mode={props.mode} stacked={props.stacked} />
      <Text
        className={cn(
          "text-base",
          props.stacked ? "min-w-0 flex-1" : "text-center",
          props.selected ? "font-t3-bold text-foreground" : "text-foreground-muted",
        )}
      >
        {props.label}
      </Text>
    </Pressable>
  );
}

function SectionLabel({ children }: { readonly children: string }) {
  return (
    <Text
      accessibilityRole="header"
      className={cn(
        MOBILE_LIST_TEXT_COLUMN.className,
        "text-sm font-t3-medium text-foreground-muted",
      )}
    >
      {children}
    </Text>
  );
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
    themeMode,
  } = useAppearancePreferences();
  const { fontScale } = useWindowDimensions();
  const [groupWidth, setGroupWidth] = useState<number>();
  const [labelWidth, setLabelWidth] = useState(0);
  const modes = APPEARANCE_MODES.map(({ id, label }) => ({ id, label: m(label) }));
  // Each card must fit the preview or the widest selected label, plus padding and border.
  const cardWidth = Math.max(56, labelWidth) + 2 * (8 + 2);
  const stacked =
    fontScale >= 1.5 || (groupWidth !== undefined && groupWidth < 3 * cardWidth + 2 * 8);

  return (
    <View className="gap-6">
      <View className="gap-2">
        <SectionLabel>{gt`Color scheme`}</SectionLabel>
        <View
          accessibilityRole="radiogroup"
          accessibilityLabel={gt`Color scheme`}
          className={stacked ? "gap-2" : "flex-row gap-2"}
          onLayout={(event) => setGroupWidth(event.nativeEvent.layout.width)}
        >
          <View
            className="absolute opacity-0"
            pointerEvents="none"
            accessibilityElementsHidden
            importantForAccessibility="no-hide-descendants"
          >
            <Text
              className="text-base font-t3-bold"
              onLayout={(event) => setLabelWidth(event.nativeEvent.layout.width)}
            >
              {modes.map((mode) => mode.label).join("\n")}
            </Text>
          </View>
          {modes.map((mode) => (
            <ModeCard
              disabled={!isReady}
              key={mode.id}
              label={mode.label}
              mode={mode.id}
              stacked={stacked}
              onPress={() => setThemeMode(mode.id)}
              selected={mode.id === themeMode}
            />
          ))}
        </View>
      </View>
      {systemColorsAvailable ? (
        <SettingsSection
          titleAccessibilityRole="header"
          title={gt({ context: "app color palette" })`Colors`}
        >
          <View
            accessibilityRole="radiogroup"
            accessibilityLabel={gt({ context: "app color palette" })`Colors`}
          >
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
