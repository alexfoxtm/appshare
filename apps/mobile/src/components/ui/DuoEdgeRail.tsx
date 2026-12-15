import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import {
  DUO_RAIL_BOTTOM_CLEARANCE,
  DUO_RAIL_BUTTON_SIZE,
  DUO_RAIL_COLUMN_WIDTH,
  DUO_RAIL_CORNER_RADIUS,
  DUO_RAIL_DIVIDER_HEIGHT,
  DUO_RAIL_DIVIDER_WIDTH,
  DUO_RAIL_GAP,
  DUO_RAIL_OUTER_MARGIN,
  duoRailItemsTop,
  duoRailPadding,
} from "../../lib/duoRail";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { SymbolView, type AppSymbolName } from "./AppSymbol";
import { GlassSurface } from "./GlassSurface";

/** The rail's button column, as on the Mirror screen. */
export const DUO_EDGE_RAIL_WIDTH = DUO_RAIL_COLUMN_WIDTH;

/**
 * True on an iPhone Duo, where every screen puts its controls on one flush
 * right-edge rail instead of a top bar or corner buttons. The hinge is
 * hardware: it stays true in every posture, including the folded cover.
 */
export function useDuoEdgeRail(): boolean {
  const metrics = useNativeLayoutMetrics();
  return Platform.OS === "ios" && !Platform.isPad && metrics?.hasHinge === true;
}

/** How far a screen's content stops short of the right edge beside the rail. */
export function useDuoEdgeRailInset(): number {
  const insets = useSafeAreaInsets();
  return useDuoEdgeRail() ? DUO_RAIL_COLUMN_WIDTH + insets.right : 0;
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
        width: DUO_RAIL_BUTTON_SIZE,
        height: DUO_RAIL_BUTTON_SIZE,
        alignItems: "center",
        justifyContent: "center",
        opacity: props.disabled ? 0.36 : pressed ? 0.58 : 1,
      })}
    >
      <View
        className={props.selected ? "rounded-xl bg-subtle-strong" : undefined}
        style={{
          width: DUO_RAIL_BUTTON_SIZE,
          height: DUO_RAIL_BUTTON_SIZE,
          alignItems: "center",
          justifyContent: "center",
        }}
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
      className="self-center bg-border"
      style={{ width: DUO_RAIL_DIVIDER_WIDTH, height: DUO_RAIL_DIVIDER_HEIGHT }}
    />
  );
}

/**
 * The Duo's edge rail: a flush, full-height panel on the right edge, its
 * buttons under the status pill. `bottom` holds the item pinned to the
 * rail's foot (Keyboard, Appearance); `keyboardHeight` stops the rail at the
 * IME.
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
        top: DUO_RAIL_OUTER_MARGIN,
        right: DUO_RAIL_OUTER_MARGIN,
        bottom: keyboardHeight,
        width: DUO_RAIL_COLUMN_WIDTH + insets.right,
        borderRadius: DUO_RAIL_CORNER_RADIUS,
        paddingTop: duoRailPadding(props.topPadding ?? duoRailItemsTop(insets.top)),
        paddingBottom: duoRailPadding(
          keyboardHeight > 0
            ? DUO_RAIL_BOTTOM_CLEARANCE
            : Math.max(insets.bottom, DUO_RAIL_BOTTOM_CLEARANCE),
        ),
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
          contentContainerStyle={{ alignItems: "center", gap: DUO_RAIL_GAP }}
        >
          {props.children}
        </ScrollView>
        {props.bottom ? (
          <View
            testID="duo-edge-rail-bottom"
            style={{ alignItems: "center", gap: DUO_RAIL_GAP, paddingTop: DUO_RAIL_GAP }}
          >
            <DuoEdgeRailDivider />
            {props.bottom}
          </View>
        ) : null}
      </View>
    </GlassSurface>
  );
}
