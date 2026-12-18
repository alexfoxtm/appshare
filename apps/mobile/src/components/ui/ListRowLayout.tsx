import type { ReactNode } from "react";
import { Platform, View } from "react-native";

import { cn } from "../../lib/cn";
import { MOBILE_LIST_TEXT_COLUMN } from "../../lib/designTokens";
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
  const onDark = tone === "onDark";
  const secondaryText = onDark ? "text-white/60" : "text-foreground-muted";
  return (
    <View
      className={cn(
        "min-h-14 flex-row items-center gap-3 py-3 pr-4",
        description && "min-h-18",
        disabled && "opacity-45",
      )}
    >
      {icon ? (
        <View
          className="absolute inset-y-0 w-6 items-center justify-center"
          style={{ left: MOBILE_LIST_TEXT_COLUMN.inset }}
        >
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
        <View
          className="absolute inset-y-0 w-6 items-center justify-center"
          style={{ left: MOBILE_LIST_TEXT_COLUMN.inset }}
        >
          {leading}
        </View>
      ) : null}
      <View
        testID="list-row-text-column"
        className="min-w-0 flex-1 gap-1"
        style={{ paddingLeft: MOBILE_LIST_TEXT_COLUMN.rail }}
      >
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
        {detail ? (
          <AppText
            textRole="footnote"
            className={secondaryText}
            numberOfLines={1}
            ellipsizeMode="middle"
          >
            {detail}
          </AppText>
        ) : null}
      </View>
      {accessory}
    </View>
  );
}
