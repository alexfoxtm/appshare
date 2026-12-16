/**
 * Draws the pre-background warning while a live share is about to leave:
 * it subscribes to the app state the route already observes and renders the
 * one honest line from `mirrorBackgroundNote.ts` between `inactive` and the
 * real `background` (which retires the share).
 */

import { useSyncExternalStore } from "react";
import { AppState, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { mirrorBackgroundNote } from "./mirrorBackgroundNote.ts";

function subscribeToAppState(notify: () => void) {
  const subscription = AppState.addEventListener("change", notify);
  return () => subscription.remove();
}

function readAppState() {
  return AppState.currentState;
}

export function MirrorBackgroundNotice(props: { readonly sharing: boolean }) {
  const appState = useSyncExternalStore(subscribeToAppState, readAppState);
  const note = mirrorBackgroundNote({ appState, sharing: props.sharing });
  if (note === null) return null;
  return (
    <View className="flex-row items-center gap-2 rounded-xl bg-warning px-3 py-2">
      <AppText
        accessibilityLiveRegion="polite"
        className="min-w-0 flex-1 text-xs font-t3-medium text-warning-foreground"
      >
        {note}
      </AppText>
    </View>
  );
}
