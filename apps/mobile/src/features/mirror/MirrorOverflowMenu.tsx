import { useGT, useMessages } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, View } from "react-native";

import type {
  HostSettings,
  MirrorAudio,
  MirrorAudioFeature,
  MirrorInputMode,
  QualityField,
} from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { ThemedSwitch } from "../../components/ui/ThemedSwitch";
import { useFormattingLocale } from "../../i18n/formattingLocale";
import {
  MIRROR_MAX_STREAM_LONG_EDGE_CHOICES,
  type MirrorMaxStreamLongEdge,
} from "../../lib/mirrorFrameRate";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { MirrorMenuChoiceRow, MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import type { CropEdge } from "./mirrorCropGeometry.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
import { qualitySummary } from "./mirrorQuality.ts";

export type MirrorMenuPage = "root" | "quality" | "spaces";

// The menu platter follows the Material palette on Android and stays the fixed
// dark surface on iOS, so its text roles move with it.
const android = Platform.OS === "android";
const MENU_NOTE = android ? "text-foreground-muted" : "text-white/60";
const MENU_SECTION = android ? "text-foreground-muted" : "text-[#BFC1C7]";
const MENU_SECTION_TINT = android ? "accent-foreground-muted" : "accent-[#BFC1C7]";
const MENU_TITLE = android ? "text-foreground" : "text-[#F5F5F5]";
const MENU_DIVIDER = android ? "border-border" : "border-white/10";

export function MirrorOverflowMenu(props: {
  readonly rect: MirrorRect;
  readonly fontScale?: number;
  /** The open submenu page; the stage owns it so hardware Back can pop it. */
  readonly page: MirrorMenuPage;
  readonly onPage: (page: MirrorMenuPage) => void;
  readonly onClose: () => void;
  /** The one dismissal path: the escape gesture pops a submenu, then closes. */
  readonly onEscape: () => void;
  readonly onOpenWindow?: (() => void) | null;
  readonly input?: {
    readonly mode: MirrorInputMode;
    readonly enabled: boolean;
    readonly onChange: (mode: MirrorInputMode) => void;
  };
  readonly scaling: {
    readonly mode: "fit" | "fill";
    /** The settled magnification, for the level shown beside the choices. */
    readonly scale: number;
    readonly fitLabel: string;
    readonly fillDisabled: boolean;
    readonly enabled: boolean;
    readonly onSelect: (mode: "fit" | "fill") => void;
    readonly onReset?: (() => void) | undefined;
    /** What a Fill crops and how to reach the rest, from the live viewport. */
    readonly crop?: {
      readonly scale: number;
      readonly edges: readonly CropEdge[];
      /** A one-finger drag pans here: iOS Direct Touch only. */
      readonly dragPans: boolean;
    } | null;
  };
  /** Match the Mac's display to this device, when the aspects are far apart. */
  readonly match?: { readonly onPress: () => void } | null;
  readonly quality?: {
    readonly settings: HostSettings | null;
    readonly busy: boolean;
    readonly disabled: boolean;
    readonly note: string | null;
    readonly onChange: (bitrate: number | null) => void;
    /** Per-field host rows for frame rate and capture scale. */
    readonly fields?: boolean;
    readonly changeField?: (field: QualityField, value: number | null) => void;
    readonly remembered?: MirrorQualityMemory;
  } | null;
  readonly gatherOnMatch?: {
    readonly value: boolean;
    readonly onChange: (enabled: boolean) => void;
  } | null;
  readonly resolution?:
    | {
        readonly value: MirrorMaxStreamLongEdge;
        readonly onChange: (value: MirrorMaxStreamLongEdge) => void;
      }
    | undefined;
  readonly frameRate?: {
    readonly value: "auto" | 30 | 60 | 120;
    readonly disabled: boolean;
    readonly onChange: (value: "auto" | 30 | 60 | 120) => void;
  } | null;
  readonly audio?: {
    readonly state: MirrorAudio;
    readonly onChange: (feature: MirrorAudioFeature, enabled: boolean) => void;
  };
  /** Opens the send-files run; absent where the build or the Mac cannot send. */
  readonly sendFiles?: { readonly onPress: () => void } | null;
  readonly keys?: {
    readonly open: boolean;
    readonly available: boolean;
    readonly onToggle: () => void;
  } | null;
  /** The native still over the picture; absent where the platform has none. */
  readonly selectText?: {
    readonly enabled: boolean;
    readonly onSelect: () => void;
  } | null;
  readonly spaces?: { readonly value: string; readonly row: ReactNode } | null;
  readonly split?: { readonly value: boolean; readonly onChange: (value: boolean) => void } | null;
  readonly help?: (() => void) | null;
  /** One Mac window is shared: input is fixed to Direct Touch. */
  readonly windowShare?: boolean;
}) {
  const gt = useGT();
  const resolve = useMessages();
  const locale = useFormattingLocale();
  const setPage = props.onPage;
  const page = props.page;
  const titles: Record<MirrorMenuPage, string> = {
    root: gt`More options`,
    quality: gt`Quality`,
    spaces: gt`Spaces`,
  };
  const choiceWidth = props.rect.width / Math.max(1, props.fontScale ?? 1);
  const frameRates = ["auto", 30, 60, 120] as const;
  const frameRateName = (value: (typeof frameRates)[number]) =>
    value === "auto" ? gt`Auto` : `${value} fps`;
  // The level lives here instead of over the picture: one decimal in the
  // locale's own digits and separator, and nothing to read at fit. In Fill it
  // says what is cropped, not a bare number, and keeps the exact factor: a
  // 1.25 cover reads 1.25, never a rounded 1.3.
  const scale = props.scaling.scale;
  const scaleText = new Intl.NumberFormat(locale, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 2,
  }).format(scale);
  const crop = props.scaling.crop ?? null;
  const cropEdges =
    crop === null
      ? ""
      : crop.edges.length === 1
        ? `${crop.edges[0]} edge`
        : `${crop.edges.slice(0, -1).join(", ")} and ${crop.edges[crop.edges.length - 1]} edges`;
  const cropText =
    crop === null
      ? ""
      : new Intl.NumberFormat(locale, {
          minimumFractionDigits: 1,
          maximumFractionDigits: 2,
        }).format(crop.scale);
  const cropNote =
    crop === null
      ? null
      : crop.dragPans
        ? gt`Cropped ${{ scale: cropText }}× · ${{ edges: cropEdges }} hidden. Drag to pan.`
        : gt`Cropped ${{ scale: cropText }}× · ${{ edges: cropEdges }} hidden.`;
  const zoomNote = !props.scaling.enabled
    ? gt`Unavailable`
    : props.scaling.mode === "fill" && cropNote
      ? cropNote
      : scale >= 1.05
        ? `${scaleText}×`
        : null;

  // Android hardware Back is owned by the stage, which pops one submenu level
  // before closing the anchored surface.

  // A row exists only when its submenu has something to show: no entry point
  // leads to an empty page.
  const qualitySection = props.quality?.settings?.supported === true;
  const qualityValue = props.quality?.settings
    ? qualitySummary(props.quality.settings, resolve)?.current
    : undefined;
  const spacesRow = props.spaces?.row ?? null;
  // Only a live screen share supplies the device's viewport resolution.
  const screenShare = props.resolution !== undefined;
  // The device frame-rate cap belongs to screen shares. A window share keeps
  // the Mac's own frame-rate field on the Quality page instead.
  const frameRate = props.frameRate?.disabled === true ? null : (props.frameRate ?? null);

  return (
    <MirrorMenuPanel
      rect={props.rect}
      title={titles[page]}
      onBack={page === "root" ? undefined : () => setPage("root")}
      onClose={props.onClose}
      onEscape={props.onEscape}
    >
      {page === "root" ? (
        <>
          {props.onOpenWindow ? (
            <MirrorMenuRow
              icon="macwindow"
              title={gt`Window`}
              chevron
              onPress={() => {
                props.onClose();
                props.onOpenWindow?.();
              }}
            />
          ) : null}
          {props.windowShare ? (
            <AppText className={`px-4 pb-1 text-xs ${MENU_NOTE}`}>
              {gt`Window shares use Direct Touch.`}
            </AppText>
          ) : null}
          {props.spaces && spacesRow !== null ? (
            <MirrorMenuRow
              icon="square.grid.2x2"
              title={gt`Spaces`}
              value={props.spaces.value}
              submenu
              chevron
              onPress={() => setPage("spaces")}
            />
          ) : null}
          {/* A build with no key control draws no Keys row: a dead
              "Unavailable" row never leads the menu. */}
          {props.keys?.available ? (
            <MirrorMenuRow
              icon="keyboard"
              title={gt`Keys`}
              value={props.keys.open ? gt`On` : gt`Off`}
              checked={props.keys.open}
              // The strip it opens lives at the bottom edge: dismiss to see it.
              onPress={() => {
                props.keys?.onToggle();
                props.onClose();
              }}
            />
          ) : null}
          {props.selectText ? (
            <MirrorMenuRow
              icon="doc.text"
              title={gt`Select text`}
              disabled={!props.selectText.enabled}
              onPress={() => {
                // The still covers the picture: the menu goes first.
                props.onClose();
                props.selectText?.onSelect();
              }}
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
          {props.input ? (
            <MirrorMenuChoiceRow
              icon={{ ios: "hand.point.up.left", android: "touch_app" }}
              title={gt`Input`}
              columns={choiceWidth >= 252 ? 2 : 1}
              choices={[
                { value: "directTouch", label: gt`Direct Touch` },
                { value: "touchpad", label: gt`Trackpad` },
              ]}
              selected={props.input.mode}
              disabled={!props.input.enabled}
              note={!props.input.enabled ? gt`Unavailable` : null}
              onSelect={(mode) => props.input?.onChange(mode)}
            />
          ) : null}
          {props.audio
            ? (["sound", "mic"] as const).flatMap((feature) => {
                const audio = props.audio!;
                const status = audio.state[feature];
                // A row that cannot act is not drawn at all: no greyed dead end.
                if (status === "unavailable") return [];
                const active = status === "on" || status === "pending";
                return [
                  <MirrorMenuRow
                    key={feature}
                    icon={feature === "sound" ? "speaker.wave.2" : "mic"}
                    title={feature === "sound" ? gt`Mac audio` : gt`Use phone mic on the Mac`}
                    value={
                      status === "pending"
                        ? gt`Cancel request`
                        : status === "denied"
                          ? gt`Try again`
                          : active
                            ? gt`On`
                            : gt`Off`
                    }
                    checked={status === "on"}
                    onPress={() => audio.onChange(feature, !active)}
                  />,
                ];
              })
            : null}
          {props.sendFiles ? (
            <View className={`mt-1 border-t ${MENU_DIVIDER} pt-2`}>
              <AppText
                accessibilityRole="header"
                className={`px-4 pb-1 text-xs font-t3-bold uppercase ${MENU_SECTION}`}
              >
                {gt`Files`}
              </AppText>
              <MirrorMenuRow
                icon="square.and.arrow.up"
                title={gt`Send File to Mac…`}
                chevron
                filled
                onPress={props.sendFiles.onPress}
              />
              <AppText className={`px-4 pt-1.5 text-xs ${MENU_NOTE}`}>
                {gt`Sending files closes Mirror on this iPad.`}
              </AppText>
            </View>
          ) : null}
          {props.gatherOnMatch ? (
            <MenuSwitchRow
              icon="macwindow"
              title={gt`Gather windows on Match`}
              value={props.gatherOnMatch.value}
              onChange={props.gatherOnMatch.onChange}
            />
          ) : null}
          <MirrorMenuChoiceRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Scaling`}
            columns={choiceWidth >= 252 ? 2 : 1}
            choices={[
              { value: "fit", label: props.scaling.fitLabel },
              { value: "fill", label: gt`Fill screen`, disabled: props.scaling.fillDisabled },
            ]}
            selected={props.scaling.mode}
            disabled={!props.scaling.enabled}
            note={zoomNote}
            onSelect={props.scaling.onSelect}
          />
          {props.match ? (
            <MirrorMenuRow
              icon="iphone"
              title={gt`Use the whole screen`}
              value={gt`Match this device`}
              onPress={props.match.onPress}
            />
          ) : null}
          {props.scaling.onReset ? (
            <MirrorMenuRow
              icon="minus"
              title={gt`Reset zoom`}
              onPress={() => {
                props.scaling.onReset?.();
                props.onClose();
              }}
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
          {qualitySection ? (
            <MirrorMenuRow
              icon="slider.horizontal.3"
              title={gt`Quality`}
              value={qualityValue}
              submenu
              chevron
              onPress={() => setPage("quality")}
            />
          ) : null}
          {frameRate ? (
            <MirrorMenuChoiceRow
              icon="timer"
              title={gt`Frame rate`}
              columns={choiceWidth >= 320 ? 4 : choiceWidth >= 176 ? 2 : 1}
              choices={frameRates.map((value) => ({ value, label: frameRateName(value) }))}
              selected={frameRate.value}
              onSelect={(value) => frameRate.onChange(value)}
            />
          ) : null}
          {props.resolution ? (
            <MirrorMenuChoiceRow
              icon="desktopcomputer"
              title={gt`Resolution`}
              columns={choiceWidth >= 408 ? 5 : choiceWidth >= 252 ? 3 : choiceWidth >= 176 ? 2 : 1}
              choices={MIRROR_MAX_STREAM_LONG_EDGE_CHOICES.map((value) => ({
                value,
                label: value === 0 ? gt`Auto` : value === 3840 ? "4K" : `${(value * 9) / 16}p`,
              }))}
              selected={props.resolution.value}
              onSelect={props.resolution.onChange}
            />
          ) : null}
        </>
      ) : null}

      {page === "quality" ? (
        <View className="gap-3 px-1 py-2">
          {qualitySection && !props.resolution && !props.quality?.fields ? (
            <AppText
              className={`px-2 text-xs font-t3-bold uppercase ${MENU_SECTION}`}
            >{gt`Resolution`}</AppText>
          ) : null}
          {qualitySection ? (
            <MirrorQualitySection
              settings={props.quality?.settings ?? null}
              busy={props.quality?.busy ?? false}
              disabled={props.quality?.disabled ?? false}
              note={props.quality?.note ?? null}
              onChange={(bitrate) => props.quality?.onChange(bitrate)}
              fields={props.quality?.fields}
              screenShare={screenShare}
              frameRateField={screenShare || frameRate === null}
              onChangeField={
                props.quality?.changeField
                  ? (field, value) => void props.quality?.changeField?.(field, value)
                  : undefined
              }
              remembered={props.quality?.remembered}
            />
          ) : null}
        </View>
      ) : null}

      {page === "spaces" && spacesRow !== null ? (
        <View className="px-3 py-2">{spacesRow}</View>
      ) : null}
    </MirrorMenuPanel>
  );
}

/**
 * A menu row that sets one preference: the same row geometry as an action, but
 * the trailing control is the system switch. No highlight, no checkmark.
 */
function MenuSwitchRow(props: {
  readonly icon: AppSymbolName;
  readonly title: string;
  readonly value: boolean;
  readonly onChange: (value: boolean) => void;
}) {
  return (
    <View className="min-h-[48px] flex-row items-center gap-3 px-4 py-1">
      <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
        <SymbolView name={props.icon} size={16} tintColorClassName={MENU_SECTION_TINT} />
      </View>
      <AppText className={`shrink flex-1 text-[15px] font-t3-medium ${MENU_TITLE}`}>
        {props.title}
      </AppText>
      <ThemedSwitch
        accessibilityLabel={props.title}
        value={props.value}
        onValueChange={props.onChange}
      />
    </View>
  );
}
