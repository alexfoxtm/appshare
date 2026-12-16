import { createContext, use, useState, type ReactNode } from "react";

import type { ConnectionsTab } from "../connection/DeviceNavigation";

export const LabelledHomeTabContext = createContext<ConnectionsTab | null>(null);

interface HomeTabsValue {
  readonly tab: ConnectionsTab;
  readonly setTab: (tab: ConnectionsTab) => void;
}

const HomeTabsContext = createContext<HomeTabsValue | null>(null);

/** The root navigation surface owns the home tab so its bar and the list agree. */
export function HomeTabsProvider(props: {
  readonly tab: ConnectionsTab;
  readonly setTab: (tab: ConnectionsTab) => void;
  readonly children: ReactNode;
}) {
  return (
    <HomeTabsContext value={{ tab: props.tab, setTab: props.setTab }}>
      {props.children}
    </HomeTabsContext>
  );
}

/** Falls back to screen-local state when the screen renders outside the root host. */
export function useHomeTab(): readonly [ConnectionsTab, (tab: ConnectionsTab) => void] {
  const context = use(HomeTabsContext);
  const [local, setLocal] = useState<ConnectionsTab>("devices");
  return context ? [context.tab, context.setTab] : [local, setLocal];
}

export function useHomeTabsHosted(): boolean {
  return use(HomeTabsContext) !== null;
}
