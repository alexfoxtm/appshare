/**
 * Display and More → Window share the same anchored surface and opening
 * lifetime. A window request opens the stage's chooser over the picture. The
 * screen list keeps keyboard focus and never shares the remembered display on
 * open.
 */

import { useGT } from "gt-react-native";
import { useRef, useState, type ElementRef, type Ref } from "react";
import { Pressable, ScrollView, View, type ViewStyle } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import type { Sources } from "../../../modules/appshare-mirror/src/index.ts";

export function MirrorDisplayPopover(props: {
  readonly onlyDisplay?: boolean | undefined;
  readonly onOnlyDisplay?: (enabled: boolean) => Promise<void>;
  readonly picker: "screens" | "windows";
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly currentDisplayId?: string;
  /**
   * The last display this Mac shared, for preselection only. The card marks
   * the remembered row active when nothing is shared yet; opening the card
   * never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  readonly displayNotice?: string | null;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  readonly onShareScreen: (displayId?: string, label?: string) => void;
  readonly onRequestWindow: (() => void) | null;
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const requestWindowLabel = gt`Choose a window`;
  const startScreenMirrorLabel = gt`Start screen mirror`;
  const showing = gt`Showing`;
  const screensOnly = props.picker === "screens";
  const lastUsed = gt`Last used`;
  const changingLayout = useRef(false);
  const [changing, setChanging] = useState(false);

  const screen = props.sources.screen;
  /** Preselection only: the remembered pick never shares on its own. */
  const effectiveCurrentDisplayId = props.currentDisplayId ?? props.rememberedDisplayId;
  const matchedId = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";
  const layoutDetail = props.onlyDisplay
    ? gt`Return windows to their original displays.`
    : gt`Move Mac windows here until you disconnect or use your Mac.`;
  const displayNames = new Set(screen.displays.map((display) => display.name));
  const showDefaultScreenAction =
    screen.displays.length === 0 && screen.currentDisplayId === undefined;
  const screenRows =
    screensOnly && screen.offered && (screen.displays.length > 0 || showDefaultScreenAction)
      ? [
          ...(showDefaultScreenAction
            ? [
                <PickerRow
                  key="start-screen"
                  icon="play.fill"
                  text={startScreenMirrorLabel}
                  disabled={props.disabled}
                  onPress={() => props.onShareScreen()}
                />,
              ]
            : []),
          ...screen.displays.map((display) => {
            const selected = display.id === effectiveCurrentDisplayId;
            const sameName = screen.displays.filter((other) => other.name === display.name);
            let label = display.name;
            if (sameName.length > 1) {
              // Rank by ID across reorders, skipping numbers taken by supplied names.
              let remaining = sameName.filter((other) => other.id <= display.id).length;
              for (let n = 1; remaining > 0; n++) {
                label = `${n}. ${display.name}`;
                if (!displayNames.has(label)) remaining--;
              }
            }
            const matched = display.id === matchedId;
            const number = matched
              ? undefined
              : (/\((\d{1,2})\)$/.exec(label)?.[1] ?? /^(\d{1,2})\. /.exec(label)?.[1]);
            return (
              <PickerRow
                key={display.id}
                icon={matched ? "iphone" : "desktopcomputer"}
                wrapTitle
                displayNumber={number}
                text={
                  number ? label.replace(/ \(\d{1,2}\)$/, "").replace(/^\d{1,2}\. /, "") : label
                }
                label={`${label}${selected ? ", selected" : ""}`}
                selected={selected}
                detail={selected && props.currentDisplayId === undefined ? lastUsed : undefined}
                disabled={props.disabled || changing}
                onPress={() => props.onShareScreen(display.id, label)}
              />
            );
          }),
        ]
      : [];
  const hasWindows = props.onRequestWindow !== null || props.currentWindowLabel !== null;

  return (
    <OverlayPortal>
      <GlassSurface
        opaque
        role="menu"
        accessibilityLabel={screensOnly ? gt`Display options` : gt`Window`}
        onAccessibilityEscape={props.onClose}
        style={[
          {
            borderRadius: 20,
            overflow: "hidden",
            backgroundColor: "#1C1D20",
            borderColor: "rgba(255,255,255,0.08)",
            borderWidth: 1,
            elevation: 6,
          },
          props.cardStyle,
        ]}
      >
        <ScrollView
          bounces={false}
          keyboardShouldPersistTaps="handled"
          style={{ flexShrink: 1 }}
          contentContainerStyle={{ paddingVertical: 4 }}
        >
          {screensOnly && props.displayNotice && !props.unavailableNotice ? (
            <AppText accessibilityRole="alert" className="px-3 py-2 text-sm text-white">
              {props.displayNotice}
            </AppText>
          ) : null}
          {props.unavailableNotice ? (
            <AppText className="px-3 py-2 text-sm text-white/75">{props.unavailableNotice}</AppText>
          ) : screensOnly ? (
            screenRows.length > 0 ? (
              <>
                {screen.displays.length > 0 ? (
                  <AppText className="px-3 py-1 text-xs text-white/60">
                    {gt`One display at a time. Choosing another replaces the current share.`}
                  </AppText>
                ) : null}
                {screenRows}
                {props.currentDisplayId === matchedId &&
                props.onlyDisplay !== undefined &&
                props.onOnlyDisplay ? (
                  <View className="mt-1 border-t border-white/10 pt-1">
                    <PickerRow
                      icon={props.onlyDisplay ? "arrow.uturn.backward" : "macwindow"}
                      wrapTitle
                      text={props.onlyDisplay ? gt`Restore Mac windows` : gt`Use only this display`}
                      detail={layoutDetail}
                      hint={layoutDetail}
                      disabled={props.disabled || changing}
                      onPress={() => {
                        if (changingLayout.current || !props.onOnlyDisplay) return;
                        changingLayout.current = true;
                        setChanging(true);
                        void props.onOnlyDisplay(!props.onlyDisplay).finally(() => {
                          changingLayout.current = false;
                          setChanging(false);
                        });
                      }}
                    />
                  </View>
                ) : null}
              </>
            ) : (
              <AppText className="px-3 py-2 text-sm text-white/75">
                {gt`No screens are offered right now.`}
              </AppText>
            )
          ) : hasWindows ? (
            <>
              {props.onRequestWindow ? (
                <PickerRow
                  icon="macwindow"
                  text={requestWindowLabel}
                  disabled={props.disabled}
                  onPress={props.onRequestWindow}
                />
              ) : null}
              {props.currentWindowLabel ? (
                <PickerRow
                  icon="macwindow"
                  text={props.currentWindowLabel}
                  detail={showing}
                  label={`${props.currentWindowLabel}, ${showing}`}
                />
              ) : null}
            </>
          ) : (
            <AppText className="px-3 py-2 text-sm text-white/75">
              {gt`No windows are available.`}
            </AppText>
          )}
        </ScrollView>
      </GlassSurface>
    </OverlayPortal>
  );
}

/**
 * One compact dropdown row: a leading icon, a title (plus an optional muted
 * detail), and a trailing checkmark for the active choice. Without a press it
 * is plain text, so a status can never read as an action.
 */
function PickerRow(props: {
  readonly icon: AppSymbolName;
  readonly displayNumber?: string | undefined;
  readonly wrapTitle?: boolean;
  readonly text: string;
  readonly detail?: string;
  readonly label?: string;
  readonly selected?: boolean;
  readonly disabled?: boolean;
  readonly hint?: string;
  readonly onPress?: () => void;
  readonly ref?: Ref<ElementRef<typeof Pressable>>;
}) {
  const className = [
    "min-h-[44px] android:min-h-[48px] flex-row items-center gap-3 px-3 py-2",
    props.disabled ? "opacity-[0.38]" : props.onPress ? "active:bg-white/10" : "",
    props.selected ? "bg-white/5" : "",
  ].join(" ");
  const body = (
    <>
      {props.displayNumber ? (
        <View accessible={false} className="w-6 items-center">
          <View className="h-[17px] w-6 items-center justify-center rounded-[4px] border-[1.5px] border-white/75">
            <AppText
              allowFontScaling={false}
              className="text-[11px] leading-[13px] font-t3-medium text-white"
            >
              {props.displayNumber}
            </AppText>
          </View>
          <View className="h-[2px] w-[3px] bg-white/75" />
          <View className="h-[1.5px] w-3 rounded-full bg-white/75" />
        </View>
      ) : (
        <View className="w-6 items-center">
          <SymbolView name={props.icon} size={18} tintColorClassName="accent-white/75" />
        </View>
      )}
      <View className="min-w-0 flex-1">
        <AppText
          numberOfLines={props.wrapTitle ? undefined : props.icon === "macwindow" ? 2 : 1}
          ellipsizeMode="middle"
          className="text-[15px] font-t3-medium text-white"
        >
          {props.text}
        </AppText>
        {props.detail ? <AppText className="text-xs text-white/75">{props.detail}</AppText> : null}
      </View>
      {props.selected !== undefined ? (
        <View className="w-4 shrink-0 items-center">
          {props.selected ? (
            <SymbolView name="checkmark" size={16} tintColorClassName="accent-white" />
          ) : null}
        </View>
      ) : null}
    </>
  );
  if (!props.onPress) {
    return (
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={props.label ?? props.text}
        className={className}
      >
        {body}
      </View>
    );
  }
  return (
    <Pressable
      ref={props.ref}
      accessibilityRole="button"
      accessibilityLabel={props.label ?? props.text}
      accessibilityValue={props.selected && props.detail ? { text: props.detail } : undefined}
      accessibilityHint={props.hint}
      accessibilityState={{ selected: props.selected, disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={className}
    >
      {body}
    </Pressable>
  );
}

