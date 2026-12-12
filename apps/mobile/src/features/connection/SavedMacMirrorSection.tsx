/** The one Mirror entry on the Environments screen: a saved Mac opens the
 * Mirror route by its stable id. Hidden and query-free until the native Home
 * Mirror reports installed; rows come from the saved-Mac authority, never a
 * catalog, so nothing is shown as paired or online. */

import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useLayoutEffect, useRef, useState } from "react";
import { AppState, View } from "react-native";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { ListRow } from "../../components/ui/ListRow";
import { ListSection } from "../../components/ui/ListSection";
import type { SavedMac } from "./savedMacs";
import { readSavedMacs } from "./savedMacsNative";

export function SavedMacMirrorSection({ refreshVersion }: { readonly refreshVersion?: number }) {
  const gt = useGT();
  const navigation = useNavigation();
  const [macs, setMacs] = useState<SavedMac[]>([]);
  const currentRows = useRef<SavedMac[]>([]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- held native presses can outlive the screen
  useLayoutEffect(
    () => () => {
      currentRows.current = [];
    },
    [],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native identity may only become readable after unlock
  useLayoutEffect(() => {
    let generation = 0;
    let disposed = false;
    const publish = (rows: SavedMac[]) => {
      const previous = currentRows.current;
      // Retire replaced rows before React commits, retaining unchanged presses across browse events.
      const next = rows.map(
        (row) => previous.find((old) => old.macId === row.macId && old.name === row.name) ?? row,
      );
      if (previous.length === next.length && next.every((row, i) => row === previous[i])) return;
      currentRows.current = next;
      setMacs(next);
    };
    const refresh = () => {
      if (disposed) return;
      const request = ++generation;
      if (AppState.currentState !== "active" || !navigation.isFocused()) {
        publish([]);
        return;
      }
      void isHomeMirrorAvailable().then((available) => {
        if (
          request !== generation ||
          AppState.currentState !== "active" ||
          !navigation.isFocused()
        ) {
          return;
        }
        publish(available ? readSavedMacs() : []);
      });
    };
    const subscription = AppState.addEventListener("change", refresh);
    refresh();
    return () => {
      disposed = true;
      generation++;
      subscription.remove();
    };
  }, [navigation, refreshVersion]);

  if (macs.length === 0) return null;

  // Keep entry numbers stable across reorders without comparing display names.
  const entryNumbers = new Map(
    macs
      .map((mac) => mac.macId)
      .sort()
      .map((id, index) => [id, index + 1]),
  );

  return (
    <View className="mt-5">
      <ListSection
        title={gt({ context: "section heading for saved Macs that can be mirrored" })`Mirror`}
        titleAccessibilityRole="header"
      >
        {macs.map((mac) => (
          <ListRow
            key={mac.macId}
            icon="desktopcomputer"
            label={mac.name}
            description={
              macs.length > 1
                ? gt`Saved entry ${{ entry: entryNumbers.get(mac.macId) }} · View screen`
                : gt`View this Mac's screen`
            }
            onPress={() => {
              if (
                currentRows.current.includes(mac) &&
                navigation.isFocused() &&
                AppState.currentState === "active"
              ) {
                navigation.navigate("Mirror", { macId: mac.macId });
              }
            }}
          />
        ))}
      </ListSection>
    </View>
  );
}
