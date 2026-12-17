import type { NavigationProp } from "@react-navigation/native";
import { AppState } from "react-native";

import type { RootStackParamList } from "../../Stack";
import type { Row } from "../../connection/homePairing";

export type TerminalSelection = Readonly<{
  macId: string;
  revision: string;
  owner: string;
}>;

type Navigation = Pick<
  NavigationProp<RootStackParamList>,
  "isFocused" | "navigate" | "addListener"
>;

let nextOwner = 0;
const prefix = Date.now().toString(36);
let pending: {
  selection: TerminalSelection;
  routeKey?: string;
  expire(): void;
} | null = null;

export function launchTerminal(navigation: Navigation, row: Row) {
  if (
    row.state !== "saved" ||
    (row.source !== "wifi" && row.source !== "network") ||
    AppState.currentState !== "active" ||
    !navigation.isFocused()
  ) {
    return;
  }
  pending?.expire();
  const selection: TerminalSelection = Object.freeze({
    macId: row.macId,
    revision: row.revision,
    owner: `terminal-${prefix}-${++nextOwner}`,
  });

  // A retained or restored route must never reissue a press. The first destination
  // binds the handoff, even when navigation transitions before its view mounts.
  function expire() {
    if (pending?.selection !== selection) return;
    pending = null;
    clearTimeout(timer);
    change.remove();
    blur.remove();
    unsubscribe();
  }
  const timer = setTimeout(expire, 5000);
  const change = AppState.addEventListener("change", (next) => {
    if (next !== "active") expire();
  });
  const blur = AppState.addEventListener("blur", expire);
  const unsubscribe = navigation.addListener("state", ({ data }) => {
    if (pending?.selection !== selection) return;
    const top = data.state.routes[data.state.index];
    if (
      top?.name !== "HomeTerminal" ||
      !top.params ||
      !("selection" in top.params) ||
      top.params.selection !== selection ||
      (pending.routeKey !== undefined && pending.routeKey !== top.key)
    ) {
      expire();
    } else {
      pending.routeKey = top.key;
    }
  });
  pending = { selection, expire };
  try {
    navigation.navigate("HomeTerminal", { selection, macName: row.name });
  } catch (error) {
    expire();
    throw error;
  }
}

export function consumeTerminal(
  selection: TerminalSelection | null | undefined,
  routeKey: string,
): selection is TerminalSelection {
  if (!selection || pending?.selection !== selection) return false;
  const admitted =
    AppState.currentState === "active" &&
    (pending.routeKey === undefined || pending.routeKey === routeKey);
  pending.expire();
  return admitted;
}
