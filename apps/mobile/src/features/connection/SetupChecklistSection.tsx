import { useGT } from "gt-react-native";
import { Platform, Pressable, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import type { HomeDiscoverySnapshot } from "../../connection/homeDiscovery";
import {
  deriveSetupChecklist,
  type LocalNetworkAccess,
  type SavedMacsReadState,
  type SetupStep,
  type SetupStepId,
  type SetupStepState,
} from "./setupChecklist";

export interface SetupChecklistFactsProps {
  readonly discovery: HomeDiscoverySnapshot | null;
  readonly localAccess: LocalNetworkAccess;
  readonly pairingAvailable: boolean;
  readonly savedState: SavedMacsReadState | null;
  readonly savedMacCount: number;
  readonly hasNetworkMac: boolean;
}

/**
 * Compact reachability/setup checklist for the Devices empty or unavailable
 * state. Pure render over facts the parent already knows: it starts no
 * discovery, polls nothing, prompts for nothing, and opens nothing by
 * itself. The only navigation it can offer is the existing AppShare Network
 * settings page, and only when the parent hands it that affordance.
 * Hidden when everything is ready.
 */
export function SetupChecklistSection(
  props: SetupChecklistFactsProps & { readonly onOpenNetworkSettings?: () => void },
) {
  const gt = useGT();
  const { steps, allReady } = deriveSetupChecklist(props);
  if (allReady) return null;

  const stateText: Record<SetupStepState, string> = {
    done: gt`Done`,
    pending: gt`Waiting`,
    blocked: gt`Needs action`,
  };

  return (
    <View
      accessibilityLabel={gt`Setup checklist`}
      className="gap-1 rounded-2xl border border-border-subtle bg-grouped-card px-4 py-3"
    >
      <Text accessibilityRole="header" className="font-t3-medium">
        {gt`Setup checklist`}
      </Text>
      {steps.map((step, index) => {
        const copy = rowCopy(gt, step, props);
        return (
          <SetupChecklistRow
            key={step.id}
            step={step}
            stateText={stateText[step.state]}
            detail={copy.detail}
            action={copy.action}
            separated={index > 0}
            networkAction={
              step.id === "network" && step.state !== "done" && props.onOpenNetworkSettings
                ? {
                    label: gt`AppShare Network`,
                    onPress: props.onOpenNetworkSettings,
                  }
                : null
            }
          />
        );
      })}
    </View>
  );
}

function rowCopy(
  gt: ReturnType<typeof useGT>,
  step: SetupStep,
  facts: SetupChecklistFactsProps,
): { readonly detail: string; readonly action: string | null } {
  switch (step.id satisfies SetupStepId) {
    case "macApp":
      if (step.state === "done") return { detail: gt`Your Mac is nearby.`, action: null };
      if (step.state === "blocked")
        return {
          detail: gt`This device can't search for nearby Macs.`,
          action: gt`Use AppShare Network instead.`,
        };
      return {
        detail: gt`We haven't seen your Mac yet.`,
        action: gt`On your Mac, open AppShare → Pair Device…`,
      };
    case "network":
      if (step.state === "done")
        return {
          detail: facts.hasNetworkMac
            ? gt`An AppShare Network Mac is saved.`
            : gt`Your network reaches nearby Macs.`,
          action: null,
        };
      if (step.state === "blocked")
        return {
          detail: gt`Nearby search isn't available and no network Mac is saved.`,
          action: gt`Connect AppShare Network in Settings.`,
        };
      return {
        detail: gt`Stay close to your Mac while you pair.`,
        action: gt`Join the same Wi-Fi as your Mac, or connect AppShare Network.`,
      };
    case "permission":
      if (step.state === "done") return { detail: gt`Allowed.`, action: null };
      if (step.state === "blocked") {
        // The denying signal names the actual missing thing: Android reports
        // the existing Nearby-devices state, while iOS reports a Bonjour
        // policy denial for Local Network access.
        if (facts.localAccess === "denied")
          return {
            detail: gt`Nearby devices access is blocked for AppShare.`,
            action: gt`Allow Nearby devices for AppShare in Settings.`,
          };
        return {
          detail: gt`Local Network access is blocked for AppShare.`,
          action: gt`Turn on Local Network for AppShare in Settings.`,
        };
      }
      return {
        detail: gt`Not checked yet.`,
        action:
          Platform.OS === "android"
            ? gt`Allow Nearby devices access when asked.`
            : gt`Allow Local Network access when asked.`,
      };
    case "savedMac":
      if (step.state === "done")
        return { detail: gt`A Mac is saved on this device.`, action: null };
      if (!facts.pairingAvailable)
        return {
          detail: gt`Pairing isn't available in this build.`,
          action: gt`Use a version of AppShare that supports pairing.`,
        };
      if (facts.savedState === "locked")
        return {
          detail: gt`Unlock this device to see saved Macs.`,
          action: gt`Unlock, then check this list again.`,
        };
      if (facts.savedState === "unavailable")
        return {
          detail: gt`Saved Macs aren’t available on this device.`,
          action: null,
        };
      if (facts.savedState !== "ready")
        return {
          detail: gt`Saved Macs couldn't be read.`,
          action: gt`Try again in a moment.`,
        };
      return {
        detail: gt`No Macs saved on this device yet.`,
        action: gt`Choose Add Mac to pair over Wi-Fi.`,
      };
  }
}

function SetupChecklistRow(props: {
  readonly step: SetupStep;
  readonly stateText: string;
  readonly detail: string;
  readonly action: string | null;
  readonly separated: boolean;
  readonly networkAction: { readonly label: string; readonly onPress: () => void } | null;
}) {
  // Icon and text both carry the state, so meaning never rides on color alone.
  const glyph: { readonly name: AppSymbolName; readonly tint?: string } =
    props.step.state === "done"
      ? { name: "checkmark.circle.fill" }
      : props.step.state === "blocked"
        ? { name: "exclamationmark.triangle", tint: "accent-danger" }
        : { name: "clock", tint: "accent-foreground-muted" };
  return (
    <View className={props.separated ? "border-t border-border-subtle pt-1" : undefined}>
      <View
        accessible
        accessibilityLabel={`${props.stateText}. ${props.detail}${props.action ? ` ${props.action}` : ""}`}
        accessibilityRole="text"
        accessibilityValue={{ text: props.stateText }}
      >
        <View className="flex-row items-center gap-2 py-1">
          <SymbolView
            name={glyph.name}
            size={15}
            {...(glyph.tint ? { tintColorClassName: glyph.tint } : {})}
          />
          <Text className="font-t3-medium">{props.stateText}</Text>
        </View>
        <Text textRole="footnote" className="text-foreground-muted">
          {props.detail}
          {props.action ? ` ${props.action}` : ""}
        </Text>
      </View>
      {props.networkAction ? (
        <Pressable
          accessibilityLabel={props.networkAction.label}
          accessibilityRole="button"
          onPress={props.networkAction.onPress}
          className="min-h-[44px] flex-row items-center active:opacity-60"
        >
          <Text className="font-t3-medium text-primary-text">{props.networkAction.label}</Text>
        </Pressable>
      ) : null}
    </View>
  );
}
