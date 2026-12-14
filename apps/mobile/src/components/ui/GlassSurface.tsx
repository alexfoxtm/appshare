import { GlassView, isGlassEffectAPIAvailable } from "expo-glass-effect";
import type { ReactNode, Ref } from "react";
import {
  Platform,
  View,
  type ColorValue,
  type ViewInstance,
  type ViewProps,
  type ViewStyle,
} from "react-native";
import { withUniwind } from "uniwind";

import { MOBILE_SHAPE } from "../../lib/designTokens";
import { cn } from "../../lib/cn";
import { themeColorWithAlpha } from "../../lib/mobileTheme";
import { useAppearancePreferences } from "../../features/settings/appearance/AppearancePreferencesProvider";
import { GlassBackdrop } from "./GlassBackdrop";

// Explicit mappings keep the native glassEffectStyle enum out of style-array conversion.
const ThemedGlassView = withUniwind(GlassView, {
  style: { fromClassName: "className" },
  tintColor: { fromClassName: "tintColorClassName", styleProperty: "accentColor" },
});

interface GlassSurfaceProps extends ViewProps {
  readonly ref?: Ref<ViewInstance>;
  readonly children: ReactNode;
  readonly glassEffectStyle?: "clear" | "regular" | "none";
  // null leaves UIKit's material untinted instead of applying the theme tint.
  readonly tintColor?: ColorValue | null;
  readonly tintColorClassName?: string;
  readonly chrome?: "default" | "none";
  readonly opaque?: boolean;
  readonly fallbackColor?: ColorValue;
  readonly fallbackClassName?: string;
  /**
   * Forces the native material scheme. Defaults to the app appearance; the
   * always-dark Mirror chrome passes "dark" so glass never follows a light
   * theme into the light.
   */
  readonly colorScheme?: "dark" | "light";
}

export function GlassSurface({
  ref,
  children,
  glassEffectStyle = "regular",
  chrome = "default",
  opaque = false,
  tintColor,
  tintColorClassName,
  fallbackColor,
  fallbackClassName,
  colorScheme,
  className,
  style,
  ...props
}: GlassSurfaceProps) {
  const { themeAppearance, themeVariables } = useAppearancePreferences();
  const isDarkMode = themeAppearance === "dark";
  const supportsGlass = !opaque && Platform.OS === "ios" && isGlassEffectAPIAvailable();
  const hasShadow = chrome !== "none" && Platform.OS !== "android";
  const surfaceStyle: ViewStyle = {
    borderRadius: MOBILE_SHAPE.glass,
    overflow: "hidden",
    shadowColor: hasShadow ? "#000000" : "transparent",
    shadowOpacity: hasShadow ? (isDarkMode ? 0.22 : 0.08) : 0,
    shadowRadius: hasShadow ? 28 : 0,
    shadowOffset: { width: 0, height: hasShadow ? 14 : 0 },
    elevation: hasShadow ? 12 : 0,
  };

  if (supportsGlass) {
    return (
      <ThemedGlassView
        {...props}
        ref={ref}
        className={cn(
          chrome === "none"
            ? "border-0 border-transparent bg-transparent"
            : "border border-border bg-glass-surface",
          className,
        )}
        glassEffectStyle={glassEffectStyle}
        tintColor={tintColor == null ? undefined : String(tintColor)}
        tintColorClassName={
          tintColorClassName ?? (tintColor === undefined ? "accent-glass-tint" : undefined)
        }
        colorScheme={colorScheme ?? (isDarkMode ? "dark" : "light")}
        style={[surfaceStyle, style]}
      >
        {children}
      </ThemedGlassView>
    );
  }

  return (
    <View
      {...props}
      ref={ref}
      className={cn(
        chrome === "none" ? "border-0 border-transparent" : "border border-border",
        fallbackClassName,
        className,
      )}
      style={[
        surfaceStyle,
        opaque && {
          backgroundColor: themeColorWithAlpha(themeVariables["--color-glass-fallback"], 1),
          ...(chrome !== "none" && { borderColor: themeVariables["--color-foreground"] }),
        },
        style,
      ]}
    >
      {opaque ? null : <GlassBackdrop fallbackColor={fallbackColor} />}
      {children}
    </View>
  );
}
