import { useNavigation } from "@react-navigation/native";
import { T, useGT } from "gt-react-native";
import { useLayoutEffect, useState } from "react";
import { AppState, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { observeHomeDiscovery, type HomeDiscoverySnapshot } from "../../connection/homeDiscovery";

// A Bonjour instance is arbitrary text. Omit ambiguous labels whole, including
// address syntax, credentials and opaque identifiers, instead of redacting parts.
function isDisplayName(instance: string) {
  const name = instance.replace(/^AppShare on /, "");
  return (
    instance.length <= 63 &&
    /^[\p{L}][\p{L}\p{M}0-9 ’'()-]*$/u.test(name) &&
    !/[a-z0-9-]{16}|[a-f0-9]{8}|[0-9]{4}|token|secret|password|passcode|bearer|credential|api[ -]?key|\b(?:id|key|pin|auth|txt|peer|pwd|macid|pairing|ssid|psk|code)\b/i.test(
      name,
    )
  );
}

function discoveryStatus(gt: ReturnType<typeof useGT>, snapshot: HomeDiscoverySnapshot) {
  switch (snapshot.phase) {
    case "searching":
      return gt`Looking for Macs on your local network…`;
    case "policyDenied":
      return gt`Local Network access is blocked. Check AppShare’s permissions in Settings.`;
    case "unavailable":
      return gt`Nearby discovery is unavailable on this device.`;
    case "failed":
      return gt`Couldn’t search the local network. Reopen Environments to try again.`;
    case "ready":
      return snapshot.names.length || snapshot.unnamedCount
        ? gt`Nearby names are unverified. Finding a Mac doesn’t pair it.`
        : gt`No Macs found yet. Check that both devices are on the same local network.`;
  }
}

export function HomeDiscoverySection({ onUpdate }: { readonly onUpdate: () => void }) {
  const gt = useGT();
  const navigation = useNavigation();
  const [snapshot, setSnapshot] = useState<HomeDiscoverySnapshot | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- stop native browsing at the event boundary, even for batched blur and focus
  useLayoutEffect(() => {
    let mounted = true;
    let current: { dispose?: () => void } | null = null;
    const stop = () => {
      const previous = current;
      current = null;
      previous?.dispose?.();
      if (mounted) setSnapshot(null);
    };
    const start = () => {
      if (!mounted || current || !navigation.isFocused() || AppState.currentState !== "active")
        return;
      const owner: { dispose?: () => void } = {};
      current = owner;
      setSnapshot({ phase: "searching", names: [], unnamedCount: 0 });
      try {
        const dispose = observeHomeDiscovery((next) => {
          if (current !== owner || !navigation.isFocused() || AppState.currentState !== "active")
            return;
          setSnapshot(next);
          // Unlock can restore the saved Home identity without changing any nearby names.
          onUpdate();
        });
        if (current === owner) owner.dispose = dispose;
        else dispose();
      } catch {
        if (current === owner) setSnapshot({ phase: "failed", names: [], unnamedCount: 0 });
      }
    };
    const blur = navigation.addListener("blur", stop);
    const focus = navigation.addListener("focus", start);
    const state = AppState.addEventListener("change", (next) => {
      if (next === "active") start();
      else stop();
    });
    start();
    return () => {
      mounted = false;
      blur();
      focus();
      state.remove();
      stop();
    };
  }, [navigation, onUpdate]);

  if (!snapshot) return null;
  const names = snapshot.phase === "ready" ? snapshot.names.filter(isDisplayName) : [];
  const unnamed =
    snapshot.phase === "ready" &&
    (snapshot.unnamedCount > 0 || names.length < snapshot.names.length);
  return (
    <View className="mt-5 gap-2 px-2">
      <Text accessibilityRole="header" className="font-t3-medium">
        <T>Nearby Macs</T>
      </Text>
      <Text accessibilityLiveRegion="polite" textRole="footnote" className="text-foreground-muted">
        {discoveryStatus(gt, snapshot)}
      </Text>
      {[...new Set(names)].map((name) => (
        <Text key={name}>{name}</Text>
      ))}
      {unnamed ? (
        <Text textRole="footnote" className="text-foreground-muted">
          <T>A nearby Mac didn’t provide a name we can show.</T>
        </Text>
      ) : null}
    </View>
  );
}
