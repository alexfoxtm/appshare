import type { ComponentProps } from "react";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";

import { ScreenScrollView } from "../../components/ui/ScreenScrollView";

// The Duo rail belongs to the presenting screen. Measure each window or sheet
// locally and leave the vertical bars to the scroll view's automatic insets.
export function ConnectionScrollView(props: ComponentProps<typeof ScreenScrollView>) {
  return (
    <SafeAreaProvider>
      <SafeAreaView edges={["left", "right"]} style={{ flex: 1 }}>
        <ScreenScrollView {...props} contentInsetAdjustmentBehavior="automatic" />
      </SafeAreaView>
    </SafeAreaProvider>
  );
}
