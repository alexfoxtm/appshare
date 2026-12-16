import { Host, Slider } from "@expo/ui/jetpack-compose";
import { semantics } from "@expo/ui/jetpack-compose/modifiers";
import * as Haptics from "expo-haptics";
import { useRef, useState } from "react";
import { View } from "react-native";

import { AppText } from "./AppText";
import { SymbolView } from "./AppSymbol";
import type { SliderRowProps } from "./SliderRow.types";
import { useControlTheme } from "./useControlTheme";

export type { SliderRowProps } from "./SliderRow.types";

export function SliderRow(props: SliderRowProps) {
  const { colors, colorScheme } = useControlTheme();
  // Compose finishes both touch drags and accessibility progress changes.
  const draft = useRef<number | null>(null);
  // Mirrors the draft so the announced value follows the drag; the ref keeps the commit exact.
  const [draftValue, setDraftValue] = useState<number | null>(null);
  const snap = (value: number) =>
    Math.min(
      props.max,
      Math.max(props.min, props.min + Math.round((value - props.min) / props.step) * props.step),
    );
  const commit = () => {
    const value = draft.current;
    draft.current = null;
    setDraftValue(null);
    if (props.disabled || value === null) return;
    const next = snap(value);
    if (next === props.value) return;
    void Haptics.selectionAsync().catch(() => undefined);
    props.onChange(next);
  };

  return (
    <View className={props.disabled ? "gap-1 p-4 opacity-[0.45]" : "gap-1 p-4"}>
      <View className="flex-row flex-wrap items-center gap-x-4 gap-y-1">
        <View className="max-w-full grow flex-row items-center gap-4">
          <SymbolView name={props.icon} size={22} tintColorClassName="accent-icon" />
          <AppText className="shrink text-lg text-foreground">{props.label}</AppText>
        </View>
        <AppText className="max-w-full text-base font-t3-medium text-foreground-muted">
          {props.formatValue(props.value)}
        </AppText>
      </View>
      <View className="flex-row items-center gap-3">
        {props.minimumIcon ? (
          <SymbolView name={props.minimumIcon} size={15} tintColorClassName="accent-icon-muted" />
        ) : null}
        <Host
          style={{ flex: 1, height: 48 }}
          colorScheme={colorScheme}
          seedColor={colors["--color-primary"]}
        >
          <Slider
            min={props.min}
            max={props.max}
            steps={Math.round((props.max - props.min) / props.step) - 1}
            value={props.value}
            enabled={!props.disabled}
            modifiers={[
              semantics({
                contentDescription: props.accessibilityLabel ?? props.label,
                stateDescription: props.formatValue(
                  draftValue === null ? props.value : snap(draftValue),
                ),
              }),
            ]}
            onValueChange={(value) => {
              const next = !props.disabled && Number.isFinite(value) ? value : null;
              draft.current = next;
              setDraftValue(next);
            }}
            onValueChangeFinished={commit}
          />
        </Host>
        {props.maximumIcon ? (
          <SymbolView name={props.maximumIcon} size={22} tintColorClassName="accent-icon-muted" />
        ) : null}
      </View>
    </View>
  );
}
