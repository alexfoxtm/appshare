/**
 * The shared Menu wrapper: its ref is the native anchor, so a caller can open
 * the menu from its own press target instead of relying on MenuView's touch.
 */

import { act, createRef } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import type { MenuComponentRef } from "@react-native-menu/menu";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const menuMock = vi.hoisted(() => ({ show: vi.fn() }));

vi.mock("@react-native-menu/menu", async () => {
  const { forwardRef, useImperativeHandle } = await import("react");
  return {
    MenuView: forwardRef(function MenuViewMock(_props: unknown, ref: unknown) {
      useImperativeHandle(ref as never, () => ({ show: menuMock.show }));
      return null;
    }),
  };
});
vi.mock("uniwind", () => ({ withUniwind: (component: unknown) => component }));
vi.mock("../../features/settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "light" }),
}));
vi.mock("../../lib/menu-action-colors", () => ({
  withMenuActionIconColors: (actions: unknown) => actions,
}));
vi.mock("../../features/development/perf-probe-hooks", () => ({ perfProbe: undefined }));

import { Menu } from "./Menu";

test("forwards menuRef to the native anchor so a trigger can open it", () => {
  const menuRef = createRef<MenuComponentRef>();
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  try {
    act(() =>
      root.render(
        <Menu menuRef={menuRef} actions={[]}>
          <div />
        </Menu>,
      ),
    );
    expect(menuRef.current).not.toBeNull();
    act(() => menuRef.current?.show());
    expect(menuMock.show).toHaveBeenCalledOnce();
  } finally {
    act(() => root.unmount());
    container.remove();
  }
});
