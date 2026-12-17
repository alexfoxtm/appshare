/**
 * The Mirror stage's compact link-health pill: one glass row over the
 * picture with the health word and only the measured numbers. It draws
 * nothing when there is no live picture, and never adds a probe: every value
 * comes from facts the stage already holds (see `mirrorLinkHealth.ts`).
 */

import { View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { GlassSurface } from "../../components/ui/GlassSurface";
import {
  mirrorLinkHealth,
  type MirrorLinkFacts,
  type MirrorLinkHealthState,
} from "./mirrorLinkHealth.ts";

/** The state dot: a shape and a color, so it never relies on color alone. */
const DOT: Readonly<Record<MirrorLinkHealthState, string>> = {
  healthy: "bg-primary",
  degraded: "bg-warning-foreground",
  poor: "bg-danger",
  unknown: "bg-foreground-muted",
};

export function MirrorLinkHealthNote(props: { readonly facts: MirrorLinkFacts }) {
  const health = mirrorLinkHealth(props.facts);
  if (health === null) return null;
  return (
    <GlassSurface
      glassEffectStyle="regular"
      className="max-w-full flex-row items-center gap-2 px-3 py-1.5"
    >
      <View className={`size-1.5 shrink-0 rounded-full ${DOT[health.state]}`} />
      <AppText
        accessibilityLiveRegion="polite"
        numberOfLines={1}
        className="shrink text-xs font-t3-medium text-foreground"
      >
        {health.title}
      </AppText>
    </GlassSurface>
  );
}
