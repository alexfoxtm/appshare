/**
 * The AppShare fork has two root routes, Connections and SettingsAppearance, so it
 * needs no adaptive workspace shell. AppBar and a few UI primitives still read the
 * layout context; this module keeps that import path working.
 */
export {
  useAdaptiveWorkspaceLayout,
  useWorkspacePaneState,
} from "./adaptive-workspace-context";
