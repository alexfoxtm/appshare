import { msg, useMessages } from "gt-react-native";
import type { ReactNode } from "react";
import { Pressable, useWindowDimensions, View } from "react-native";
import {
  SafeAreaInsetsContext,
  useSafeAreaInsets,
  type EdgeInsets,
} from "react-native-safe-area-context";

import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import {
  useAppearancePreferences,
  useAndroidFloatingTabs,
} from "../settings/appearance/AppearancePreferencesProvider";
import {
  FLOATING_NAVIGATION,
  floatingNavigationBarWidth,
  floatingNavigationMaxHeight,
  floatingNavigationMetrics,
  type FloatingNavigationMetrics,
  MATERIAL_NAVIGATION_FAB_MARGIN,
  materialNavigationMetrics,
  type MaterialNavigationMetrics,
  NAVIGATION_RAIL_LABEL_LINE_HEIGHT,
  NAVIGATION_RAIL_WIDTH,
  navigationRailFits,
} from "./floatingNavigationMetrics";
import { LabelledHomeTabContext } from "./HomeTabsContext";
import { navigationChromeColors, type NavigationChromeColors } from "./navigationChromeColors";
import {
  isHomeTabDestination,
  ROOT_NAVIGATION_DESTINATIONS,
  type RootNavigationDestinationId,
} from "./navigationDestinations";

const LABEL_MIN_HEIGHT = 56;
const ADD_MAC = msg({ context: "navigation compose action, pair a new Mac" })`Add Mac`;
const MAIN_NAVIGATION = msg({
  context: "root navigation tab list, the app's main tabs",
})`Main navigation`;

export interface AndroidNavigationProps {
  readonly activeId: RootNavigationDestinationId | null;
  readonly onSelect: (id: RootNavigationDestinationId) => void;
  readonly onCompose: () => void;
  /** Pairing is available, so the compose action has something to open. */
  readonly canCompose: boolean;
}

interface NavigationItem {
  readonly id: RootNavigationDestinationId;
  readonly icon: AppSymbolName;
  readonly label: string;
}

/** Material chrome navigates only; the compose action lives in its own FAB. */
interface MaterialNavigationProps {
  readonly activeId: RootNavigationDestinationId | null;
  readonly onSelect: (id: RootNavigationDestinationId) => void;
  readonly insets: EdgeInsets;
}

type NavigationVariant = "floating" | "bar" | "rail";

function useNavigationItems(): readonly NavigationItem[] {
  const m = useMessages();
  return ROOT_NAVIGATION_DESTINATIONS.map((destination) => ({
    id: destination.id,
    icon: destination.icon,
    label: m(destination.label),
  }));
}

function NavigationItemView(props: {
  readonly item: NavigationItem;
  readonly active: boolean;
  readonly variant: NavigationVariant;
  readonly colors: NavigationChromeColors;
  readonly height: number;
  readonly scale: number;
  /** Overrides the height rule when the owner already knows it compacted. */
  readonly labelled?: boolean;
  readonly onPress: () => void;
}) {
  const rail = props.variant === "rail";
  const indicatorHeight = rail ? 32 : Math.max(24, Math.min(28, props.height - 22));
  const tint = props.active ? props.colors.selectedColor : props.colors.unselectedColor;
  // A destination squeezed to its 48dp floor keeps its icon only; the item
  // still has an accessibility label, so nothing is lost for TalkBack.
  const showLabel = props.labelled ?? props.height >= LABEL_MIN_HEIGHT;
  return (
    <Pressable
      accessibilityRole="tab"
      accessibilityLabel={props.item.label}
      accessibilityState={{ selected: props.active }}
      onPress={props.onPress}
      testID={`navigation-destination-${props.item.id}`}
      style={{
        flex: 1,
        minHeight: 48,
        alignItems: "center",
        justifyContent: "center",
        gap: 3,
        paddingHorizontal: rail ? 6 : 0,
        paddingVertical: 4,
      }}
    >
      <View
        style={{
          height: indicatorHeight,
          minWidth: rail ? 56 : 40,
          paddingHorizontal: 8,
          borderRadius: indicatorHeight / 2,
          alignItems: "center",
          justifyContent: "center",
          backgroundColor: props.active ? props.colors.indicatorColor : "transparent",
        }}
      >
        <SymbolView name={props.item.icon} size={rail ? 24 : 22} tintColor={tint} />
      </View>
      {showLabel ? (
        <Text
          numberOfLines={1}
          style={{
            fontSize: Math.round((rail ? 12 : 11) * props.scale),
            lineHeight: Math.round((rail ? NAVIGATION_RAIL_LABEL_LINE_HEIGHT : 14) * props.scale),
            color: tint,
          }}
        >
          {props.item.label}
        </Text>
      ) : null}
    </Pressable>
  );
}

/**
 * One UI: a floating pill over the page with the compose button beside it, or
 * above it when the row cannot hold four touch targets. The row is absolutely
 * positioned so content scrolls beneath it.
 */
