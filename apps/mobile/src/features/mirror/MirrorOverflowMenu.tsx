/**
 * The anchored `⋯` menu (Neon spec §5.2): Input and Frame rate switch in place
 * on the root, toggles carry a checkmark, and Scaling, Quality and Spaces
 * drill down in place; Android's hardware Back pops one level before closing.
 */

import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";

import type {
  HostSettings,
  MirrorInputMode,
  QualityField,
  Sources,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorMenuChoiceRow, MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
import { MirrorWindowList } from "./MirrorWindowList";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { qualitySummary } from "./mirrorQuality.ts";

export type MirrorMenuPage = "root" | "scaling" | "quality" | "spaces" | "windows";

/** The window list's inputs, kept off the root menu until a page opens it. */
export type MirrorMenuWindow = {
  readonly sources: Sources;
  readonly currentLabel: string | null;
  readonly liveOffer?: WindowOffer;
  readonly disabled: boolean;
  readonly canRequest: boolean;
  readonly windowEpoch: number;
  readonly getWindowEpoch: () => number;
  readonly isLive: () => boolean;
  readonly onRequest: () => void;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (opts: { offerId: string; choiceId: string }) => void;
  readonly requestChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
};

export function MirrorOverflowMenu(props: {
  readonly rect: MirrorRect;
  /** The open submenu page; the stage owns it so hardware Back can pop it. */
  readonly page: MirrorMenuPage;
  readonly onPage: (page: MirrorMenuPage) => void;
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
  /** The window list; a root row exists only when this is present. */
  readonly window?: MirrorMenuWindow | null;
}) {
  const gt = useGT();
  const setPage = props.onPage;
  const page = props.page;
  const titles: Record<MirrorMenuPage, string> = {
    root: "",
    scaling: gt`Scaling`,
    quality: gt`Quality`,
    spaces: gt`Spaces`,
    windows: gt`Window`,
  };
  const frameRates = ["auto", 30, 60, 120] as const;
  const frameRateName = (value: (typeof frameRates)[number]) =>
    value === "auto" ? gt`Auto` : `${value} fps`;

  // Android hardware Back is owned by the stage, which pops one submenu level
  // before closing the anchored surface.

  // A row exists only when its submenu has something to show: no entry point
  // leads to an empty page.
  const qualitySection = props.quality?.settings?.supported === true;
  const qualityValue = props.quality?.settings
    ? qualitySummary(props.quality.settings)?.current
    : undefined;
  const spacesRow = props.spaces?.row ?? null;
  // A Scaling pick is the menu's whole errand: apply it and close, so a
  // submenu never outlives the picture or the error it was opened over.
  const pickScaling = (mode: "fit" | "fill") => {
    props.scaling.onSelect(mode);
    props.onClose();
  };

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
          {props.window ? (
            <MirrorMenuRow
              icon="macwindow"
              title={gt`Window`}
              {...(props.window.currentLabel !== null ? { value: props.window.currentLabel } : {})}
              submenu
              chevron
              onPress={() => setPage("windows")}
            />
          ) : null}
          {props.input ? (
            <MirrorMenuChoiceRow
              icon={{ ios: "hand.point.up.left", android: "touch_app" }}
              title={gt`Input`}
              choices={[
                { value: "directTouch", label: gt`Direct Touch` },
                { value: "touchpad", label: gt`Trackpad` },
              ]}
              selected={props.input.mode}
              disabled={!props.input.enabled}
              onSelect={(mode) => props.input?.onChange(mode)}
            />
          ) : null}
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Scaling`}
            value={props.scaling.mode === "fill" ? gt`Fill` : props.scaling.fitLabel}
            submenu
            chevron
            onPress={() => setPage("scaling")}
          />
          {props.frameRate ? (
            <MirrorMenuChoiceRow
              icon="timer"
              title={gt`Frame rate`}
              choices={frameRates.map((value) => ({ value, label: frameRateName(value) }))}
              selected={props.frameRate.value}
              disabled={props.frameRate.disabled}
              note={props.frameRate.disabled ? gt`Screen shares only.` : null}
              onSelect={(value) => props.frameRate?.onChange(value)}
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
              submenu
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

      {page === "scaling" ? (
        <>
          <MirrorMenuRow
            icon="arrow.down.right.and.arrow.up.left"
            title={props.scaling.fitLabel}
            checked={props.scaling.mode === "fit"}
            disabled={!props.scaling.enabled}
            onPress={() => pickScaling("fit")}
          />
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Fill screen`}
            checked={props.scaling.mode === "fill"}
            disabled={!props.scaling.enabled || props.scaling.fillDisabled}
            onPress={() => pickScaling("fill")}
          />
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
        </View>
      ) : null}

      {page === "spaces" && spacesRow !== null ? (
        <View className="px-3 py-2">{spacesRow}</View>
      ) : null}

      {page === "windows" && props.window ? (
        <MirrorWindowList
          sources={props.window.sources}
          currentWindowLabel={props.window.currentLabel}
          liveOffer={props.window.liveOffer}
          disabled={props.window.disabled}
          canRequestWindow={props.window.canRequest}
          windowEpoch={props.window.windowEpoch}
          getWindowEpoch={props.window.getWindowEpoch}
          isLive={props.window.isLive}
          onRequestWindow={props.window.onRequest}
          onShareWindowId={props.window.onShareWindowId}
          onShareWindowChoice={props.window.onShareWindowChoice}
          requestWindowChoices={props.window.requestChoices}
        />
      ) : null}
    </MirrorMenuPanel>
  );
}
