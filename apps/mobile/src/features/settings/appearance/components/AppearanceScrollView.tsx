import type { ComponentProps } from "react";
import { Platform, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { ScreenScrollView } from "../../../../components/ui/ScreenScrollView";

/**
 * Settings' scroll surface. Android caps content at 720 and centres it, so the
 * cutout pads this wrapper, not the capped container; under the rail the left
 * inset is already 0. iOS keeps its native automatic safe area.
 */
export function AppearanceScrollView(props: ComponentProps<typeof ScreenScrollView>) {
  const insets = useSafeAreaInsets();
  const horizontal =
    Platform.OS === "android"
      ? { paddingLeft: insets.left, paddingRight: insets.right }
      : undefined;
  return (
    <View style={{ flex: 1, ...horizontal }}>
      <ScreenScrollView {...props} />
    </View>
  );
}
