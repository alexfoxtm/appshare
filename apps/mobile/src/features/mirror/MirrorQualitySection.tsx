/**
 * The Quality section, shared by the Display card and the overflow menu's
 * Quality submenu: Auto and the supported presets, the Mac's current quality
 * and what runs, then one row each for the frame rate limit and the
 * resolution. It sends one field per press (kind 17) and never touches the
 * picture's size, the display or the connection.
 */

import { ActivityIndicator, View } from "react-native";

import type { HostSettings, QualityField } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import {
  captureScaleName,
  maxFPSName,
  qualityFieldChoices,
  qualityFieldCurrentReason,
  qualityFieldPending,
  qualityFieldSelection,
  qualityFieldValue,
  qualityName,
  qualityPresets,
  qualitySelection,
  qualitySummary,
  type QualitySelection,
} from "./mirrorQuality.ts";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";

function QualityRow(props: {
  readonly label: string;
  readonly subtitle: string;
  readonly hint?: string;
  readonly selected: boolean;
  readonly disabled: boolean;
  readonly waiting?: boolean;
  readonly onPress?: () => void;
}) {
  return (
    <RowPressable
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityHint={props.hint}
      accessibilityState={{
        selected: props.selected,
        disabled: props.disabled,
        ...(props.waiting === true ? { busy: true } : {}),
      }}
      disabled={props.disabled}
      onPress={props.onPress}
      // The border is always there so a selected row never shifts its neighbours.
      className={
        props.selected
          ? "flex-row items-center gap-3 rounded-2xl border-2 border-primary bg-secondary px-4 py-3"
          : "flex-row items-center gap-3 rounded-2xl border-2 border-transparent bg-secondary px-4 py-3"
      }
    >
      <View className="min-w-0 flex-1">
        <AppText className="text-base font-t3-medium text-secondary-foreground">
          {props.label}
        </AppText>
        <AppText className="text-xs text-foreground-muted">{props.subtitle}</AppText>
      </View>
      {props.waiting ? (
        <ActivityIndicator accessibilityLabel="Waiting for the Mac" size="small" />
      ) : null}
      {props.selected ? (
        <SymbolView name="checkmark" size={18} tintColorClassName="accent-primary" />
      ) : null}
    </RowPressable>
  );
}

export function MirrorQualitySection(props: {
  /** The Mac's settings, or null before it sends any (then no section). */
  readonly settings: HostSettings | null;
  readonly busy: boolean;
  readonly disabled: boolean;
  /** A refusal or failure line; null while all is well. */
  readonly note: string | null;
  /** A preset, or null for Auto. */
  readonly onChange: (bitrate: number | null) => void;
  /** Whether this build can change one field at a time (frame rate, resolution). */
  readonly fields?: boolean;
  /** One row's change; null returns that field to Auto. */
  readonly onChangeField?: (field: QualityField, value: number | null) => void;
  /** This device's remembered pick per row, shown until the Mac pins one. */
  readonly remembered?: MirrorQualityMemory;
}) {
  const settings = props.settings;
  if (settings === null || !settings.supported) return null;
  const selection: QualitySelection = qualitySelection(settings);
  const summary = qualitySummary(settings);
  const presets = qualityPresets(settings);
  const pending = settings.pendingBitrate;
  // Native allows one settings change at a time. A pending readback locks the
  // whole section even after a reconnect cleared the JS busy flag.
  const waitingAny =
    pending !== null || settings.pendingMaxFPS !== null || settings.pendingCaptureScale !== null;
  const locked = props.busy || props.disabled || waitingAny;
  const fields = props.fields === true && props.onChangeField !== undefined;

  const fieldRows = (field: "maxFPS" | "captureScale") => {
    const onChangeField = props.onChangeField;
    if (!fields || onChangeField === undefined) return null;
    const current = qualityFieldValue(settings, field);
    const choices = qualityFieldChoices(settings, field);
    const offered = qualityFieldSelection(settings, field, props.remembered?.[field]);
    // A pin the Mac no longer advertises has no row; Auto is then the honest
    // selection, and the running value keeps its own disabled row below.
    const selected = offered !== "auto" && !choices.includes(offered) ? "auto" : offered;
    const waiting = qualityFieldPending(settings, field);
    const name = field === "maxFPS" ? maxFPSName : captureScaleName;
    const title = field === "maxFPS" ? "Frame rate" : "Resolution";
    const currentName = current === null ? null : name(current);
    const currentReason = qualityFieldCurrentReason(settings, field);
    return (
      <View className="gap-2">
        <AppText
          accessibilityRole="header"
          className="px-2 text-xs font-t3-bold uppercase text-foreground-muted"
        >
          {title}
        </AppText>
        <QualityRow
          label={
            currentName === null
              ? `Auto ${title.toLowerCase()}`
              : `Auto. The Mac's now: ${currentName}`
          }
          subtitle={currentName === null ? "Follows the Mac" : `Follows the Mac: ${currentName}`}
          hint={`Keeps the ${title.toLowerCase()} chosen on the Mac`}
          selected={selected === "auto"}
          disabled={locked}
          onPress={() => onChangeField(field, null)}
        />
        {choices.map((value) => (
          <QualityRow
            key={value}
            label={name(value)}
            subtitle={value === current ? "The Mac's now" : "Sets it for every device"}
            hint={`Sets the ${title.toLowerCase()} on the Mac for every device`}
            selected={selected === value}
            disabled={locked}
            waiting={waiting === value}
            onPress={() => onChangeField(field, value)}
          />
        ))}
        {currentName !== null && currentReason !== null ? (
          <QualityRow
            label={`${currentName}, not offered`}
            subtitle={currentReason}
            selected={false}
            disabled
          />
        ) : null}
      </View>
    );
  };

  return (
    <View className="gap-2">
      <View className="flex-row items-center justify-between px-2">
        <AppText
          accessibilityRole="header"
          className="text-xs font-t3-bold uppercase text-foreground-muted"
        >
          Quality
        </AppText>
        {props.busy ? (
          <ActivityIndicator accessibilityLabel="Changing quality" size="small" />
        ) : null}
      </View>

      <QualityRow
        label={summary === null ? "Auto" : `Auto. The Mac's quality now: ${summary.current}`}
        subtitle={summary === null ? "Follows the Mac" : `Follows the Mac: ${summary.current}`}
        hint="Keeps the quality chosen on the Mac"
        selected={selection === "auto"}
        disabled={locked}
        onPress={() => props.onChange(null)}
      />

      {presets.map((bitrate) => (
        <QualityRow
          key={bitrate}
          label={`${qualityName(bitrate)}, ${bitrate / 1_000_000} Mbps`}
          subtitle={`${bitrate / 1_000_000} Mbps`}
          hint="Sets the quality on the Mac for every device"
          selected={selection === bitrate}
          disabled={locked}
          waiting={pending === bitrate}
          onPress={() => props.onChange(bitrate)}
        />
      ))}

      {fieldRows("maxFPS")}
      {fieldRows("captureScale")}

      {summary?.away ? (
        <AppText className="px-2 text-xs text-foreground-muted">{summary.away}</AppText>
      ) : null}
      {summary?.running ? (
        <AppText className="px-2 text-xs text-foreground-muted">
          {`Running: ${summary.running}`}
        </AppText>
      ) : null}
      {props.note !== null ? (
        <AppText accessibilityLiveRegion="polite" className="px-2 text-xs text-danger">
          {props.note}
        </AppText>
      ) : null}
      <AppText className="px-2 text-xs text-foreground-muted">
        Sets the quality on the Mac for every device. The stream restarts for a moment.
      </AppText>
    </View>
  );
}
