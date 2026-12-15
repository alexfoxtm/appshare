import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";

import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";

export type PairingStepState = "done" | "current" | "next";

/**
 * What the Find step may honestly claim. Request ownership (a native
 * attempt is in flight) is not progress: only a discovered Mac completes
 * Find, so starting, denied and failed all keep it current.
 */
export type PairingFindPhase = "starting" | "discovered" | "denied" | "failed";

/** Which of Find, Compare, Done is under way, from real discovery progress. */
export function pairingStepStates(find: PairingFindPhase): readonly PairingStepState[] {
  return find === "discovered" ? ["done", "current", "next"] : ["current", "next", "next"];
}

/**
 * One step of the Wi-Fi pairing flow: a numbered dot, its name and what to
 * do. State shows as text too ("Now", a checkmark), never as color alone.
 */
export function PairingStep(props: {
  readonly index: number;
  readonly count: number;
  readonly title: string;
  readonly detail: string;
  readonly state: PairingStepState;
  readonly last?: boolean;
  readonly children?: ReactNode;
}) {
  const gt = useGT();
  const stateText =
    props.state === "done" ? gt`Done` : props.state === "current" ? gt`Now` : gt`Next`;
  const on = props.state !== "next";
  return (
    <View className="flex-row gap-3">
      <View className="items-center">
        <View
          className={[
            "size-8 items-center justify-center rounded-full",
            on ? "bg-primary" : "border border-border bg-transparent",
          ].join(" ")}
        >
          {props.state === "done" ? (
            <SymbolView name="checkmark" size={14} tintColorClassName="accent-primary-foreground" />
          ) : (
            <Text
              className={[
                "font-t3-bold text-sm",
                on ? "text-primary-foreground" : "text-foreground-muted",
              ].join(" ")}
            >
              {String(props.index)}
            </Text>
          )}
        </View>
        {props.last ? null : <View className="mt-1 w-px flex-1 bg-border" />}
      </View>
      <View className="min-w-0 flex-1 gap-1 pb-4">
        <View
          accessible
          accessibilityRole="header"
          accessibilityLabel={`${gt`Step ${{ index: props.index }} of ${{ count: props.count }}`}: ${props.title}. ${stateText}.`}
          className="flex-row items-center gap-2"
        >
          <Text className="font-t3-bold text-foreground">{props.title}</Text>
          {props.state === "current" ? (
            <Text className="rounded-full bg-subtle px-2 text-xs font-t3-medium text-foreground">
              {stateText}
            </Text>
          ) : null}
        </View>
        <Text className="text-sm text-foreground-muted">{props.detail}</Text>
        {props.children}
      </View>
    </View>
  );
}
