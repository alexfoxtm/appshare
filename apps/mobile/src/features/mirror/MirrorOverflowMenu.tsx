/**
 * The anchored `⋯` overflow menu from the Neon rail spec §5.2: one drill-down
 * panel (never a centered modal) whose root rows carry their current value, a
 * checkmark for direct toggles and a chevron for submenus. Submenus replace the
 * panel in place; the back header pops one level.
 *
 * Android draws it as the M3 Expressive menu surface, iOS as the same dark
 * native-style platter: the platform difference is the row styling, not a
 * second copy of the tree. (A SwiftUI/UIMenu `.ios` variant lives in another
 * lane: this API stays the shared contract, and that variant takes precedence
 * on iOS once it lands — merge it after this one. Until then the drill-down
 * below ships on both platforms, and press feedback stays instant: the
 * 120 ms curve has no transition utility in this harness.)
 */

import { useGT } from "gt-react-native";
import { useState, type ReactNode } from "react";
import { View } from "react-native";

import type { HostSettings, MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MirrorQualitySection } from "./MirrorQualitySection";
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
            icon={"arrow.up.left.and.arrow.down.right"}
            title={gt`Scaling`}
            value={props.scaling.mode === "fill" ? gt`Fill` : props.scaling.fitLabel}
            chevron
            onPress={() => setPage("scaling")}
          />
          {(props.quality?.settings ?? props.frameRate?.value) ? (
            <MirrorMenuRow
              icon={"slider.horizontal.3"}
              title={gt`Quality`}
              value={
                (props.quality?.settings
                  ? qualitySummary(props.quality.settings)?.current
                  : undefined) ??
                (props.frameRate
                  ? props.frameRate.value === "auto"
                    ? gt`Auto`
                    : `${props.frameRate.value} fps`
                  : gt`Auto`)
              }
              chevron
              busy={props.quality?.busy === true}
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
              onPress={props.keys.onToggle}
            />
          ) : null}
          {props.spaces ? (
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
              icon={"square.split.2x1"}
              title={gt`Split at fold`}
              value={props.split.value ? gt`On` : gt`Off`}
              checked={props.split.value}
              onPress={() => props.split?.onChange(!props.split.value)}
            />
          ) : null}
          {props.help ? (
            <MirrorMenuRow
              icon={"questionmark.bubble"}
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

      {page === "scaling" ? (
        <>
          <MirrorMenuRow
            icon={"arrow.down.right.and.arrow.up.left"}
            title={props.scaling.fitLabel}
            checked={props.scaling.mode === "fit"}
            disabled={!props.scaling.enabled}
            onPress={() => props.scaling.onSelect("fit")}
          />
          <MirrorMenuRow
            icon={"arrow.up.left.and.arrow.down.right"}
            title={gt`Fill screen`}
            checked={props.scaling.mode === "fill"}
            disabled={!props.scaling.enabled || props.scaling.fillDisabled}
            onPress={() => props.scaling.onSelect("fill")}
          />
          {props.scaling.onReset ? (
            <MirrorMenuRow icon={"minus"} title={gt`Reset zoom`} onPress={props.scaling.onReset} />
          ) : null}
        </>
      ) : null}

      {page === "quality" ? (
        <View className="px-[4px] py-[8px]">
          {props.quality ? (
            <MirrorQualitySection
              settings={props.quality.settings}
              busy={props.quality.busy}
              disabled={props.quality.disabled}
              note={props.quality.note}
              onChange={props.quality.onChange}
              tone="dark"
            />
          ) : null}
          {props.frameRate ? (
            <View className="mt-[8px] gap-[4px]">
              {frameRates.map((value) => (
                <MirrorMenuRow
                  key={value}
                  icon={"slider.horizontal.3"}
                  title={value === "auto" ? gt`Frame rate: Auto` : gt`Frame rate: ${value} fps`}
                  checked={props.frameRate?.value === value}
                  disabled={props.frameRate?.disabled}
                  onPress={() => props.frameRate?.onChange(value)}
                />
              ))}
            </View>
          ) : null}
        </View>
      ) : null}

      {page === "spaces" ? <View className="px-[12px] py-[8px]">{props.spaces?.row}</View> : null}
    </MirrorMenuPanel>
  );
}
