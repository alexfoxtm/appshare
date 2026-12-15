/**
 * The Display card's Quality section: Auto and the supported presets, the
 * Mac's current quality and what runs, then one row each for the frame rate
 * limit and the resolution. It sends one field per press (kind 17) and never
 * touches the picture's size, the display or the connection.
 */

import { useGT, useMessages } from "gt-react-native";
import { ActivityIndicator, View } from "react-native";

import type { HostSettings, QualityField } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import {
  captureScaleName,
  maxFPSName,
  mbps,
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
  readonly trailing?: string;
  readonly onPress?: () => void;
}) {
  const gt = useGT();
  return (
    <RowPressable
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityHint={props.hint}
      accessibilityState={{ selected: props.selected, disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={
        props.selected
          ? "flex-row items-center gap-3 rounded-2xl border-2 border-primary bg-secondary px-4 py-3"
          : "flex-row items-center gap-3 rounded-2xl bg-secondary px-4 py-3"
      }
    >
      <View className="min-w-0 flex-1">
        <AppText className="text-base font-t3-medium text-secondary-foreground">
          {props.label}
        </AppText>
        <AppText className="text-xs text-foreground-muted">{props.subtitle}</AppText>
      </View>
      {props.waiting ? (
        <ActivityIndicator accessibilityLabel={gt`Waiting for the Mac`} size="small" />
      ) : props.trailing !== undefined ? (
        <AppText className="text-xs text-foreground-muted">{props.trailing}</AppText>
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
  const gt = useGT();
  const resolve = useMessages();
  const settings = props.settings;
  if (settings === null || !settings.supported) return null;
  const selection: QualitySelection = qualitySelection(settings);
  const summary = qualitySummary(settings, resolve);
  const presets = qualityPresets(settings);
  const locked = props.busy || props.disabled;
  const pending = settings.pendingBitrate;
  const fields = props.fields === true && props.onChangeField !== undefined;

  const fieldRows = (field: "maxFPS" | "captureScale") => {
    const onChangeField = props.onChangeField;
    if (!fields || onChangeField === undefined) return null;
    const current = qualityFieldValue(settings, field);
    const choices = qualityFieldChoices(settings, field);
    const selected = qualityFieldSelection(settings, field, props.remembered?.[field]);
    const waiting = qualityFieldPending(settings, field);
    const valueName = (value: number) =>
      field === "maxFPS" ? maxFPSName(value) : captureScaleName(value, resolve);
    // Complete messages per field: a translated title is never lowercased
    // into another sentence.
    const title = field === "maxFPS" ? gt`Frame rate` : gt`Resolution`;
    const autoLabel = field === "maxFPS" ? gt`Auto frame rate` : gt`Auto resolution`;
    const autoHint =
      field === "maxFPS"
        ? gt`Keeps the frame rate chosen on the Mac`
        : gt`Keeps the resolution chosen on the Mac`;
    const setHint =
      field === "maxFPS"
        ? gt`Sets the frame rate on the Mac for every device`
        : gt`Sets the resolution on the Mac for every device`;
    const currentName = current === null ? null : valueName(current);
    const currentReason = qualityFieldCurrentReason(settings, field, resolve);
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
            currentName === null ? autoLabel : gt`Auto. The Mac's now: ${{ value: currentName }}`
          }
          subtitle={
            currentName === null
              ? gt`Follows the Mac`
              : gt`Follows the Mac: ${{ value: currentName }}`
          }
          hint={autoHint}
          selected={selected === "auto"}
          disabled={locked}
          onPress={() => onChangeField(field, null)}
        />
        {choices.map((value) => (
          <QualityRow
            key={value}
            label={valueName(value)}
            subtitle={value === current ? gt`The Mac's now` : gt`Sets it for every device`}
            hint={setHint}
            selected={selected === value}
            disabled={locked}
            waiting={waiting === value}
            onPress={() => onChangeField(field, value)}
          />
        ))}
        {currentName !== null && currentReason !== null ? (
          <QualityRow
            label={gt`${{ value: currentName }}, not offered`}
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
          {gt`Quality`}
        </AppText>
        {props.busy ? (
          <ActivityIndicator accessibilityLabel={gt`Changing quality`} size="small" />
        ) : null}
      </View>

      <QualityRow
        label={
          summary === null
            ? gt`Auto`
            : gt`Auto. The Mac's quality now: ${{ quality: summary.current }}`
        }
        subtitle={
          summary === null
            ? gt`Follows the Mac`
            : gt`Follows the Mac: ${{ value: summary.current }}`
        }
        hint={gt`Keeps the quality chosen on the Mac`}
        selected={selection === "auto"}
        disabled={locked}
        onPress={() => props.onChange(null)}
      />

      {presets.map((bitrate) => (
        <QualityRow
          key={bitrate}
          label={gt`${{ name: qualityName(bitrate, resolve) }}, ${{ rate: mbps(bitrate) }} Mbps`}
          subtitle={gt`${{ rate: mbps(bitrate) }} Mbps`}
          hint={gt`Sets the quality on the Mac for every device`}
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
          {gt`Running: ${{ running: summary.running }}`}
        </AppText>
      ) : null}
      <AppText className="px-2 text-xs text-foreground-muted">
        {gt`Sets the quality on the Mac for every device. The stream restarts for a moment.`}
      </AppText>
      {props.note !== null ? (
        <AppText accessibilityLiveRegion="polite" className="px-2 text-xs text-danger">
          {props.note}
        </AppText>
      ) : null}
    </View>
  );
}
