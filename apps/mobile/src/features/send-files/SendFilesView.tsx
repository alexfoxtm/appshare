import { View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { Button, type ButtonProps } from "../../components/ui/Button";
import { ScreenScrollView } from "../../components/ui/ScreenScrollView";

type Action = Pick<ButtonProps, "label" | "onPress" | "accessibilityLabel" | "disabled">;

export interface SendFilesViewProps {
  readonly title: string;
  readonly stateLine?: string;
  /** One line about a pick that could not take everything, or the file cap. */
  readonly notice?: { readonly text: string; readonly tone: "warning" | "error" };
  readonly guidance: readonly string[];
  readonly progress?: { readonly label: string; readonly percent: number };
  /** `quiet` for a way out (Cancel, Stop, Back): only a step forward is filled. */
  readonly primary: Action & { readonly quiet?: boolean };
  readonly secondary?: Action;
  readonly items: readonly {
    readonly id: string;
    readonly name: string;
    readonly detail: string;
    readonly action?: Action & { readonly accessibilityLabel: string };
  }[];
  readonly clearance: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
}

export function SendFilesView({
  title,
  stateLine,
  notice,
  guidance,
  progress,
  primary,
  secondary,
  items,
  clearance,
}: SendFilesViewProps) {
  const { quiet, ...main } = primary;
  return (
    <ScreenScrollView
      className="flex-1 bg-sheet"
      contentInsetAdjustmentBehavior="never"
      maintainVisibleContentPosition={{ minIndexForVisible: 0 }}
      contentContainerStyle={{
        width: "100%",
        maxWidth: 720,
        alignSelf: "center",
        paddingTop: clearance.top + 16,
        paddingBottom: clearance.bottom + 24,
        paddingLeft: clearance.left + 20,
        paddingRight: clearance.right + 20,
      }}
    >
      <View className="gap-4 pb-5">
        <AppText accessibilityRole="header" textRole="largeTitle" className="font-t3-bold">
          {title}
        </AppText>
        {stateLine || notice || guidance.length > 0 || progress ? (
          <View className="gap-2">
            {stateLine ? (
              <AppText textRole="headline" className="font-t3-medium">
                {stateLine}
              </AppText>
            ) : null}
            {notice ? (
              <AppText
                accessibilityLiveRegion="polite"
                textRole="body"
                className={
                  notice.tone === "error" ? "text-danger-foreground" : "text-foreground-muted"
                }
              >
                {notice.text}
              </AppText>
            ) : null}
            {progress ? (
              <View
                accessible
                accessibilityRole="progressbar"
                accessibilityLabel={progress.label}
                accessibilityValue={{ min: 0, max: 100, now: progress.percent }}
                className="h-1.5 overflow-hidden rounded-full bg-subtle-strong"
              >
                <View
                  className="h-full rounded-full bg-primary"
                  style={{ width: `${progress.percent}%` }}
                />
              </View>
            ) : null}
            {guidance.map((line) => (
              <AppText key={line} textRole="body" className="text-foreground-muted">
                {line}
              </AppText>
            ))}
          </View>
        ) : null}
        <View className="flex-row flex-wrap gap-3">
          <View className="grow shrink">
            <Button {...main} fullWidth tone={quiet ? "secondary" : "primary"} />
          </View>
          {secondary ? (
            <View className="grow shrink">
              <Button {...secondary} fullWidth tone="secondary" />
            </View>
          ) : null}
        </View>
      </View>
      {items.map(({ id, name, detail, action }) => (
        <View
          key={id}
          className="flex-row flex-wrap items-center gap-x-2 border-t border-border py-3"
        >
          <View className="grow shrink basis-48 gap-1">
            <AppText textRole="body" className="font-t3-medium">
              {name}
            </AppText>
            <AppText textRole="footnote" className="text-foreground-muted">
              {detail}
            </AppText>
          </View>
          {action ? (
            <View className="max-w-full">
              <Button {...action} tone="text" />
            </View>
          ) : null}
        </View>
      ))}
    </ScreenScrollView>
  );
}
