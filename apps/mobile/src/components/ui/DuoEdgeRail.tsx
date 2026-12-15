import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { GlassSurface } from "./GlassSurface";

/** The rail's button column, as on the Mirror screen. */
export const DUO_EDGE_RAIL_WIDTH = 56;
/** The status pill row (T3, time, Wi-Fi) the rail's buttons start under. */
const DUO_STATUS_PILL_ROW = 32;

/**
 * True on an iPhone Duo, where every screen puts its controls on one flush
 * right-edge rail instead of a top bar or corner buttons.
 */
export function useDuoEdgeRail(): boolean {
  const metrics = useNativeLayoutMetrics();
  return Platform.OS === "ios" && !Platform.isPad && metrics?.hasHinge === true;
}

/** How far a screen's content stops short of the right edge beside the rail. */
export function useDuoEdgeRailInset(): number {
  const insets = useSafeAreaInsets();
  return useDuoEdgeRail() ? DUO_EDGE_RAIL_WIDTH + insets.right : 0;
}

/** The thin line between the rail's groups. */
export function DuoEdgeRailDivider() {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="h-px w-6 self-center bg-border"
    />
  );
}

/**
 * The Duo's edge rail: a flush, full-height panel on the right edge, its
 * buttons under the status pill. `bottom` holds the item pinned to the
 * rail's foot (Keyboard); `keyboardHeight` stops the rail at the IME.
 */
export function DuoEdgeRail(props: {
  readonly children: ReactNode;
  readonly bottom?: ReactNode;
  readonly keyboardHeight?: number;
  readonly testID?: string;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const keyboardHeight = Math.max(0, props.keyboardHeight ?? 0);
  return (
    <GlassSurface
      testID={props.testID ?? "duo-edge-rail"}
      glassEffectStyle="regular"
      style={{
        position: "absolute",
        top: 0,
        right: 0,
        bottom: keyboardHeight,
        width: DUO_EDGE_RAIL_WIDTH + insets.right,
        borderRadius: 0,
        paddingTop: insets.top + DUO_STATUS_PILL_ROW + 8,
        paddingBottom: keyboardHeight > 0 ? 8 : Math.max(insets.bottom, 8),
        paddingRight: insets.right,
        zIndex: 20,
      }}
      className="border-l border-border"
    >
      <View
        accessibilityRole="toolbar"
        accessibilityLabel={gt`Screen controls`}
        style={{ flex: 1 }}
      >
        <ScrollView
          bounces={false}
          showsVerticalScrollIndicator={false}
          style={{ flex: 1 }}
          contentContainerStyle={{ alignItems: "center", gap: 4 }}
        >
          {props.children}
        </ScrollView>
        {props.bottom ? (
          <View testID="duo-edge-rail-bottom" className="items-center gap-1 pt-1">
            <DuoEdgeRailDivider />
            {props.bottom}
          </View>
        ) : null}
      </View>
    </GlassSurface>
  );
}
