import { msg, type Msg } from "gt-react-native";

import type { PaneRole } from "../../components/ui/Pane";
import { m, type MessageResolver } from "../../i18n/messages";

/**
 * The regions of the phone workspace, in the order a screen reader meets them: the
 * sidebar lists what opens in the content, and the inspector holds a page's detail.
 * These are landmarks, not controls; a control inside one names itself.
 */
export type WorkspaceRegion = PaneRole;

export const WORKSPACE_REGION_ORDER = [
  "sidebar",
  "content",
  "inspector",
] as const satisfies readonly WorkspaceRegion[];

/** A region's spoken name. A `Record` over the region type keeps every region named. */
export const WORKSPACE_REGION_LABELS: Readonly<Record<WorkspaceRegion, Msg>> = {
  sidebar: msg({ context: "workspace region: the list of threads beside the page" })`Sidebar`,
  content: msg({ context: "workspace region: the page beside the list" })`Content`,
  inspector: msg({ context: "workspace region: the detail column or sheet beside the page" })`Inspector`,
};

/** Resolves a region's name in the language on screen; English without a provider. */
export function workspaceRegionLabel(
  region: WorkspaceRegion,
  resolve: MessageResolver = m,
): string {
  return resolve(WORKSPACE_REGION_LABELS[region]);
}
