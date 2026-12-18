import { Platform, View } from "react-native";

import { useResolveClassNames } from "uniwind";
import { SymbolView } from "./AppSymbol";
import { ListRowLayout, type ListRowContentProps } from "./ListRowLayout";
import { RadioIndicator } from "./RadioIndicator";
import { RowPressable } from "./RowPressable";

export function ListRow(
  props: ListRowContentProps & {
    readonly onPress: () => void;
    readonly interactionClassName?: string;
    /** Marks the row as the chosen option while it still navigates. */
    readonly selected?: boolean;
    /** `onDark` keeps the row readable inside the always-dark Mirror chrome. */
    readonly tone?: "default" | "onDark";
    readonly accessibilityHint?: string;
  },
) {
  const rippleStyle = useResolveClassNames("bg-subtle-strong");
  const { accessibilityHint, interactionClassName, onPress, selected, tone, ...content } = props;
  const onDark = tone === "onDark";
  return (
    <RowPressable
      accessibilityRole="button"
      accessibilityHint={accessibilityHint}
      accessibilityLabel={[content.label, content.description, content.detail]
        .filter(Boolean)
        .join(", ")}
      accessibilityState={{
        disabled: Boolean(content.disabled),
        ...(selected === undefined ? {} : { checked: selected }),
      }}
      disabled={content.disabled}
      interactionClassName={interactionClassName}
      onPress={onPress}
      android_ripple={onDark ? undefined : { color: rippleStyle.backgroundColor }}
      unstable_pressDelay={Platform.OS === "android" ? 50 : undefined}
      className={onDark ? "bg-[#2C2C2E]" : "bg-grouped-card"}
    >
      <ListRowLayout
        {...content}
        tone={tone}
        accessory={
          <View className="flex-row items-center gap-3">
            {selected === undefined ? null : (
              <View
                accessibilityElementsHidden
                importantForAccessibility="no-hide-descendants"
                className="size-6 items-center justify-center"
              >
                {Platform.OS === "android" ? (
                  <RadioIndicator selected={selected} />
                ) : selected ? (
                  <SymbolView
                    name="checkmark"
                    size={18}
                    tintColorClassName="accent-primary-text"
                    type="monochrome"
                    weight="semibold"
                  />
                ) : null}
              </View>
            )}
            <SymbolView
              name="chevron.right"
              size={16}
              tintColorClassName={onDark ? "accent-white/60" : "accent-chevron"}
              type="monochrome"
              weight="semibold"
            />
          </View>
        }
      />
    </RowPressable>
  );
}
