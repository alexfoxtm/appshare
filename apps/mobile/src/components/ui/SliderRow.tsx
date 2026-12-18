import { Slider } from "@expo/ui/swift-ui";
import {
  accessibilityLabel,
  accessibilityValue,
  disabled,
  tint,
} from "@expo/ui/swift-ui/modifiers";
import * as Haptics from "expo-haptics";
import { useRef, useState } from "react";
import { useWindowDimensions, View } from "react-native";

import { MOBILE_LIST_TEXT_COLUMN } from "../../lib/designTokens";
import { AppText } from "./AppText";
import { SymbolView } from "./AppSymbol";
import { NativeThemeHost } from "./NativeThemeHost";
import type { SliderRowProps } from "./SliderRow.types";
import { useControlTheme } from "./useControlTheme";

export type { SliderRowProps } from "./SliderRow.types";

export function SliderRow(props: SliderRowProps) {
  const { colors } = useControlTheme();
  const { fontScale } = useWindowDimensions();
  // The value of the drag in progress; null until the drag moves.
  const draft = useRef<number | null>(null);
  // Mirrors the draft so the announced value follows the drag; the ref keeps the commit exact.
  const [draftValue, setDraftValue] = useState<number | null>(null);
  const editing = useRef(false);
  const snap = (value: number) =>
    Math.min(
      props.max,
      Math.max(props.min, props.min + Math.round((value - props.min) / props.step) * props.step),
    );
  const commit = (value: number) => {
    setDraftValue(null);
    if (props.disabled) return;
    const next = snap(value);
    if (next === props.value) return;
    void Haptics.selectionAsync().catch(() => undefined);
    props.onChange(next);
  };
  // While dragging, the visible number follows the finger; the saved value
  // still changes only when the edit ends in commit().
  const shownValue = draftValue === null ? props.value : snap(draftValue);
  return (
    <View
      className={props.disabled ? "gap-1 py-4 opacity-[0.45]" : "gap-1 py-4"}
      style={{
        paddingLeft: MOBILE_LIST_TEXT_COLUMN.inset,
        paddingRight: MOBILE_LIST_TEXT_COLUMN.inset,
      }}
    >
      <View
        className="max-w-full grow flex-row items-center"
        style={{ gap: MOBILE_LIST_TEXT_COLUMN.gap }}
      >
        <View
          className="items-center justify-center"
          style={{ width: MOBILE_LIST_TEXT_COLUMN.icon }}
        >
          {fontScale < 2 ? (
            <SymbolView name={props.icon} size={22} tintColorClassName="accent-icon" />
          ) : null}
        </View>
        <View className="min-w-0 flex-1 flex-row flex-wrap items-center gap-x-4 gap-y-1">
          <AppText textRole="body" className="shrink text-foreground">
            {props.label}
          </AppText>
          <AppText textRole="footnote" className="max-w-full text-foreground-muted">
            {props.formatValue(shownValue)}
          </AppText>
        </View>
      </View>
      <View className="flex-row items-center gap-3">
        {props.minimumIcon ? (
          <SymbolView name={props.minimumIcon} size={15} tintColorClassName="accent-icon-muted" />
        ) : null}
        <NativeThemeHost style={{ flex: 1, height: 44 }}>
          <Slider
            min={props.min}
            max={props.max}
            step={props.step}
            value={props.value}
            modifiers={[
              tint(colors["--color-primary"]),
              disabled(Boolean(props.disabled)),
              accessibilityLabel(props.accessibilityLabel ?? props.label),
              accessibilityValue(props.formatValue(shownValue)),
            ]}
            onValueChange={(value) => {
              // Accessibility adjustments do not begin a touch editing session.
              if (editing.current) {
                draft.current = value;
                setDraftValue(value);
              } else commit(value);
            }}
            onEditingChanged={(isEditing) => {
              editing.current = isEditing;
              if (isEditing) return;
              const value = draft.current;
              draft.current = null;
              if (value === null) setDraftValue(null);
              else commit(value);
            }}
          />
        </NativeThemeHost>
        {props.maximumIcon ? (
          <SymbolView name={props.maximumIcon} size={22} tintColorClassName="accent-icon-muted" />
        ) : null}
      </View>
    </View>
  );
}
