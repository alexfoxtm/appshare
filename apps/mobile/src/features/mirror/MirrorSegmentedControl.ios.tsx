import { requireNativeView } from "expo";
import { View, type NativeSyntheticEvent, type ViewProps } from "react-native";

import type { MirrorSegmentedControlProps } from "./MirrorSegmentedControl.types";

/**
 * The system segmented control (UISegmentedControl) from T3NativeControls.
 * It keeps UIKit's own look and the app's tint: no track or segment fill is
 * forced from JS, and the dark appearance matches the always-dark menu.
 */
const NativeSegmentedControl = requireNativeView<
  ViewProps & {
    labels: string[];
    selectedIndex: number;
    disabledIndices: number[];
    appearance: string;
    onSelectionChange: (event: NativeSyntheticEvent<{ index: number }>) => void;
  }
>("T3NativeControls", "SegmentedControl");

export function MirrorSegmentedControl(props: MirrorSegmentedControlProps) {
  // UISegmentedControl disables per segment: a fully disabled control is
  // every segment off, which also stops taps without a JS-only prop.
  const disabledIndices =
    props.disabled === true
      ? props.labels.map((_, index) => index)
      : [...(props.disabledIndices ?? [])];
  return (
    <View>
      <NativeSegmentedControl
        accessibilityLabel={props.accessibilityLabel}
        labels={[...props.labels]}
        selectedIndex={props.selectedIndex}
        disabledIndices={disabledIndices}
        appearance="dark"
        pointerEvents={props.disabled === true ? "none" : "auto"}
        onSelectionChange={({ nativeEvent }) => {
          if (props.disabled === true) return;
          const disabled = props.disabledIndices ?? [];
          if (nativeEvent.index < 0 || disabled.includes(nativeEvent.index)) return;
          props.onChange(nativeEvent.index);
        }}
        style={{ height: 32, opacity: props.disabled === true ? 0.38 : 1 }}
      />
    </View>
  );
}
