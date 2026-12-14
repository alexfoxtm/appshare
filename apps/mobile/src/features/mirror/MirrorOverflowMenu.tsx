/**
 * The anchored `⋯` overflow menu from the Neon rail spec §5.2: one drill-down
 * panel (never a centered modal) whose root rows carry their current value, a
 * checkmark for direct toggles and a chevron for submenus. Submenus replace the
 * panel in place; the back header pops one level, and Android's hardware Back
 * pops one level before it closes the dropdown.
 *
 * Android draws it as the M3 Expressive menu surface, iOS as the same dark
 * native-style platter: the platform difference is the row styling, not a
 * second copy of the tree.
 */

import { useGT } from "gt-react-native";
import { useEffect, useState, type ReactNode } from "react";
import { BackHandler, View } from "react-native";

import type {
  HostSettings,
  MirrorInputMode,
  QualityField,
} from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { qualitySummary } from "./mirrorQuality.ts";

export type MirrorMenuPage = "root" | "input" | "scaling" | "quality" | "spaces";

export function MirrorOverflowMenu(props: {
  readonly rect: MirrorRect;
  readonly onClose: () => void;
  readonly display: { readonly name: string; readonly onOpen: () => void };
  readonly input?: {
    readonly mode: MirrorInputMode;
    readonly enabled: boolean;
    readonly onChange: (mode: MirrorInputMode) => void;
  };
  readonly scaling: {
    readonly mode: "fit" | "fill";
    readonly fitLabel: string;
    readonly fillDisabled: boolean;
    readonly enabled: boolean;
    readonly onSelect: (mode: "fit" | "fill") => void;
    readonly onReset?: (() => void) | undefined;
  };
  readonly quality?: {
    readonly settings: HostSettings | null;
    readonly busy: boolean;
    readonly disabled: boolean;
    readonly note: string | null;
    readonly onChange: (bitrate: number | null) => void;
    /** Per-field host rows (frame rate, resolution), as in the Display card. */
    readonly fields?: boolean;
    readonly changeField?: (field: QualityField, value: number | null) => void;
    readonly remembered?: MirrorQualityMemory;
  } | null;
  readonly frameRate?: {
    readonly value: "auto" | 30 | 60 | 120;
    readonly disabled: boolean;
    readonly onChange: (value: "auto" | 30 | 60 | 120) => void;
  } | null;
  readonly keys?: {
    readonly open: boolean;
    readonly available: boolean;
    readonly onToggle: () => void;
  } | null;
  readonly spaces?: { readonly value: string; readonly row: ReactNode } | null;
  readonly split?: { readonly value: boolean; readonly onChange: (value: boolean) => void } | null;
  readonly help?: (() => void) | null;
}) {
  const gt = useGT();
  const [page, setPage] = useState<MirrorMenuPage>("root");
  const titles: Record<MirrorMenuPage, string> = {
    root: "",
    input: gt`Input`,
    scaling: gt`Scaling`,
    quality: gt`Quality`,
    spaces: gt`Spaces`,
  };
  const frameRates = ["auto", 30, 60, 120] as const;
  const frameRateName = (value: (typeof frameRates)[number]) =>
    value === "auto" ? gt`Auto` : `${value} fps`;

  // Android hardware Back pops one submenu level before closing the dropdown.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- subscribes to BackHandler while the menu is open
  useEffect(() => {
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      if (page !== "root") {
        setPage("root");
        return true;
      }
      props.onClose();
      return true;
    });
    return () => subscription.remove();
  }, [page, props.onClose]);

  // A row exists only when its submenu has something to show: no entry point
  // leads to an empty page.
  const qualitySection = props.quality?.settings?.supported === true;
  const frameRatesShown = props.frameRate != null;
  const qualityValue =
    (props.quality?.settings ? qualitySummary(props.quality.settings)?.current : null) ??
    (props.frameRate ? frameRateName(props.frameRate.value) : gt`Auto`);
  const spacesRow = props.spaces?.row ?? null;

  return (
    <MirrorMenuPanel
      rect={props.rect}
      title={titles[page]}
      onBack={page === "root" ? undefined : () => setPage("root")}
    >
      {page === "root" ? (
        <>
          <MirrorMenuRow
            icon="desktopcomputer"
            title={gt`Display`}
            value={props.display.name}
            chevron
            onPress={() => {
              props.onClose();
              props.display.onOpen();
            }}
          />
          {props.input ? (
            <MirrorMenuRow
              icon={{ ios: "hand.point.up.left", android: "touch_app" }}
              title={gt`Input`}
              value={props.input.mode === "touchpad" ? gt`Trackpad` : gt`Direct Touch`}
              chevron
              onPress={() => setPage("input")}
            />
          ) : null}
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Scaling`}
            value={props.scaling.mode === "fill" ? gt`Fill` : props.scaling.fitLabel}
            chevron
            onPress={() => setPage("scaling")}
          />
          {qualitySection || frameRatesShown ? (
            <MirrorMenuRow
              icon="slider.horizontal.3"
              title={gt`Quality`}
              value={qualityValue}
              chevron
              onPress={() => setPage("quality")}
            />
          ) : null}
          {props.keys ? (
            <MirrorMenuRow
              icon="keyboard"
              title={gt`Keys`}
              value={props.keys.open ? gt`On` : gt`Off`}
              checked={props.keys.open}
              disabled={!props.keys.available}
              // The strip it opens lives at the bottom edge: dismiss to see it.
              onPress={() => {
                props.keys?.onToggle();
                props.onClose();
              }}
            />
          ) : null}
          {props.spaces && spacesRow !== null ? (
            <MirrorMenuRow
              icon="square.grid.2x2"
              title={gt`Spaces`}
              value={props.spaces.value}
              chevron
              onPress={() => setPage("spaces")}
            />
          ) : null}
          {props.split ? (
            <MirrorMenuRow
              icon="square.split.2x1"
              title={gt`Split at fold`}
              value={props.split.value ? gt`On` : gt`Off`}
              checked={props.split.value}
              onPress={() => props.split?.onChange(!props.split.value)}
            />
          ) : null}
          {props.help ? (
            <MirrorMenuRow
              icon="questionmark.bubble"
              title={gt`Gestures & help`}
              chevron
              onPress={() => {
                props.onClose();
                props.help?.();
              }}
            />
          ) : null}
        </>
      ) : null}

      {page === "input" && props.input ? (
        <>
          <MirrorMenuRow
            icon={{ ios: "hand.point.up.left", android: "touch_app" }}
            title={gt`Direct Touch`}
            checked={props.input.mode === "directTouch"}
            disabled={!props.input.enabled}
            onPress={() => props.input?.onChange("directTouch")}
          />
          <MirrorMenuRow
            icon={{ ios: "computermouse", android: "mouse" }}
            title={gt`Trackpad`}
            checked={props.input.mode === "touchpad"}
            disabled={!props.input.enabled}
            onPress={() => props.input?.onChange("touchpad")}
          />
        </>
      ) : null}

      {page === "scaling" ? (
        <>
          <MirrorMenuRow
            icon="arrow.down.right.and.arrow.up.left"
            title={props.scaling.fitLabel}
            checked={props.scaling.mode === "fit"}
            disabled={!props.scaling.enabled}
            onPress={() => props.scaling.onSelect("fit")}
          />
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Fill screen`}
            checked={props.scaling.mode === "fill"}
            disabled={!props.scaling.enabled || props.scaling.fillDisabled}
            onPress={() => props.scaling.onSelect("fill")}
          />
          {props.scaling.onReset ? (
            <MirrorMenuRow icon="minus" title={gt`Reset zoom`} onPress={props.scaling.onReset} />
          ) : null}
        </>
      ) : null}

      {page === "quality" ? (
        <View className="gap-3 px-1 py-2">
          {qualitySection ? (
            <MirrorQualitySection
              settings={props.quality?.settings ?? null}
              busy={props.quality?.busy ?? false}
              disabled={props.quality?.disabled ?? false}
              note={props.quality?.note ?? null}
              onChange={(bitrate) => props.quality?.onChange(bitrate)}
              fields={props.quality?.fields}
              onChangeField={
                props.quality?.changeField
                  ? (field, value) => void props.quality?.changeField?.(field, value)
                  : undefined
              }
              remembered={props.quality?.remembered}
            />
          ) : null}
          {frameRatesShown ? (
            <View className="gap-1">
              <AppText
                accessibilityRole="header"
                className="px-3 text-xs font-t3-bold uppercase text-foreground-muted"
              >
                {gt`Frame rate`}
              </AppText>
              {frameRates.map((value) => (
                <MirrorMenuRow
                  key={value}
                  icon="timer"
                  title={frameRateName(value)}
                  checked={props.frameRate?.value === value}
                  disabled={props.frameRate?.disabled}
                  onPress={() => props.frameRate?.onChange(value)}
                />
              ))}
              {props.frameRate?.disabled ? (
                <AppText className="px-3 text-xs text-foreground-muted">
                  {gt`Screen shares only.`}
                </AppText>
              ) : null}
            </View>
          ) : null}
        </View>
      ) : null}

      {page === "spaces" && spacesRow !== null ? (
        <View className="px-3 py-2">{spacesRow}</View>
      ) : null}
    </MirrorMenuPanel>
  );
}
