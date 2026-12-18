import type { ComponentProps } from "react";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";

import { ScreenScrollView } from "../../components/ui/ScreenScrollView";

// The scroll view keeps its own view's horizontal safe area, which includes a
// system bar standing on the side, and the bars' automatic vertical insets.
export function ConnectionScrollView(props: ComponentProps<typeof ScreenScrollView>) {
  return (
    <SafeAreaProvider>
      <SafeAreaView edges={["left", "right"]} style={{ flex: 1 }}>
        <ScreenScrollView {...props} contentInsetAdjustmentBehavior="automatic" />
      </SafeAreaView>
    </SafeAreaProvider>
  );
}
