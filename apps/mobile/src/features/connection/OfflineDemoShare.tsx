import { useGT } from "gt-react-native";
import { useState } from "react";
import { Pressable, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";

/**
 * Offline demo share: a local test-pattern view for when no saved Mac is
 * reachable. It is deliberately not a session:
 *
 * - rendered inline, never via the Mirror route;
 * - labelled "Demo" throughout, with copy that says it is local;
 * - no mirror import, no navigation, no input surface — nothing is sent
 *   anywhere because there is nothing to send it with.
 */

const BARS = ["#E5484D", "#F5A524", "#46A758", "#3E9BDD", "#8E4EC6", "#E93D82"] as const;
const STEPS = ["#111111", "#3A3A3A", "#6E6E6E", "#A5A5A5", "#DCDCDC", "#FFFFFF"] as const;

function TestPattern() {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      style={{ borderRadius: 10, overflow: "hidden" }}
    >
      <View style={{ flexDirection: "row", height: 72 }}>
        {BARS.map((color) => (
          <View key={color} style={{ flex: 1, backgroundColor: color }} />
        ))}
      </View>
      <View style={{ flexDirection: "row", height: 20 }}>
        {STEPS.map((color) => (
          <View key={color} style={{ flex: 1, backgroundColor: color }} />
        ))}
      </View>
      <View
        style={{
          height: 64,
          backgroundColor: "#101418",
          alignItems: "center",
          justifyContent: "center",
        }}
      >
        <View style={{ width: 120, height: 2, backgroundColor: "rgba(255,255,255,0.7)" }} />
        <View
          style={{
            position: "absolute",
            width: 2,
            height: 40,
            backgroundColor: "rgba(255,255,255,0.7)",
          }}
        />
      </View>
    </View>
  );
}

function DemoPanel({ onClose }: { readonly onClose: () => void }) {
  const gt = useGT();
  return (
    <View
      accessibilityLabel={gt`Offline demo. Local test pattern, not a Mac session.`}
      accessibilityRole="text"
      style={{
        borderRadius: 14,
        borderWidth: 1,
        borderStyle: "dashed",
        borderColor: "rgba(128, 128, 128, 0.6)",
        padding: 14,
        gap: 10,
      }}
    >
      <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
        <View
          style={{
            borderRadius: 6,
            paddingHorizontal: 8,
            paddingVertical: 3,
            backgroundColor: "#3E9BDD",
          }}
        >
          <Text style={{ fontSize: 12, fontWeight: "700", color: "#ffffff" }}>{gt`Demo`}</Text>
        </View>
        <Text style={{ fontSize: 16, fontWeight: "700" }} className="text-foreground">
          {gt`Offline demo`}
        </Text>
      </View>
      <TestPattern />
      <Text className="text-foreground-muted" style={{ fontSize: 14, lineHeight: 20 }}>
        {gt`A local test pattern so you can try the viewer with no Mac around. Nothing is shared and no input is sent.`}
      </Text>
      <Pressable
        accessibilityLabel={gt`Close demo`}
        accessibilityRole="button"
        onPress={onClose}
        className="active:opacity-60"
        style={{
          minHeight: 44,
          flexDirection: "row",
          alignItems: "center",
          justifyContent: "center",
          gap: 6,
        }}
      >
        <SymbolView name="xmark" size={16} tintColorClassName="accent-foreground-muted" />
        <Text className="font-t3-medium text-primary-text">{gt`Close demo`}</Text>
      </Pressable>
    </View>
  );
}

/**
 * Self-contained offline demo share entry. Renders an entry row that expands
 * the local demo panel inline. Props carry presentation only: opening the
 * demo never touches navigation or the mirror stack.
 */
export function OfflineDemoShare() {
  const gt = useGT();
  const [open, setOpen] = useState(false);
  if (open) return <DemoPanel onClose={() => setOpen(false)} />;
  return (
    <Pressable
      accessibilityLabel={gt`Try an offline demo. Local test pattern, no Mac needed.`}
      accessibilityRole="button"
      onPress={() => setOpen(true)}
      className="active:opacity-60"
      style={{
        borderRadius: 14,
        borderWidth: 1,
        borderColor: "rgba(128, 128, 128, 0.35)",
        paddingHorizontal: 16,
        paddingVertical: 14,
      }}
    >
      <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
        <SymbolView name="play" size={20} tintColorClassName="accent-foreground-muted" />
        <View style={{ flex: 1, gap: 2 }}>
          <Text className="font-t3-medium" style={{ fontSize: 16 }}>
            {gt`Try an offline demo`}
          </Text>
          <Text className="text-foreground-muted" style={{ fontSize: 14 }}>
            {gt`No Mac nearby? Preview the viewer with a local test pattern.`}
          </Text>
        </View>
      </View>
    </Pressable>
  );
}
