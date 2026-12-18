import { MOBILE_LIST_TEXT_COLUMN, MOBILE_SHAPE } from "../../lib/designTokens";
import type { ReactNode } from "react";
import { Platform, View } from "react-native";

import { cn } from "../../lib/cn";
import { AppText as Text } from "./AppText";

export function ListSection(props: {
  readonly title?: string;
  readonly titleAccessibilityRole?: "header";
  readonly titleIcon?: ReactNode;
  readonly trailing?: ReactNode;
  readonly children: ReactNode;
  readonly footer?: string;
  readonly footerAccessibilityLiveRegion?: "polite" | "assertive";
}) {
  return (
    <View className="gap-2">
      {props.title ? (
        <View className="flex-row items-center justify-between gap-3">
          <View
            className={cn(
              "min-w-0 flex-1 flex-row items-center gap-2",
              MOBILE_LIST_TEXT_COLUMN.className,
            )}
          >
            {props.titleIcon}
            <Text
              accessibilityRole={props.titleAccessibilityRole}
              textRole="footnote"
              className="shrink font-t3-medium text-foreground-muted"
            >
              {props.title}
            </Text>
          </View>
          {props.trailing}
        </View>
      ) : null}
      <View
        className="overflow-hidden border-continuous bg-grouped-card"
        style={{
          borderRadius:
            Platform.OS === "android" ? MOBILE_SHAPE.group.android : MOBILE_SHAPE.group.ios,
        }}
      >
        {props.children}
      </View>
      {props.footer ? (
        <Text
          accessibilityLiveRegion={props.footerAccessibilityLiveRegion}
          textRole="footnote"
          className={cn(MOBILE_LIST_TEXT_COLUMN.className, "text-foreground-muted")}
        >
          {props.footer}
        </Text>
      ) : null}
    </View>
  );
}
