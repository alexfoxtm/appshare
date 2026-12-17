import type { ComponentProps } from "react";
import { ActivityIndicator, View } from "react-native";

type AppActivityIndicatorProps = ComponentProps<typeof ActivityIndicator>;

export function AppActivityIndicator({ accessibilityLabel, ...props }: AppActivityIndicatorProps) {
  if (accessibilityLabel === undefined) {
    return <ActivityIndicator {...props} />;
  }

  return (
    <View
      accessible
      accessibilityLabel={accessibilityLabel}
      accessibilityRole="progressbar"
      accessibilityState={{ busy: true }}
    >
      <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
        <ActivityIndicator {...props} />
      </View>
    </View>
  );
}
