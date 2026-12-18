import { requireNativeView, requireOptionalNativeModule } from "expo";
import { Platform, View, type ViewProps } from "react-native";

/** iOS container types that speak a parent label without merging its children. */
export type AccessibilityContainerType = "landmark" | "semanticGroup" | "list" | "none";

export interface AccessibilityRegionProps extends ViewProps {
  readonly accessibilityContainerType?: AccessibilityContainerType | undefined;
}

function resolveAccessibilityRegion() {
  if (Platform.OS !== "ios") return null;
  try {
    const module = requireOptionalNativeModule<{
      readonly ViewPrototypes?: { readonly T3NativeControls_AccessibilityRegion?: unknown };
    }>("T3NativeControls");
    if (!module?.ViewPrototypes?.T3NativeControls_AccessibilityRegion) return null;
    return requireNativeView<AccessibilityRegionProps>("T3NativeControls", "AccessibilityRegion");
  } catch {
    return null;
  }
}

const AccessibilityRegionView = resolveAccessibilityRegion();

/**
 * A region root. On iOS the native view sets `accessibilityContainerType`, so
 * VoiceOver reads its label on entry and still reaches every child. Elsewhere,
 * or in an older binary, a plain View keeps the label and the children.
 */
export function AccessibilityRegion(props: AccessibilityRegionProps) {
  const { accessibilityContainerType, ...viewProps } = props;
  if (AccessibilityRegionView) {
    return (
      <AccessibilityRegionView
        {...viewProps}
        accessibilityContainerType={accessibilityContainerType}
      />
    );
  }
  return (
    <View
      {...viewProps}
      accessible={false}
      accessibilityRole="header"
      importantForAccessibility="yes"
    />
  );
}
