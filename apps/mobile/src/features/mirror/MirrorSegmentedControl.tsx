import { Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import type { MirrorSegmentedControlProps } from "./MirrorSegmentedControl.types";

/**
 * The choice control everywhere iOS's system segmented control is not drawn:
 * Android and the test renderer. It keeps the menu's neutral pill row, never a
 * hardcoded blue fill; the selected segment is a light overlay with white text.
 */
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
          ? "flex-row flex-wrap gap-1 rounded-3xl bg-white/[0.06] p-1"
          : "flex-row gap-1 rounded-full bg-white/[0.06] p-1"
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
              on ? "bg-white/[0.16]" : off ? "" : "active:bg-white/10",
              off && props.disabled !== true ? "opacity-[0.38]" : "",
            ].join(" ")}
          >
            <AppText
              className={[
                "text-center text-[13px] font-t3-medium",
                on ? "text-white" : "text-[#BFC1C7]",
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
