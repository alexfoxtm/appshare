/** The one Mirror entry on the Environments screen: a saved Mac opens the
 * Mirror route by its stable id. Hidden and query-free until the native Home
 * Mirror reports installed; rows come from the saved-Mac authority, never a
 * catalog, so nothing is shown as paired or online. */

import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useEffect, useState } from "react";
import { View } from "react-native";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { ListRow } from "../../components/ui/ListRow";
import { ListSection } from "../../components/ui/ListSection";
import type { SavedMac } from "./savedMacs";
import { readSavedMacs } from "./savedMacsNative";

export function SavedMacMirrorSection() {
  const gt = useGT();
  const navigation = useNavigation();
  const [macs, setMacs] = useState<SavedMac[] | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- one-shot native availability and saved-Mac read; nothing in React owns that state
  useEffect(() => {
    let alive = true;
    void (async () => {
      const available = await isHomeMirrorAvailable();
      // Cancellation or the off gate wins: never read the saved list after.
      if (!alive || !available) return;
      const saved = readSavedMacs();
      if (alive) setMacs(saved);
    })();
    return () => {
      alive = false;
    };
  }, []);

  if (macs === null || macs.length === 0) return null;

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
            description={gt`View this Mac's screen`}
            onPress={() => navigation.navigate("Mirror", { macId: mac.macId })}
          />
        ))}
      </ListSection>
    </View>
  );
}
