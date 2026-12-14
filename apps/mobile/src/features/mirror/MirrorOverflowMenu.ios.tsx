/**
 * The iOS variant of the anchored `⋯` overflow menu (Neon rail spec §5.2).
 *
 * There is no native SwiftUI `Menu` surface in this app: the iOS mirror
 * chrome is React Native (the `ios/` modules own the picture, keyboard,
 * orientation and presentation views, but no menu), so this file is the iOS
 * presentation of the same RN menu component, resolved automatically by the
 * Metro `.ios` platform extension — `MirrorStage` keeps importing
 * `./MirrorOverflowMenu` untouched. Android keeps `MirrorOverflowMenu.tsx`.
 *
 * The tree (spec §5.2) in order: Display, Quality (Resolution + Frame rate),
 * Scaling, Input, Keys, Spaces, Split at fold, Help. Every row carries its
 * current value as a trailing subtitle, submenus replace the panel in place
 * with a back header, direct toggles show the native checkmark, and there
 * are no orphan rows (Scaling offers only Fit/Fill; the zoom reset lives on
 * the zoom switch) and none of the removed view-only items (no control
 * labels, no clipboard row). Display drills into its own submenu — the
 * current display row opens the full Display card — so Back always returns
 * to the overflow root; Keys dismisses the menu because the strip it toggles
 * lives at the bottom edge. A row exists only when its page has something to
 * show, and a panel with no positive area never mounts (the card
 * reachability rule); the page scrolls inside the available height so every
 * row stays reachable.
 *
 * The props API is identical to the shared variant.
 */

import { useGT } from "gt-react-native";
import { useState, type ReactNode } from "react";
import { ScrollView, View } from "react-native";

import type { HostSettings, MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
import { qualitySummary } from "./mirrorQuality.ts";

export type MirrorMenuPage = "root" | "display" | "quality" | "scaling" | "input" | "spaces";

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
    display: gt`Display`,
    quality: gt`Quality`,
    scaling: gt`Scaling`,
    input: gt`Input`,
    spaces: gt`Spaces`,
  };
  const frameRates = ["auto", 30, 60, 120] as const;
  // A row exists only when its submenu has something to show: no entry point
  // leads to an empty page.
  const qualitySection = props.quality?.settings?.supported === true;
  const frameRatesShown = props.frameRate != null;
  const qualityValue =
    (props.quality?.settings ? qualitySummary(props.quality.settings)?.current : null) ??
    (props.frameRate
      ? props.frameRate.value === "auto"
        ? gt`Auto`
        : `${props.frameRate.value} fps`
      : gt`Auto`);
  const showQuality = qualitySection || frameRatesShown;
  const spacesRow = props.spaces?.row ?? null;

  // A panel with no positive area never mounts: the card reachability rule —
  // a zero-height menu would draw an unreachable box with a menu role.
  if (props.rect.width <= 0 || props.rect.height <= 0) return null;

  return (
    <MirrorMenuPanel
      rect={props.rect}
      title={titles[page]}
      onBack={page === "root" ? undefined : () => setPage("root")}
    >
      <ScrollView style={{ maxHeight: props.rect.height }}>
      {page === "root" ? (
        <>
          <MirrorMenuRow
            icon="desktopcomputer"
            title={gt`Display`}
            value={props.display.name}
            chevron
            onPress={() => setPage("display")}
          />
          {showQuality ? (
            <MirrorMenuRow
              icon="slider.horizontal.3"
              title={gt`Quality`}
              value={qualityValue}
              chevron
              onPress={() => setPage("quality")}
            />
          ) : null}
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Scaling`}
            value={props.scaling.mode === "fill" ? gt`Fill` : props.scaling.fitLabel}
            chevron
            onPress={() => setPage("scaling")}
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

      {page === "display" ? (
        <MirrorMenuRow
          icon="desktopcomputer"
          title={props.display.name}
          chevron
          onPress={() => {
            props.onClose();
            props.display.onOpen();
          }}
        />
      ) : null}

      {page === "quality" ? (
        <View className="px-1 py-2">
          {qualitySection ? (
            <View className="gap-1">
              <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                {gt`Resolution`}
              </AppText>
              <MirrorQualitySection
                settings={props.quality?.settings ?? null}
                busy={props.quality?.busy ?? false}
                disabled={props.quality?.disabled ?? false}
                note={props.quality?.note ?? null}
                onChange={(bitrate) => props.quality?.onChange(bitrate)}
              />
            </View>
          ) : null}
          {frameRatesShown ? (
            <View className="mt-2 gap-1">
              <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                {gt`Frame rate`}
              </AppText>
              {frameRates.map((value) => (
                <MirrorMenuRow
                  key={value}
                  icon="slider.horizontal.3"
                  title={value === "auto" ? gt`Auto` : `${value} fps`}
                  checked={props.frameRate?.value === value}
                  disabled={props.frameRate?.disabled}
                  onPress={() => props.frameRate?.onChange(value)}
                />
              ))}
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
            onPress={() => props.scaling.onSelect("fit")}
          />
          <MirrorMenuRow
            icon="arrow.up.left.and.arrow.down.right"
            title={gt`Fill screen`}
            checked={props.scaling.mode === "fill"}
            disabled={!props.scaling.enabled || props.scaling.fillDisabled}
            onPress={() => props.scaling.onSelect("fill")}
          />
        </>
      ) : null}

      {page === "input" ? (
        <>
          {props.input ? (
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
        </>
      ) : null}

      {page === "spaces" && spacesRow !== null ? (
        <View className="px-3 py-2">{spacesRow}</View>
      ) : null}
      </ScrollView>
    </MirrorMenuPanel>
  );
}
