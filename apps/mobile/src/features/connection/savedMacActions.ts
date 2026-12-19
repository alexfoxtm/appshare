import { msg } from "gt-react-native";

import type { AppSymbolName } from "../../components/ui/AppSymbol";
import { m } from "../../i18n/messages";
import type { SavedMacsTab } from "./savedMacs";

/**
 * One saved Mac's action, shared by every surface that offers it: the row's
 * inline buttons, the More menu and the split detail. The set, labels and
 * order are decided here once, so no platform or layout can drift from
 * another. Only the presentation differs: an iOS card, an Android sheet, or
 * an inline list of rows.
 */
export type SavedMacActionId = "open" | "terminal" | "send-files" | "favorite" | "forget";

/** Actions in one group are drawn together; a new group starts a new section. */
export type SavedMacActionGroup = "open" | "manage" | "destructive";

export type SavedMacAction = {
  readonly id: SavedMacActionId;
  readonly label: string;
  readonly group: SavedMacActionGroup;
  readonly destructive?: boolean;
  /** The platform-neutral AppSymbol name; each platform draws its own glyph. */
  readonly icon: AppSymbolName;
};

/** What a row can do right now. Every surface derives these flags the same way. */
export type SavedMacActionInput = {
  readonly tab: SavedMacsTab;
  readonly busy: boolean;
  /** The Mac can be opened (saved and viewable in this build). */
  readonly canOpen: boolean;
  readonly canOpenTerminal: boolean;
  readonly canSendFiles: boolean;
  readonly canToggleFavorite: boolean;
  readonly favorite: boolean;
  readonly canForget: boolean;
};

/** The one derivation of a row's action flags, shared by every surface. */
export function savedMacActionInput(input: {
  readonly tab: SavedMacsTab;
  readonly busy: boolean;
  readonly viewable: boolean | null;
  readonly canSendFiles: boolean;
  readonly hasFavoriteToggle: boolean;
  readonly favorite: boolean;
  readonly state: "saved" | "re-pair-required";
  readonly source: "wifi" | "network" | "legacy";
}): SavedMacActionInput {
  const canOpen = input.viewable === true && input.state === "saved";
  // Terminal and Send files ride the home pairing; a legacy Apple pairing has
  // neither transport.
  const homeTransport = input.source !== "legacy";
  return {
    tab: input.tab,
    busy: input.busy,
    canOpen,
    canOpenTerminal: canOpen && homeTransport,
    canSendFiles: canOpen && homeTransport && input.canSendFiles,
    canToggleFavorite: input.state === "saved" && input.hasFavoriteToggle,
    favorite: input.favorite,
    canForget: input.source !== "network",
  };
}

const IN_USE = msg`In use`;
const CHOOSE_WINDOW = msg`Choose a window`;
const START_SCREEN_MIRROR = msg`Start screen mirror`;
const OPEN_TERMINAL = msg`Open Terminal`;
const SEND_FILES = msg`Send files…`;
const ADD_TO_FAVORITES = msg`Add to Favorites`;
const REMOVE_FROM_FAVORITES = msg`Remove from Favorites`;
const FORGET = msg`Forget`;

/** The Mac's actions in their one order: open, then manage, then destructive. */
export function savedMacActions(input: SavedMacActionInput): SavedMacAction[] {
  const actions: SavedMacAction[] = [];
  if (input.canOpen) {
    actions.push({
      id: "open",
      label: input.busy
        ? m(IN_USE)
        : input.tab === "windows"
          ? m(CHOOSE_WINDOW)
          : m(START_SCREEN_MIRROR),
      group: "open",
      icon: input.tab === "windows" ? "macwindow" : "desktopcomputer",
    });
  }
  if (input.canOpenTerminal) {
    actions.push({
      id: "terminal",
      label: m(OPEN_TERMINAL),
      group: "open",
      icon: "terminal",
    });
  }
  if (input.canSendFiles) {
    actions.push({
      id: "send-files",
      label: m(SEND_FILES),
      group: "open",
      icon: "square.and.arrow.up",
    });
  }
  if (input.canToggleFavorite) {
    actions.push({
      id: "favorite",
      label: input.favorite ? m(REMOVE_FROM_FAVORITES) : m(ADD_TO_FAVORITES),
      group: "manage",
      icon: input.favorite ? "star.fill" : "star",
    });
  }
  if (input.canForget) {
    actions.push({
      id: "forget",
      label: m(FORGET),
      group: "destructive",
      destructive: true,
      icon: "trash",
    });
  }
  return actions;
}

/** The groups in drawing order, so a surface never invents its own sequence. */
export const SAVED_MAC_ACTION_GROUPS: readonly SavedMacActionGroup[] = [
  "open",
  "manage",
  "destructive",
];
