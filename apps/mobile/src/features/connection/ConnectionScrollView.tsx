import type { ComponentProps } from "react";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";

import { useDuoEdgeRail } from "../../components/ui/DuoEdgeRail";
import { ScreenScrollView } from "../../components/ui/ScreenScrollView";

// The Duo rail belongs to the presenting screen and reserves the right band
// once, outside this wrapper. On the Duo keep the left edge and the vertical
// bars' automatic insets; every other device keeps both horizontal edges.
export function ConnectionScrollView(props: ComponentProps<typeof ScreenScrollView>) {
  const duoRail = useDuoEdgeRail();
  return (
    <SafeAreaProvider>
      <SafeAreaView edges={duoRail ? ["left"] : ["left", "right"]} style={{ flex: 1 }}>
        <ScreenScrollView {...props} contentInsetAdjustmentBehavior="automatic" />
      </SafeAreaView>
    </SafeAreaProvider>
  );
}
