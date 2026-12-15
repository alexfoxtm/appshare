import type { ComponentProps } from "react";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";

import { useDuoEdgeRail } from "../../components/ui/DuoEdgeRail";
import { ScreenScrollView } from "../../components/ui/ScreenScrollView";

type ConnectionScrollViewProps = ComponentProps<typeof ScreenScrollView> & {
  /**
   * The presenting screen reserves the Duo rail's right band outside this
   * wrapper, so the scroll view keeps only its left edge.
   */
  readonly duoRailReserved?: boolean;
};

// The Duo rail belongs to the presenting screen and reserves the right band
// once, outside this wrapper. Only that caller opts in: on the Duo it keeps the
// left edge and the vertical bars' automatic insets. A sheet has no rail, so it
// keeps both local edges; every other device keeps both horizontal edges.
export function ConnectionScrollView({
  duoRailReserved = false,
  ...props
}: ConnectionScrollViewProps) {
  const duoRail = useDuoEdgeRail();
  const skipRightEdge = duoRail && duoRailReserved;
  return (
    <SafeAreaProvider>
      <SafeAreaView edges={skipRightEdge ? ["left"] : ["left", "right"]} style={{ flex: 1 }}>
        <ScreenScrollView {...props} contentInsetAdjustmentBehavior="automatic" />
      </SafeAreaView>
    </SafeAreaProvider>
  );
}
