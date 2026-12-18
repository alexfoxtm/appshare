import type { ReactNode } from "react";
import { Platform, useWindowDimensions, View } from "react-native";

import { cn } from "../../lib/cn";
import { AppText } from "./AppText";
import { SymbolView, type AppSymbolName } from "./AppSymbol";

export interface ListRowContentProps {
  readonly icon?: AppSymbolName;
  /** Drawn in the icon column for marks a single symbol can't express. */
  readonly leading?: ReactNode;
  readonly label: string;
  /** Marks the label as a state heading, and optionally announces it when it changes. */
  readonly labelAccessibilityRole?: "header";
  readonly labelAccessibilityLiveRegion?: "polite" | "assertive";
  readonly description?: string;
  readonly detail?: string;
  /** Rich secondary content under the description, such as scores with emphasized values. */
  readonly meta?: ReactNode;
  readonly disabled?: boolean;
}

export function ListRowLayout({
  icon,
  leading,
  label,
  labelAccessibilityRole,
  labelAccessibilityLiveRegion,
  description,
  detail,
  meta,
  disabled,
  accessory,
  tone = "default",
}: ListRowContentProps & {
  readonly accessory?: ReactNode;
  readonly tone?: "default" | "danger" | "onDark";
}) {
  const { fontScale } = useWindowDimensions();
  const stackDetail = fontScale >= 1.5;
  const onDark = tone === "onDark";
  const secondaryText = onDark ? "text-white/60" : "text-foreground-muted";
  return (
    <View
      className={cn(
        "min-h-14 flex-row items-center gap-3 px-4 py-3",
        description && "min-h-18",
        disabled && "opacity-45",
      )}
    >
      {icon ? (
        <View className="size-6 items-center justify-center">
          <SymbolView
            name={icon}
            size={Platform.OS === "android" ? 24 : 22}
            tintColorClassName={
              onDark
                ? "accent-white/75"
                : tone === "danger"
                  ? "accent-danger-foreground"
                  : "accent-icon"
            }
            type="monochrome"
            weight="regular"
          />
        </View>
      ) : leading ? (
        <View className="size-6 items-center justify-center">{leading}</View>
      ) : null}
      <View className="min-w-0 flex-1 gap-1">
        <AppText
          accessibilityRole={labelAccessibilityRole}
          accessibilityLiveRegion={labelAccessibilityLiveRegion}
          textRole="body"
          className={
            onDark ? "text-white" : tone === "danger" ? "text-danger-foreground" : "text-foreground"
          }
        >
          {label}
        </AppText>
        {description ? (
          <AppText textRole="footnote" className={secondaryText}>
            {description}
          </AppText>
        ) : null}
        {meta}
        {detail && stackDetail ? (
          <AppText textRole="footnote" className={secondaryText}>
            {detail}
          </AppText>
        ) : null}
      </View>
      {detail && !stackDetail ? (
        <AppText
          textRole="footnote"
          className={cn("max-w-[40%] shrink text-right", secondaryText)}
          numberOfLines={1}
          ellipsizeMode="middle"
        >
          {detail}
        </AppText>
      ) : null}
      {accessory}
    </View>
  );
}