function OneUiFloatingNavigation(
  props: AndroidNavigationProps & {
    readonly insets: EdgeInsets;
    readonly metrics: FloatingNavigationMetrics;
  },
) {
  const items = useNavigationItems();
  const m = useMessages();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const colors = navigationChromeColors(themeVariables, "floating");
  const { metrics } = props;
  const compose = props.canCompose ? (
    <Pressable
      testID="navigation-compose"
      accessibilityRole="button"
      accessibilityLabel={m(ADD_MAC)}
      onPress={props.onCompose}
      style={{
        width: metrics.composeSize,
        height: metrics.composeSize,
        borderRadius: metrics.composeSize / 2,
        alignItems: "center",
        justifyContent: "center",
        backgroundColor: themeVariables["--color-primary"],
        elevation: FLOATING_NAVIGATION.shadow,
        ...(metrics.stacked ? { alignSelf: "flex-end" as const } : {}),
      }}
    >
      <SymbolView
        name="plus"
        size={Math.min(Math.round(26 * scale), Math.round(metrics.composeSize / 2))}
        tintColor={themeVariables["--color-primary-foreground"]}
      />
    </Pressable>
  ) : null;
  return (
    <View
      testID="one-ui-navigation"
      pointerEvents="box-none"
      style={{
        position: "absolute",
        left: Math.max(props.insets.left, FLOATING_NAVIGATION.edge),
        right: Math.max(props.insets.right, 0),
        bottom: props.insets.bottom + FLOATING_NAVIGATION.bottom,
        alignItems: "flex-start",
      }}
    >
      <View
        testID="one-ui-actions"
        style={{
          // Reversed so the compose button stays above the pill without
          // changing its slot in the tree when the row changes direction.
          flexDirection: metrics.stacked ? "column-reverse" : "row",
          alignItems: metrics.stacked ? "stretch" : "center",
          gap: metrics.gap,
        }}
      >
        <View
          testID="one-ui-pill"
          accessibilityRole="tablist"
          accessibilityLabel={m(MAIN_NAVIGATION)}
          style={{
            width: metrics.pillWidth,
            height: metrics.height,
            flexDirection: "row",
            alignItems: "center",
            paddingHorizontal: metrics.pillPadding,
            borderRadius: metrics.height / 2,
            borderWidth: 1,
            borderColor: themeVariables["--color-border"],
            backgroundColor: colors.containerColor,
            elevation: FLOATING_NAVIGATION.shadow,
          }}
        >
          {items.map((item) => (
            <NavigationItemView
              key={item.id}
              item={item}
              active={props.activeId === item.id}
              variant="floating"
              colors={colors}
              height={metrics.height}
              scale={scale}
              onPress={() => props.onSelect(item.id)}
            />
          ))}
        </View>
        {compose}
      </View>
    </View>
  );
}

function MaterialBottomNavigation(
  props: MaterialNavigationProps & { readonly metrics: MaterialNavigationMetrics },
) {
  const items = useNavigationItems();
  const m = useMessages();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const colors = navigationChromeColors(themeVariables, "bar");
  return (
    <View
      testID="material-navigation-bar"
      accessibilityRole="tablist"
      accessibilityLabel={m(MAIN_NAVIGATION)}
      style={{
        flexDirection: "row",
        backgroundColor: colors.containerColor,
        borderTopWidth: 1,
        borderTopColor: themeVariables["--color-border"],
        paddingTop: props.metrics.paddingTop,
        paddingBottom: props.insets.bottom,
        paddingLeft: props.insets.left,
        paddingRight: props.insets.right,
      }}
    >
      {items.map((item) => (
        <NavigationItemView
          key={item.id}
          item={item}
          active={props.activeId === item.id}
          variant="bar"
          colors={colors}
          height={props.metrics.itemHeight}
          scale={scale}
          labelled={!props.metrics.compact}
          onPress={() => props.onSelect(item.id)}
        />
      ))}
    </View>
  );
}

function MaterialNavigationRail(props: MaterialNavigationProps) {
  const items = useNavigationItems();
  const m = useMessages();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const colors = navigationChromeColors(themeVariables, "rail");
  return (
    <View
      testID="material-navigation-rail"
      accessibilityRole="tablist"
      accessibilityLabel={m(MAIN_NAVIGATION)}
      style={{
        minWidth: NAVIGATION_RAIL_WIDTH + props.insets.left,
        maxWidth: 120 + props.insets.left,
        alignItems: "stretch",
        gap: 12,
        backgroundColor: colors.containerColor,
        borderRightWidth: 1,
        borderRightColor: themeVariables["--color-border"],
        paddingTop: props.insets.top + 16,
        paddingBottom: props.insets.bottom + 16,
        paddingLeft: props.insets.left,
      }}
    >
      {items.map((item) => (
        <View key={item.id}>
          <NavigationItemView
            item={item}
            active={props.activeId === item.id}
            variant="rail"
            colors={colors}
            height={64}
            scale={scale}
            onPress={() => props.onSelect(item.id)}
          />
        </View>
      ))}
    </View>
  );
}

