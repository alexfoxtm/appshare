import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { Platform, Pressable, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import {
  DUO_RAIL_BUTTON_SIZE,
  DUO_RAIL_COLUMN_WIDTH,
  DUO_RAIL_HIT_SLOP,
  duoRailWidth,
  resolveDuoRailForOwner,
  type DuoRailLayout,
} from "../../lib/duoRail";
import { NATIVE_LIQUID_GLASS_SUPPORTED } from "../../native/native-glass";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { SymbolView, type AppSymbolName } from "./AppSymbol";
import { GlassSurface } from "./GlassSurface";
import { DuoRailSurface } from "./DuoRailSurface";

export { DuoEdgeRailDivider } from "./DuoRailSurface";

/** The rail's button column, as on the Mirror screen. */
export const DUO_EDGE_RAIL_WIDTH = DUO_RAIL_COLUMN_WIDTH;

/**
 * True on an iPhone Duo, where every screen puts its controls on one flush
 * right-edge rail instead of a top bar or corner buttons. The hinge decides,
 * never the idiom: it stays true in every posture, including the folded cover.
 */
export function useDuoEdgeRail(): boolean {
  const metrics = useNativeLayoutMetrics();
  return Platform.OS === "ios" && metrics?.hasHinge === true;
}

/** The keyboard's top edge in owner points, or undefined when it is hidden. */
function keyboardTop(ownerHeight: number, keyboardHeight: number | undefined) {
  return keyboardHeight !== undefined && keyboardHeight > 0
    ? Math.max(0, ownerHeight - keyboardHeight)
    : undefined;
}

/** The bounds the rail fills: an explicit presentation, else the native window. */
function railOwner(
  metrics: ReturnType<typeof useNativeLayoutMetrics>,
  bounds?: { readonly width: number; readonly height: number },
) {
  if (bounds) return bounds;
  return metrics && Number.isFinite(metrics.width) && Number.isFinite(metrics.height)
    ? { width: metrics.width, height: metrics.height }
    : null;
}

/**
 * The one Duo rail resolution every screen shares: the owner's bounds and safe
 * area with the native limits and reserved frames observed inside them. Pass
 * the same `keyboardHeight` the rail renders with; the confirmed viewport
 * depends on it.
 */
export function useDuoRailLayout(options?: {
  /** Owner bounds when they differ from the window, as in a sheet. */
  readonly bounds?: { readonly width: number; readonly height: number };
  readonly keyboardHeight?: number;
  /** Visual size of the scrolling targets: 44 standard. */
  readonly targetSize?: number;
  /** Visual size of the pinned footer target. Omit when no footer renders. */
  readonly footerSize?: number;
  readonly gap?: number;
}): DuoRailLayout | null {
  const insets = useSafeAreaInsets();
  const metrics = useNativeLayoutMetrics();
  const owner = railOwner(metrics, options?.bounds);
  if (!owner) return null;
  return resolveDuoRailForOwner({
    metrics,
    insets,
    owner,
    keyboardTop: keyboardTop(owner.height, options?.keyboardHeight),
    ...(options?.targetSize !== undefined ? { targetSize: options.targetSize } : {}),
    ...(options?.footerSize !== undefined ? { footerSize: options.footerSize } : {}),
    ...(options?.gap !== undefined ? { gap: options.gap } : {}),
  });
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
  const layout = useDuoRailLayout({
    ...(bounds ? { bounds } : {}),
    ...(keyboardHeight !== undefined ? { keyboardHeight } : {}),
    targetSize: DUO_RAIL_BUTTON_SIZE,
  });
  if (!duo) return 0;
  return layout ? layout.contentReservation : duoRailWidth(insets.right);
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
  const content =
    props.children ??
    (props.icon ? (
      <SymbolView
        name={props.icon}
        size={22}
        tintColorClassName={props.selected ? "accent-primary-text" : "accent-foreground"}
      />
    ) : null);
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
      {NATIVE_LIQUID_GLASS_SUPPORTED ? (
        // The system draws the circle, its press highlight and the selected
        // tint; nothing here paints a background of its own.
        <GlassSurface
          glassEffectStyle="regular"
          interactive
          tintColor={null}
          {...(props.selected ? { tintColorClassName: "accent-primary" } : {})}
          style={{
            width: DUO_RAIL_BUTTON_SIZE,
            height: DUO_RAIL_BUTTON_SIZE,
            borderRadius: DUO_RAIL_BUTTON_SIZE / 2,
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          {content}
        </GlassSurface>
      ) : (
        <View
          className={props.selected ? "rounded-xl bg-subtle-strong" : undefined}
          style={{
            width: DUO_RAIL_BUTTON_SIZE,
            height: DUO_RAIL_BUTTON_SIZE,
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          {content}
        </View>
      )}
    </Pressable>
  );
}

/**
 * The Duo's edge rail: the shared shell around the screen's controls. The
 * panel is the flush right band, its targets center on the band's axis, and
 * the pinned foot sits on the last confirmed edge above the safe area or
 * keyboard.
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
  const layout = useDuoRailLayout({
    ...(props.bounds ? { bounds: props.bounds } : {}),
    ...(props.keyboardHeight !== undefined ? { keyboardHeight: props.keyboardHeight } : {}),
    targetSize: DUO_RAIL_BUTTON_SIZE,
    ...(props.bottom ? { footerSize: DUO_RAIL_BUTTON_SIZE } : {}),
  });
  return (
    <DuoRailSurface
      layout={layout}
      fallbackInsets={insets}
      testID={props.testID}
      hidden={props.hidden}
      accessibilityLabel={gt`Screen controls`}
      bottom={props.bottom}
      zIndex={20}
    >
      {props.children}
    </DuoRailSurface>
  );
}
