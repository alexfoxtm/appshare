import type { ComponentProps, ReactNode } from "react";
import { Platform, Pressable, View } from "react-native";
import { GestureDetector } from "react-native-gesture-handler";

import { cn } from "../../lib/cn";
import { useHoverGesture } from "../../lib/useHoverGesture";

export function RowPressable({
  children,
  className,
  interactionClassName = "bg-row-hover",
  interactionOpacity = 1,
  ...props
}: Omit<ComponentProps<typeof Pressable>, "children"> & {
  readonly children: ReactNode;
  readonly interactionClassName?: string;
  readonly interactionOpacity?: number;
}) {
  const { hovered, hoverGesture } = useHoverGesture(props.disabled ?? false);
  return (
    <GestureDetector gesture={hoverGesture}>
      <Pressable
        android_ripple={Platform.OS === "android" ? { borderless: false } : undefined}
        pressRetentionOffset={0}
        {...props}
        className={cn("relative overflow-hidden", className)}
      >
        {({ pressed }) => {
          const touchPressed = Platform.OS === "ios" && pressed;
          return (
            <>
              <View
                pointerEvents="none"
                className={cn(
                  "absolute inset-0",
                  touchPressed ? "bg-foreground/12" : interactionClassName,
                )}
                style={{
                  opacity: !props.disabled && (hovered || touchPressed) ? interactionOpacity : 0,
                }}
              />
              {children}
            </>
          );
        }}
      </Pressable>
    </GestureDetector>
  );
}
