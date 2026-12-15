/**
 * The iOS variant of the anchored `⋯` overflow menu (Neon spec §4).
 *
 * There is no native SwiftUI `Menu` surface in this app: the iOS mirror
 * chrome is React Native (the `ios/` modules own the picture, keyboard,
 * orientation and presentation views, but no menu), so this file is the iOS
 * presentation of the same RN menu component, resolved automatically by the
 * Metro `.ios` platform extension — `MirrorStage` keeps importing
 * `./MirrorOverflowMenu` untouched. Android keeps `MirrorOverflowMenu.tsx`.
 *
 * The tree (spec §4) in order: Display, Quality (Resolution), Frame rate,
 * Input, Scaling, Keys, Spaces, Split at fold, Help. Frame rate and Input
 * switch in place on the root; other rows carry their current value, submenus
 * replace the panel in place with a back header, toggles show the native
 * checkmark, and there
 * are no orphan rows (Scaling offers only Fit/Fill; the zoom reset lives on
 * the zoom switch) and none of the removed view-only items (no control
 * labels, no clipboard row).
 *
 * The props API is identical to the shared variant.
 */

import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";

import type {
  HostSettings,
  MirrorInputMode,
  Sources,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { MirrorMenuChoiceRow, MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
import { MirrorWindowList } from "./MirrorWindowList";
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
  /** The open submenu page; the stage owns it so a dismissal and hardware Back agree. */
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
  const page = props.page;
  const setPage = props.onPage;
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
  const qualitySettings = props.quality?.settings ?? null;
  const qualityValue = qualitySettings !== null ? qualitySummary(qualitySettings)?.current : null;
  const showQuality = qualitySettings !== null;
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
          {showQuality ? (
            <MirrorMenuRow
              icon="slider.horizontal.3"
              title={gt`Quality`}
              value={qualityValue ?? undefined}
              submenu
              chevron
              onPress={() => setPage("quality")}
            />
          ) : null}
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
          {props.keys ? (
            <MirrorMenuRow
              icon="keyboard"
              title={gt`Keys`}
              value={props.keys.open ? gt`On` : gt`Off`}
              checked={props.keys.open}
              disabled={!props.keys.available}
              onPress={props.keys.onToggle}
            />
          ) : null}
          {props.spaces ? (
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
              title={gt`Help`}
              chevron
              onPress={() => {
                props.onClose();
                props.help?.();
              }}
            />
          ) : null}
        </>
      ) : null}

      {page === "quality" ? (
        <View className="px-1 py-2">
          {props.quality?.settings ? (
            <View className="gap-1">
              <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                {gt`Resolution`}
              </AppText>
              <MirrorQualitySection
                settings={props.quality.settings}
                busy={props.quality.busy}
                disabled={props.quality.disabled}
                note={props.quality.note}
                onChange={props.quality.onChange}
              />
            </View>
          ) : null}
        </View>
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
        </>
      ) : null}

      {page === "spaces" ? <View className="px-3 py-2">{props.spaces?.row}</View> : null}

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
