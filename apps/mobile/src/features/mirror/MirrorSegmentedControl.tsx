import { Platform, Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import type { MirrorSegmentedControlProps } from "./MirrorSegmentedControl.types";

const android = Platform.OS === "android";

/**
 * The choice control everywhere iOS's system segmented control is not drawn:
 * Android and the test renderer. On Android the track, selected segment and
 * labels are Material roles; iOS keeps the fixed dark platter's light overlays.
 */
const TRACK = android ? "bg-subtle" : "bg-white/[0.06]";
const SELECTED = android ? "bg-secondary" : "bg-white/[0.16]";
const SEGMENT_PRESS = android ? "active:bg-subtle-strong" : "active:bg-white/10";
const LABEL_ON = android ? "text-secondary-foreground" : "text-white";
/** An enabled unselected segment reads at full foreground; disabled drops to muted. */
const LABEL_OFF = android ? "text-foreground" : "text-[#BFC1C7]";
const LABEL_DISABLED = android ? "text-foreground-muted" : "text-[#BFC1C7]";
/** See MirrorChromeSurface: the 0.38 wash cannot hold 3:1, so Android uses the muted label. */
const DISABLED_WASH = android ? "" : "opacity-[0.38]";

export function MirrorSegmentedControl(
  props: MirrorSegmentedControlProps & { readonly columns?: number },
) {
  const columns = props.columns ?? props.labels.length;
  const wraps = columns < props.labels.length;
  const disabled = props.disabledIndices ?? [];
  return (
    <View
      accessibilityRole="radiogroup"
      accessibilityLabel={props.accessibilityLabel}
      className={
        wraps
          ? `flex-row flex-wrap gap-1 rounded-3xl ${TRACK} p-1`
          : `flex-row gap-1 rounded-full ${TRACK} p-1`
      }
    >
      {props.labels.map((label, index) => {
        const on = index === props.selectedIndex;
        const off = props.disabled === true || disabled.includes(index);
        return (
          <Pressable
            key={`${index}:${label}`}
            accessibilityRole="radio"
            accessibilityLabel={label}
            accessibilityState={{ disabled: off, checked: on }}
            disabled={off}
            onPress={() => {
              if (!on) props.onChange(index);
            }}
            className={[
              "min-h-[44px] items-center justify-center rounded-full px-2 py-1 android:min-h-[48px]",
              !wraps
                ? "flex-1"
                : columns === 1
                  ? "basis-full"
                  : columns === 2
                    ? "basis-[45%] grow"
                    : "basis-[30%] grow",
              // A disabled segment is never painted as the selected one: an
              // unavailable Input row must not still look active.
              on && !off ? SELECTED : off ? "" : SEGMENT_PRESS,
              off && props.disabled !== true ? DISABLED_WASH : "",
            ].join(" ")}
          >
            <AppText
              className={[
                "text-center text-[13px] font-t3-medium",
                off ? LABEL_DISABLED : on ? LABEL_ON : LABEL_OFF,
              ].join(" ")}
            >
              {label}
            </AppText>
          </Pressable>
        );
      })}
    </View>
  );
}
