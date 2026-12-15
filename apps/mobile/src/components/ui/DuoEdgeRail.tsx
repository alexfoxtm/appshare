import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import {
  DUO_RAIL_BUTTON_SIZE,
  DUO_RAIL_CLASS_NAME,
  DUO_RAIL_COLUMN_WIDTH,
  DUO_RAIL_DIVIDER_HEIGHT,
  DUO_RAIL_DIVIDER_WIDTH,
  DUO_RAIL_GAP,
  DUO_RAIL_HIT_SLOP,
  duoRailLanePadding,
  duoRailPanelStyle,
  duoRailSurfaceStyle,
  duoRailWidth,
  resolveDuoRail,
  type DuoRailInsets,
  type DuoRailMetricsInput,
} from "../../lib/duoRail";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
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

function railMetrics(
  metrics: NativeLayoutMetrics | null,
  insets: DuoRailInsets,
  bounds: { readonly width: number; readonly height: number },
): DuoRailMetricsInput {
  return {
    ...metrics,
    width: bounds.width,
    height: bounds.height,
    safeArea: insets,
  };
}

/** The keyboard's top edge in owner points, or undefined when it is hidden. */
function keyboardTop(ownerHeight: number, keyboardHeight: number | undefined) {
  return keyboardHeight !== undefined && keyboardHeight > 0
    ? Math.max(0, ownerHeight - keyboardHeight)
    : undefined;
}

/**
 * How far a screen's content stops short of the right edge beside the rail.
 * Pass the owning presentation's bounds when they differ from the window (a
 * sheet); the reservation already includes the whole system band once. Pass the
 * same `keyboardHeight` the rail renders with: the confirmed viewport depends on it.
 */
export function useDuoEdgeRailInset(
  bounds?: { readonly width: number; readonly height: number },
  keyboardHeight?: number,
): number {
  const duo = useDuoEdgeRail();
  const insets = useSafeAreaInsets();
  const metrics = useNativeLayoutMetrics();
  if (!duo) return 0;
  const owner =
    bounds ??
    (metrics && Number.isFinite(metrics.width) && Number.isFinite(metrics.height)
      ? { width: metrics.width, height: metrics.height }
      : null);
  if (!owner) return duoRailWidth(insets.right);
  return resolveDuoRail({
    metrics: railMetrics(metrics, insets, owner),
    keyboardTop: keyboardTop(owner.height, keyboardHeight),
  }).contentReservation;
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
      hitSlop={DUO_RAIL_HIT_SLOP}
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

/**
 * The thin line between the rail's groups. It overlays the gap: the line's box
 * is canceled with negative margins so it never consumes layout space.
 */
export function DuoEdgeRailDivider() {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="self-center bg-border"
      style={{
        width: DUO_RAIL_DIVIDER_WIDTH,
        height: DUO_RAIL_DIVIDER_HEIGHT,
        marginTop: -DUO_RAIL_DIVIDER_HEIGHT / 2,
        marginBottom: -DUO_RAIL_DIVIDER_HEIGHT / 2,
      }}
    />
  );
}

function DuoEdgeRailFoot(props: {
  readonly children: ReactNode;
  readonly testID?: string;
  readonly lane?: { readonly paddingLeft: number; readonly paddingRight: number };
}) {
  return (
    <View
      testID={props.testID}
      style={{
        alignItems: "center",
        gap: DUO_RAIL_GAP,
        paddingBottom: DUO_RAIL_HIT_SLOP,
        ...props.lane,
      }}
    >
      <DuoEdgeRailDivider />
      {props.children}
    </View>
  );
}

/**
 * The Duo's edge rail: one shared shell around the screen's controls. The
 * panel is the flush right band, its targets center on the band's axis, and
 * the pinned foot sits on the last confirmed edge above the safe area or
 * keyboard. Geometry comes from `resolveDuoRail`; this component adds none.
 */
export function DuoEdgeRail(props: {
  readonly children: ReactNode;
  readonly bottom?: ReactNode;
  readonly keyboardHeight?: number;
  /** @deprecated The rail derives its top from the safe area and bar geometry. */
  readonly topPadding?: number;
  /** Owner bounds when they differ from the window, as in a sheet. */
  readonly bounds?: { readonly width: number; readonly height: number };
  /** The presenting screen is covered by a modal, so its controls leave the a11y tree. */
  readonly hidden?: boolean;
  readonly testID?: string;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const metrics = useNativeLayoutMetrics();
  const owner =
    props.bounds ??
    (metrics && Number.isFinite(metrics.width) && Number.isFinite(metrics.height)
      ? { width: metrics.width, height: metrics.height }
      : null);
  const layout = owner
    ? resolveDuoRail({
        metrics: railMetrics(metrics, insets, owner),
        keyboardTop: keyboardTop(owner.height, props.keyboardHeight),
        targetSize: DUO_RAIL_BUTTON_SIZE,
        footerSize: props.bottom ? DUO_RAIL_BUTTON_SIZE : undefined,
      })
    : null;
  const surfaceStyle = layout
    ? { ...duoRailPanelStyle(layout), zIndex: 20 }
    : {
        ...duoRailSurfaceStyle({ top: insets.top, right: insets.right, bottom: insets.bottom }),
        zIndex: 20,
      };
  // The lane is the clamped axis, not the panel's: a target the native limits
  // pushed inward must render where `resolveDuoRail` placed it.
  const lanePadding = layout ? duoRailLanePadding(layout) : undefined;
  // A zero-height target means no confirmed interval: mount no controls rather
  // than an interactive column the resolver refused to place.
  const hasLane = layout === null || layout.first.height > 0;
  return (
    <GlassSurface
      testID={props.testID ?? "duo-edge-rail"}
      glassEffectStyle="regular"
      chrome="none"
      className={DUO_RAIL_CLASS_NAME}
      fallbackClassName="bg-glass-surface"
      style={surfaceStyle}
    >
      <View
        accessibilityRole="toolbar"
        accessibilityLabel={gt`Screen controls`}
        accessibilityElementsHidden={props.hidden}
        importantForAccessibility={props.hidden ? "no-hide-descendants" : "auto"}
        style={{ flex: 1 }}
      >
        <ScrollView
          automaticallyAdjustContentInsets={false}
          contentInsetAdjustmentBehavior="never"
          bounces={false}
          showsVerticalScrollIndicator={false}
          style={{ flex: 1 }}
          contentContainerStyle={{
            alignItems: "center",
            gap: DUO_RAIL_GAP,
            paddingTop: DUO_RAIL_HIT_SLOP,
            paddingBottom: DUO_RAIL_HIT_SLOP,
            ...lanePadding,
          }}
        >
          {hasLane ? props.children : null}
          {hasLane && layout?.footerInScroll && props.bottom ? (
            <DuoEdgeRailFoot testID="duo-edge-rail-bottom-inline">{props.bottom}</DuoEdgeRailFoot>
          ) : null}
        </ScrollView>
        {hasLane && props.bottom && !layout?.footerInScroll ? (
          <DuoEdgeRailFoot testID="duo-edge-rail-bottom" lane={lanePadding}>
            {props.bottom}
          </DuoEdgeRailFoot>
        ) : null}
      </View>
    </GlassSurface>
  );
}
