/**
 * The Duo rail's one shell. Every Duo screen - Devices, Settings, Terminal,
 * Sheets and Mirror - draws through it, so the flush panel, the confirmed lane
 * and the pinned foot cannot differ between screens. Geometry comes from the
 * shared resolution in `lib/duoRail`; this component adds none.
 */

import type { ReactNode } from "react";
import { ScrollView, View, type ViewStyle } from "react-native";

import {
  DUO_RAIL_CLASS_NAME,
  DUO_RAIL_DIVIDER_HEIGHT,
  DUO_RAIL_DIVIDER_WIDTH,
  DUO_RAIL_GAP,
  DUO_RAIL_HIT_SLOP,
  duoRailLanePadding,
  duoRailPanelStyle,
  duoRailSurfaceStyle,
  type DuoRailInsets,
  type DuoRailLayout,
} from "../../lib/duoRail";
import { GlassSurface } from "./GlassSurface";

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
 * The shared rail shell: the flush right band, its scrolling control lane and
 * the pinned foot.
 */
export function DuoRailSurface(props: {
  /** The shared resolution, or null before the owner is known (insets-only shell). */
  readonly layout: DuoRailLayout | null;
  readonly children: ReactNode;
  /** A control pinned above the scrolling lane, directly under the status pill. */
  readonly top?: ReactNode;
  /** Extra layout for the scrolling lane's content, e.g. anchoring it at the foot. */
  readonly contentStyle?: ViewStyle;
  readonly bottom?: ReactNode;
  /** The presenting screen is covered by a modal, so its controls leave the a11y tree. */
  readonly hidden?: boolean;
  readonly testID?: string;
  readonly accessibilityLabel: string;
  /** How far the column is scrolled, for menus anchored to what is drawn. */
  readonly onScrollOffset?: (offset: number) => void;
  readonly bottomTestID?: string;
  readonly bottomInlineTestID?: string;
  readonly zIndex?: number;
  /** Safe area for the insets-only shell, when the owner is not known yet. */
  readonly fallbackInsets?: DuoRailInsets;
}) {
  const layout = props.layout;
  const elevation = props.zIndex === undefined ? {} : { zIndex: props.zIndex };
  const fallback = props.fallbackInsets ?? { top: 0, right: 0, bottom: 0, left: 0 };
  const surfaceStyle = layout
    ? { ...duoRailPanelStyle(layout), ...elevation }
    : {
        ...duoRailSurfaceStyle({
          top: fallback.top,
          right: fallback.right,
          bottom: fallback.bottom,
        }),
        ...elevation,
      };
  // The lane is the clamped axis, not the panel's: a target the native limits
  // pushed inward must render where `resolveDuoRail` placed it.
  const lanePadding = layout ? duoRailLanePadding(layout) : undefined;
  // A zero-height target means no confirmed interval: mount no controls rather
  // than an interactive column the resolver refused to place.
  const hasLane = layout === null || layout.first.height > 0;
  const onScrollOffset = props.onScrollOffset;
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
        accessibilityLabel={props.accessibilityLabel}
        accessibilityElementsHidden={props.hidden}
        importantForAccessibility={props.hidden ? "no-hide-descendants" : "auto"}
        style={{ flex: 1 }}
      >
        {hasLane && props.top ? (
          <View
            style={{
              alignItems: "center",
              paddingTop: DUO_RAIL_HIT_SLOP,
              ...lanePadding,
            }}
          >
            {props.top}
          </View>
        ) : null}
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
            ...props.contentStyle,
          }}
          {...(onScrollOffset === undefined
            ? {}
            : {
                scrollEventThrottle: 16,
                onScroll: (event) => onScrollOffset(event.nativeEvent.contentOffset.y),
              })}
        >
          {hasLane ? props.children : null}
          {hasLane && layout?.footerInScroll && props.bottom ? (
            <DuoEdgeRailFoot testID={props.bottomInlineTestID ?? "duo-edge-rail-bottom-inline"}>
              {props.bottom}
            </DuoEdgeRailFoot>
          ) : null}
        </ScrollView>
        {hasLane && props.bottom && !layout?.footerInScroll ? (
          <DuoEdgeRailFoot testID={props.bottomTestID ?? "duo-edge-rail-bottom"} lane={lanePadding}>
            {props.bottom}
          </DuoEdgeRailFoot>
        ) : null}
      </View>
    </GlassSurface>
  );
}