function MaterialExtendedFab(props: {
  readonly size: number;
  readonly bottom: number;
  readonly onPress: () => void;
}) {
  const m = useMessages();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const insets = useSafeAreaInsets();
  return (
    <Pressable
      testID="material-extended-fab"
      accessibilityRole="button"
      accessibilityLabel={m(ADD_MAC)}
      onPress={props.onPress}
      style={{
        position: "absolute",
        right: insets.right + MATERIAL_NAVIGATION_FAB_MARGIN,
        bottom: props.bottom,
        height: props.size,
        flexDirection: "row",
        alignItems: "center",
        gap: 8,
        paddingHorizontal: 20,
        borderRadius: 16,
        backgroundColor: themeVariables["--color-primary"],
        elevation: 6,
      }}
    >
      <SymbolView
        name="plus"
        size={Math.min(Math.round(22 * scale), Math.round(props.size / 2))}
        tintColor={themeVariables["--color-primary-foreground"]}
      />
      <Text
        style={{
          fontSize: Math.round(14 * scale),
          color: themeVariables["--color-primary-foreground"],
        }}
      >
        {m(ADD_MAC)}
      </Text>
    </Pressable>
  );
}

/**
 * The shared navigation surface around the root stack: the stack keeps its
 * slot, so route, style and short-window changes never remount a screen. One
 * UI floats a compacting pill with one compose button; Material uses a bar,
 * a wide-screen rail and an extended FAB.
 */
export function AndroidNavigationSurface(
  props: AndroidNavigationProps & { readonly visible: boolean; readonly children: ReactNode },
) {
  const floatingTabs = useAndroidFloatingTabs();
  const { width, height, fontScale, scale: density } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { scale, fabSize } = useAndroidControlSizing();
  const preferredLayout = resolveAndroidNavigationLayout(
    width,
    floatingTabs ? "one-ui" : "material",
  );
  // A rail that cannot show four labelled destinations in a short split gives
  // way to the bottom bar, which keeps every target reachable.
  const layout =
    preferredLayout === "material-rail" &&
    !navigationRailFits({
      count: ROOT_NAVIGATION_DESTINATIONS.length,
      scale,
      fontScale,
      density,
      height,
      topInset: insets.top,
      bottomInset: insets.bottom,
    })
      ? "material-bar"
      : preferredLayout;
  const rail = props.visible && layout === "material-rail";
  const bar = props.visible && layout === "material-bar";
  const pill =
    props.visible && layout === "one-ui-floating"
      ? floatingNavigationMetrics({
          count: ROOT_NAVIGATION_DESTINATIONS.length,
          scale,
          fabSize,
          paneWidth: floatingNavigationBarWidth(width, insets.left, insets.right),
          maxHeight: floatingNavigationMaxHeight({
            height,
            topInset: insets.top,
            bottomInset: insets.bottom,
          }),
        })
      : null;
  const fab = props.visible && layout !== "one-ui-floating" && props.canCompose;
  const material = materialNavigationMetrics({
    height,
    topInset: insets.top,
    bottomInset: insets.bottom,
    scale,
    fabSize,
  });
  const labelled = rail || (bar && !material.compact) || (pill && pill.height >= LABEL_MIN_HEIGHT);
  const labelledTab =
    labelled && props.activeId && isHomeTabDestination(props.activeId) ? props.activeId : null;
  return (
    <View style={{ flex: 1, flexDirection: rail ? "row" : "column" }}>
      {rail ? (
        <MaterialNavigationRail
          activeId={props.activeId}
          onSelect={props.onSelect}
          insets={insets}
        />
      ) : null}
      <View style={{ flex: 1 }}>
        {/* The rail already pads itself by the left cutout, so the page beside it
            must not charge the same inset again. Always provide the context so
            turning the rail on or off re-renders consumers instead of remounting
            the screens below. */}
        <SafeAreaInsetsContext value={rail ? { ...insets, left: 0 } : insets}>
          <LabelledHomeTabContext value={labelledTab}>{props.children}</LabelledHomeTabContext>
        </SafeAreaInsetsContext>
        {fab ? (
          <MaterialExtendedFab
            size={bar ? material.fabSize : fabSize}
            bottom={bar ? material.fabBottom : insets.bottom + MATERIAL_NAVIGATION_FAB_MARGIN}
            onPress={props.onCompose}
          />
        ) : null}
      </View>
      {bar ? (
        <MaterialBottomNavigation
          activeId={props.activeId}
          onSelect={props.onSelect}
          insets={insets}
          metrics={material}
        />
      ) : null}
      {pill ? (
        <OneUiFloatingNavigation
          metrics={pill}
          activeId={props.activeId}
          canCompose={props.canCompose}
          onCompose={props.onCompose}
          onSelect={props.onSelect}
          insets={insets}
        />
      ) : null}
    </View>
  );
}
