import { useMemo, type ReactNode } from "react";
import { useWindowDimensions } from "react-native";

import {
  deriveFileInspectorPaneLayout,
  deriveLayout,
  deriveWorkspacePaneLayout,
} from "../../lib/layout";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import { AdaptiveWorkspaceContext, WorkspacePaneStateContext } from "./adaptive-workspace-context";

export { useAdaptiveWorkspaceLayout, useWorkspacePaneState } from "./adaptive-workspace-context";

/**
 * The AppShare fork has two root routes, Connections and SettingsAppearance, so it
 * needs no adaptive workspace shell. AppBar and a few UI primitives still read the
 * layout context; this provider keeps that context on the running window so they
 * follow a fold, split screen or rotation instead of the compact default.
 */
export function AdaptiveWorkspaceProvider(props: { readonly children: ReactNode }) {
  const windowDimensions = useWindowDimensions();
  const nativeMetrics = useNativeLayoutMetrics();
  // The native observer reports the window's true size on iOS; Android has none and RN does.
  const { width, height } = nativeMetrics ?? windowDimensions;
  const layout = useMemo(
    () => deriveLayout({ width, height, nativeMetrics }),
    [height, nativeMetrics, width],
  );
  const fileInspector = useMemo(
    () => deriveFileInspectorPaneLayout({ layout, viewportWidth: width }),
    [layout, width],
  );
  const panes = useMemo(
    () =>
      deriveWorkspacePaneLayout({
        layout,
        viewportWidth: width,
        primarySidebarPreferredVisible: true,
        auxiliaryPanePreferredVisible: false,
      }),
    [layout, width],
  );
  // The shell's actions belong to the pruned workspace; the fork keeps their stubs.
  const value = useMemo(
    () => ({
      layout,
      startNewTask: () => undefined,
      registerWorkspaceInspector: () => () => undefined,
      setPrimarySidebarSearchQuery: () => undefined,
      showInspector: () => undefined,
      toggleAuxiliaryPane: () => undefined,
      togglePrimarySidebar: () => undefined,
      revealPrimarySidebar: () => undefined,
      setPrimarySidebarVisible: () => undefined,
      openWorkspaceTab: () => undefined,
      setAuxiliaryPaneWidth: () => undefined,
      nativeInspectorWidth: 0,
      setNativeInspectorWidth: () => undefined,
    }),
    [layout],
  );
  const paneState = useMemo(
    () => ({
      panes,
      fileInspector,
      primarySidebarSearchQuery: "",
      sidebarToggleable: false,
      sidebarByOrientation: null,
    }),
    [fileInspector, panes],
  );
  return (
    <AdaptiveWorkspaceContext value={value}>
      <WorkspacePaneStateContext value={paneState}>{props.children}</WorkspacePaneStateContext>
    </AdaptiveWorkspaceContext>
  );
}
