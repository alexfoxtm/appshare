/** The one Mirror entry on the Environments screen: a saved Mac opens the
 * Mirror route by its stable id. Hidden and query-free until the native Home
 * Mirror reports installed; rows come from the saved-Mac authority, never a
 * catalog, so nothing is shown as paired or online. */

import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useLayoutEffect, useState } from "react";
import { AppState, View } from "react-native";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { ListRow } from "../../components/ui/ListRow";
import { ListSection } from "../../components/ui/ListSection";
import type { SavedMac } from "./savedMacs";
import { readSavedMacs } from "./savedMacsNative";

function duplicateEntryNumbers(macs: readonly SavedMac[]) {
  const groups = new Map<string, string[]>();
  for (const { name, macId } of macs) {
    const label = name.trim().normalize();
    const ids = groups.get(label);
    if (ids) ids.push(macId);
    else groups.set(label, [macId]);
  }

  const numbers = new Map<string, number>();
  for (const ids of groups.values()) {
    if (ids.length < 2) continue;
    // Keep numbers stable across native list reorders without changing the displayed order.
    ids.sort().forEach((id, index) => numbers.set(id, index + 1));
  }
  return numbers;
}

export function SavedMacMirrorSection() {
  const gt = useGT();
  const navigation = useNavigation();
  const [macs, setMacs] = useState<SavedMac[] | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native identity may only become readable after unlock
  useLayoutEffect(() => {
    let generation = 0;
    const refresh = () => {
      const request = ++generation;
      setMacs(null);
      if (AppState.currentState !== "active" || !navigation.isFocused()) return;
      void isHomeMirrorAvailable().then((available) => {
        if (
          request !== generation ||
          !available ||
          AppState.currentState !== "active" ||
          !navigation.isFocused()
        ) {
          return;
        }
        setMacs(readSavedMacs());
      });
    };
    const subscription = AppState.addEventListener("change", refresh);
    refresh();
    return () => {
      generation++;
      subscription.remove();
    };
  }, [navigation]);

  if (macs === null || macs.length === 0) return null;

  const entryNumbers = duplicateEntryNumbers(macs);
  const descriptionFor = (macId: string) => {
    const entry = entryNumbers.get(macId);
    return entry === undefined
      ? gt`View this Mac's screen`
      : gt`Entry ${{ entry }} · View this Mac's screen`;
  };

  return (
    <View className="mt-5">
      <ListSection
        title={gt({ context: "section heading for saved Macs that can be mirrored" })`Mirror`}
      >
        {macs.map((mac) => (
          <ListRow
            key={mac.macId}
            icon="desktopcomputer"
            label={mac.name}
            description={descriptionFor(mac.macId)}
            onPress={() => {
              if (navigation.isFocused() && AppState.currentState === "active") {
                navigation.navigate("Mirror", { macId: mac.macId });
              }
            }}
          />
        ))}
      </ListSection>
    </View>
  );
}
