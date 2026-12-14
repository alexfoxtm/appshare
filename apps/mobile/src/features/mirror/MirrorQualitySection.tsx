/**
 * The Display card's Quality section: Auto and the supported presets, the
 * Mac's current quality and what runs. It sends one bitrate (kind 17) and
 * never touches the picture's size, the display or the connection.
 */

import { ActivityIndicator, View } from "react-native";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import {
  qualityName,
  qualityPresets,
  qualitySelection,
  qualitySummary,
  type QualitySelection,
} from "./mirrorQuality.ts";

export function MirrorQualitySection(props: {
  /** The Mac's settings, or null before it sends any (then no section). */
  readonly settings: HostSettings | null;
  readonly busy: boolean;
  readonly disabled: boolean;
  /** A refusal or failure line; null while all is well. */
  readonly note: string | null;
  /** A preset, or null for Auto. */
  readonly onChange: (bitrate: number | null) => void;
  /**
   * The overflow menu panel is always dark, while the Display card follows
   * the app theme: "dark" pins the dark menu ink, "theme" keeps the tokens.
   */
  readonly tone?: "theme" | "dark";
}) {
  const dark = props.tone === "dark";
  const titleTone = dark ? "text-[#F5F5F5]" : "text-secondary-foreground";
  const mutedTone = dark ? "text-[#838383]" : "text-foreground-muted";
  const cardTone = dark ? "bg-[#26272B]" : "bg-secondary";
  const selectedBorder = dark ? "border-[#4B7CF3]" : "border-primary";
  const checkTone = dark ? "accent-[#4B7CF3]" : "accent-primary";
  const noteTone = dark ? "text-[#FF6467]" : "text-danger";
  const settings = props.settings;
  if (settings === null || !settings.supported) return null;
  const selection: QualitySelection = qualitySelection(settings);
  const summary = qualitySummary(settings);
  const presets = qualityPresets(settings);
  const locked = props.busy || props.disabled;
  const pending = settings.pendingBitrate;

  return (
    <View className="gap-2">
      <View className="flex-row items-center justify-between px-2">
        <AppText
          accessibilityRole="header"
          className={`text-xs font-t3-bold uppercase ${mutedTone}`}
        >
          Quality
        </AppText>
        {props.busy ? (
          <ActivityIndicator accessibilityLabel="Changing quality" size="small" />
        ) : null}
      </View>

      <RowPressable
        accessibilityRole="button"
        accessibilityLabel={
          summary === null ? "Auto" : `Auto. The Mac's quality now: ${summary.current}`
        }
        accessibilityHint="Keeps the quality chosen on the Mac"
        accessibilityState={{ selected: selection === "auto", disabled: locked }}
        disabled={locked}
        onPress={() => props.onChange(null)}
        className={
          selection === "auto"
            ? `flex-row items-center gap-3 rounded-2xl border-2 ${selectedBorder} ${cardTone} px-4 py-3`
            : `flex-row items-center gap-3 rounded-2xl ${cardTone} px-4 py-3`
        }
      >
        <View className="min-w-0 flex-1">
          <AppText className={`text-base font-t3-medium ${titleTone}`}>Auto</AppText>
          <AppText className={`text-xs ${mutedTone}`}>
            {summary === null ? "Follows the Mac" : `Follows the Mac: ${summary.current}`}
          </AppText>
        </View>
        {selection === "auto" ? (
          <SymbolView name="checkmark" size={18} tintColorClassName={checkTone} />
        ) : null}
      </RowPressable>

      {presets.map((bitrate) => {
        const selected = selection === bitrate;
        const waiting = pending === bitrate;
        return (
          <RowPressable
            key={bitrate}
            accessibilityRole="button"
            accessibilityLabel={`${qualityName(bitrate)}, ${bitrate / 1_000_000} Mbps`}
            accessibilityHint="Sets the quality on the Mac for every device"
            accessibilityState={{ selected, disabled: locked }}
            disabled={locked}
            onPress={() => props.onChange(bitrate)}
            className={
              selected
                ? `flex-row items-center gap-3 rounded-2xl border-2 ${selectedBorder} ${cardTone} px-4 py-3`
                : `flex-row items-center gap-3 rounded-2xl ${cardTone} px-4 py-3`
            }
          >
            <AppText className={`min-w-0 flex-1 text-base ${titleTone}`}>
              {qualityName(bitrate)}
            </AppText>
            {waiting ? (
              <ActivityIndicator accessibilityLabel="Waiting for the Mac" size="small" />
            ) : (
              <AppText className={`text-xs ${mutedTone}`}>
                {bitrate / 1_000_000} Mbps
              </AppText>
            )}
            {selected ? (
              <SymbolView name="checkmark" size={18} tintColorClassName={checkTone} />
            ) : null}
          </RowPressable>
        );
      })}

      {summary?.away ? (
        <AppText className={`px-2 text-xs ${mutedTone}`}>{summary.away}</AppText>
      ) : null}
      {summary?.running ? (
        <AppText className={`px-2 text-xs ${mutedTone}`}>
          {`Running: ${summary.running}`}
        </AppText>
      ) : null}
      <AppText className={`px-2 text-xs ${mutedTone}`}>
        Sets the quality on the Mac for every device. The stream restarts for a moment.
      </AppText>
      {props.note !== null ? (
        <AppText accessibilityLiveRegion="polite" className={`px-2 text-xs ${noteTone}`}>
          {props.note}
        </AppText>
      ) : null}
    </View>
  );
}
