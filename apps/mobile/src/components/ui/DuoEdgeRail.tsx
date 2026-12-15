import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { SymbolView, type AppSymbolName } from "./AppSymbol";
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

/**
 * One rail control. `selected` marks the current tab of a tab group (role tab,
 * a filled square behind the icon); `children` replaces the icon.
 */
export function DuoEdgeRailButton(props: {
  readonly label: string;
  readonly icon?: AppSymbolName;
  readonly onPress: () => void;
  readonly selected?: boolean;
  readonly disabled?: boolean;
  readonly children?: ReactNode;
}) {
  const tab = props.selected !== undefined;
  return (
    <Pressable
      accessibilityLabel={props.label}
      accessibilityRole={tab ? "tab" : "button"}
      accessibilityState={
        tab
          ? { selected: props.selected, disabled: !!props.disabled }
          : { disabled: !!props.disabled }
      }
      disabled={props.disabled}
      hitSlop={2}
      onPress={props.onPress}
      style={({ pressed }) => ({
        width: 44,
        height: 44,
        alignItems: "center",
        justifyContent: "center",
        opacity: props.disabled ? 0.36 : pressed ? 0.58 : 1,
      })}
    >
      <View
        className={props.selected ? "rounded-xl bg-subtle-strong" : undefined}
        style={{ width: 44, height: 44, alignItems: "center", justifyContent: "center" }}
      >
        {props.children ??
          (props.icon ? (
            <SymbolView
              name={props.icon}
              size={22}
              tintColorClassName={props.selected ? "accent-primary-text" : "accent-foreground"}
            />
          ) : null)}
      </View>
    </Pressable>
  );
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
  /** Space above the first button; a sheet, with no status pill, passes its own. */
  readonly topPadding?: number;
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
        paddingTop: props.topPadding ?? insets.top + DUO_STATUS_PILL_ROW + 8,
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
