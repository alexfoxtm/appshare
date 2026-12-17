import { useNavigation } from "@react-navigation/native";
import { T, useGT } from "gt-react-native";
import { use, useLayoutEffect, useRef, useState } from "react";
import { AccessibilityInfo, AppState, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { Button } from "../../components/ui/Button";
import { SheetOpenContext, SheetRetiredContext } from "../../components/ui/SheetOpenContext";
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
      return gt`Couldn’t search the local network. Try again in a moment.`;
    case "ready":
      return snapshot.names.length || snapshot.unnamedCount
        ? gt`Nearby names are unverified. Finding a Mac doesn’t pair it.`
        : gt`No Macs found yet. Check that both devices are on the same local network.`;
  }
}

// Discovery names are unauthenticated Bonjour labels. They are never matched
// against saved peers: only the pairing handshake proves identity, and this
// snapshot carries no identity. A saved Mac with the same name stays separate.
export function HomeDiscoverySection({
  onPolicyDenied,
  hidden = false,
}: {
  readonly onPolicyDenied?: (denied: boolean) => void;
  readonly hidden?: boolean;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  // The sheet flips this at the start of a close, before its dismissal ends.
  const sheetOpen = use(SheetOpenContext);
  // A covering modal hides the sheet temporarily; only this says it is gone.
  const sheetRetired = use(SheetRetiredContext);
  const sheetOpenRef = useRef(sheetOpen);
  const [snapshot, setSnapshot] = useState<HomeDiscoverySnapshot | null>(null);
  const [initialReaderEnabled, setInitialReaderEnabled] = useState(false);
  const readerOverride = useRef<boolean | null>(null);
  const retryDiscovery = useRef<() => void>(() => {});

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a cover suspends publishing without retiring the native browse
  useLayoutEffect(() => {
    sheetOpenRef.current = sheetOpen;
  }, [sheetOpen]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- stop native browsing at the event boundary, even for batched blur and focus
  useLayoutEffect(() => {
    if (sheetRetired) return;
    let mounted = true;
    let current: { dispose?: () => void } | null = null;
    // A reader change supersedes the initial query without replaying the visible status.
    const reader = AccessibilityInfo.addEventListener("screenReaderChanged", (enabled) => {
      readerOverride.current = enabled;
    });
    const stop = () => {
      const previous = current;
      current = null;
      previous?.dispose?.();
      if (mounted) {
        setSnapshot(null);
        onPolicyDenied?.(false);
      }
    };
    const start = () => {
      if (!mounted || current || !navigation.isFocused() || AppState.currentState !== "active")
        return;
      const owner: { dispose?: () => void } = {};
      current = owner;
      setSnapshot({ phase: "searching", names: [], unnamedCount: 0 });
      readerOverride.current = null;
      setInitialReaderEnabled(false);
      void AccessibilityInfo.isScreenReaderEnabled()
        .catch(() => false)
        .then((enabled) => {
          if (current === owner && readerOverride.current === null)
            setInitialReaderEnabled(enabled);
        });
      try {
        const dispose = observeHomeDiscovery((next) => {
          if (
            current !== owner ||
            !sheetOpenRef.current ||
            !navigation.isFocused() ||
            AppState.currentState !== "active"
          )
            return;
          setSnapshot(next);
          onPolicyDenied?.(next.phase === "policyDenied");
        });
        if (current === owner) owner.dispose = dispose;
        else dispose();
      } catch {
        if (current === owner) setSnapshot({ phase: "failed", names: [], unnamedCount: 0 });
      }
    };
    // A failed search keeps its owner, so start() alone cannot run again: drop
    // that owner first, then let start() re-check focus and activity.
    retryDiscovery.current = () => {
      stop();
      start();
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
      reader.remove();
      stop();
    };
  }, [navigation, onPolicyDenied, sheetRetired]);

  const status = snapshot && discoveryStatus(gt, snapshot);
  const announcement = hidden || snapshot?.phase === "searching" ? null : status;
  const handled = useRef<string | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- iOS ignores live regions, so announce only committed status changes
  useLayoutEffect(() => {
    if (!announcement) {
      handled.current = announcement;
      return;
    }
    if (
      handled.current !== announcement &&
      (readerOverride.current ?? initialReaderEnabled) &&
      navigation.isFocused() &&
      AppState.currentState === "active"
    ) {
      handled.current = announcement;
      AccessibilityInfo.announceForAccessibility(announcement);
    }
  }, [announcement, initialReaderEnabled, navigation]);

  if (hidden || !sheetOpen || !snapshot) return null;
  const displayNames = snapshot.phase === "ready" ? snapshot.names.filter(isDisplayName) : [];
  const names = [...new Set(displayNames)];
  const unnamed =
    snapshot.phase === "ready" &&
    (snapshot.unnamedCount > 0 || displayNames.length < snapshot.names.length);
  // A failed search owns its retry; an empty list is retryable too, so it does
  // not leave the person with only an explanation.
  const retryable =
    snapshot.phase === "failed" || (snapshot.phase === "ready" && !names.length && !unnamed);
  return (
    <View className="gap-2 rounded-2xl border border-border-subtle bg-grouped-card px-4 py-3">
      <View className="flex-row items-center gap-2">
        <SymbolView name="wifi" size={15} tintColorClassName="accent-foreground-muted" />
        <Text accessibilityRole="header" className="shrink font-t3-medium">
          <T>Nearby Macs</T>
        </Text>
      </View>
      <Text accessibilityLiveRegion="polite" textRole="footnote" className="text-foreground-muted">
        {status}
      </Text>
      {retryable ? (
        <Button label={gt`Try again`} onPress={() => retryDiscovery.current()} tone="secondary" />
      ) : null}
      {names.length > 0 ? (
        <View className="flex-row flex-wrap gap-2">
          {names.map((name) => (
            <View
              key={name}
              className="max-w-full flex-row items-center gap-1.5 rounded-full border border-border-subtle px-3 py-1"
            >
              <SymbolView
                name="desktopcomputer"
                size={13}
                tintColorClassName="accent-foreground-muted"
              />
              <Text textRole="footnote" className="shrink">
                {name}
              </Text>
            </View>
          ))}
        </View>
      ) : null}
      {unnamed ? (
        <Text textRole="footnote" className="text-foreground-muted">
          <T>A nearby Mac didn’t provide a name we can show.</T>
        </Text>
      ) : null}
    </View>
  );
}
