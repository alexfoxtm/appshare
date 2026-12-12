import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useCallback, useLayoutEffect, useRef, useState } from "react";
import { AppState, Pressable, View } from "react-native";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText as Text } from "../../components/ui/AppText";
import { confirm } from "../../components/ui/Dialog";
import { ListSection } from "../../components/ui/ListSection";
import { home, type Row, type Snapshot } from "../../connection/homePairing";
import { beginView } from "./savedMacs";
import { readSavedMacs } from "./savedMacsNative";

export function SavedMacMirrorSection({ refreshVersion }: { readonly refreshVersion?: number }) {
  const gt = useGT();
  const navigation = useNavigation();
  const [snapshot, publish] = useState<Snapshot | null>(null);
  const [viewable, setViewable] = useState(false);
  const [notice, report] = useState("");
  const generation = useRef(0);
  const current = useRef<Row[]>([]);
  const confirming = useRef<symbol | null>(null);
  const removing = useRef(false);
  const active = useCallback(
    () => navigation.isFocused() && AppState.currentState === "active", [navigation],
  );

  const invalidate = useCallback(() => {
    generation.current++;
    current.current = [];
    confirming.current = null;
    removing.current = false;
  }, []);

  const refresh = useCallback(() => {
    if (removing.current) return;
    const request = ++generation.current;
    if (!active()) return;
    void readSavedMacs().then((next) => {
      if (request !== generation.current || !active()) return;
      const old = current.current;
      // Discovery also wakes the list. An unchanged read must not cancel a confirmation.
      if (next.status === "ready" && old.length > 0 && next.rows.length === old.length &&
          next.rows.every((row, i) => row.macId === old[i]?.macId &&
            row.revision === old[i]?.revision && row.source === old[i]?.source &&
            row.name === old[i]?.name && row.state === old[i]?.state)) return;
      confirming.current = null;
      current.current = next.status === "ready" ? next.rows : [];
      publish(next);
    });
    void isHomeMirrorAvailable().then((enabled) => {
      if (request === generation.current && active()) setViewable(enabled);
    });
  }, [active]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- invalidate held presses immediately, even across batched focus changes
  useLayoutEffect(() => {
    const clear = () => {
      invalidate();
      publish(null);
      report("");
      setViewable(false);
    };
    const blur = navigation.addListener("blur", clear);
    const focus = navigation.addListener("focus", refresh);
    const app = AppState.addEventListener("change", (state) => {
      if (state === "active") refresh();
      else clear();
    });
    return () => {
      invalidate();
      app.remove();
      blur();
      focus();
    };
  }, [navigation, invalidate, refresh]);

  useLayoutEffect(refresh, [refresh, refreshVersion]);

  const eligible = (row: Row) => active() && current.current.includes(row) && !confirming.current;

  function forget(row: Row, label: string) {
    if (!eligible(row) || row.source === "network") return;
    const prompt = Symbol();
    confirming.current = prompt;
    confirm({
      title: gt`Forget on this device?`,
      message: label + "\n" + gt`To revoke access on your Mac, remove this device in Settings → Devices.`,
      confirmText: gt`Forget`,
      destructive: true,
      onCancel: () => {
        if (confirming.current === prompt) confirming.current = null;
      },
      onConfirm: async () => {
        if (confirming.current !== prompt || !active() || !current.current.includes(row)) return;
        invalidate();
        removing.current = true;
        publish(null);
        const request = generation.current;
        const result = await home.forgetHomeMac(row.macId, row.revision);
        if (request !== generation.current) return;
        removing.current = false;
        if (!active()) return;
        report(result.status === "forgotten" ? gt`Forgotten on this device.` :
          result.status === "stale" ? gt`This pairing changed. Check Saved Macs again.` :
          result.status === "managed-elsewhere" ? gt`Manage this Mac in AppShare Network.` :
          gt`Removal wasn’t confirmed. Check Saved Macs before trying again.`);
        refresh();
      },
    });
  }

  if (!snapshot || snapshot.status === "unavailable") return null;
  const rows = snapshot.status === "ready" ? snapshot.rows : [];
  const ids = rows.map((row) => row.macId).sort();
  return (
    <View className="mt-5">
      <ListSection title={gt`Saved Macs`} titleAccessibilityRole="header">
        {notice ? <Text accessibilityLiveRegion="polite" className="px-4 py-2">{notice}</Text> : null}
        {!rows.length ? (
          <Text accessibilityLiveRegion="polite" className="p-4 text-foreground-muted">
            {snapshot.status === "locked" ? gt`Unlock this device to see saved Macs.` :
              snapshot.status === "unreadable" ? gt`Saved Macs couldn’t be read. Try again later.` :
              gt`No Macs saved on this device.`}
          </Text>
        ) : null}
        {rows.map((row) => {
          const label = rows.length > 1 ? `${row.name} · ${ids.indexOf(row.macId) + 1}` : row.name;
          return (
            <View key={row.macId + ":" + row.revision} className="gap-1 px-4 pt-3 pb-1">
              <Text className="font-t3-medium text-foreground">{label}</Text>
              <Text className="text-sm text-foreground-muted">
                {row.state === "saved" ? gt`Saved on this device` :
                  row.source === "network" ? gt`Pair again to view.` :
                  gt`Forget the old pairing on this device before pairing again.`}
              </Text>
              {row.source === "network" ? (
                <Text className="text-sm text-foreground-muted">{gt`Manage this Mac in AppShare Network.`}</Text>
              ) : null}
              {row.state === "saved" && !viewable ? (
                <Text className="text-sm text-foreground-muted">{gt`Viewing is unavailable in this build.`}</Text>
              ) : null}
              <View className="flex-row flex-wrap gap-x-6">
                {viewable && row.state === "saved" ? (
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel={gt`View screen` + " · " + label}
                    className="min-h-[48px] min-w-[48px] justify-center active:opacity-70"
                    onPress={() => {
                      if (!eligible(row)) return;
                      invalidate();
                      navigation.navigate("Mirror", { selection: beginView(row) });
                    }}
                  >
                    <Text className="font-t3-medium text-primary-text">{gt`View screen`}</Text>
                  </Pressable>
                ) : null}
                {row.source !== "network" ? (
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel={gt`Forget` + " · " + label}
                    className="min-h-[48px] min-w-[48px] justify-center active:opacity-70"
                    onPress={() => forget(row, label)}
                  >
                    <Text className="font-t3-medium text-danger-foreground">{gt`Forget`}</Text>
                  </Pressable>
                ) : null}
              </View>
            </View>
          );
        })}
      </ListSection>
    </View>
  );
}
