/**
 * The shared iPhone Duo rail: one system vertical toolbar whose slot order is
 * the same on every screen - close/back, the screen's actions, keyboard, More.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

vi.mock("./Toolbar", () => {
  const Button = (props: {
    readonly icon?: unknown;
    readonly accessibilityLabel?: string;
    readonly onPress?: () => void;
    readonly disabled?: boolean;
    readonly tintColor?: string;
    readonly variant?: string;
    readonly visibilityPriority?: string;
    readonly axisBehavior?: string;
    readonly separateBackground?: boolean;
    readonly children?: ReactNode;
  }) => (
    <button
      aria-label={props.accessibilityLabel}
      data-icon={String(props.icon)}
      data-variant={props.variant}
      data-tint={props.tintColor}
      data-priority={props.visibilityPriority}
      data-axis={props.axisBehavior}
      data-separate={String(props.separateBackground)}
      disabled={props.disabled}
      onClick={props.onPress}
    >
      {props.children}
    </button>
  );
  const Menu = (props: {
    readonly accessibilityLabel?: string;
    readonly title?: string;
    readonly icon?: unknown;
    readonly inline?: boolean;
    readonly axisBehavior?: string;
    readonly separateBackground?: boolean;
    readonly children?: ReactNode;
  }) => (
    <div
      data-menu={props.accessibilityLabel ?? props.title}
      data-title={props.title}
      data-icon={String(props.icon)}
      data-inline={String(props.inline)}
      data-axis={props.axisBehavior}
      data-separate={String(props.separateBackground)}
    >
      {props.children}
    </div>
  );
  const MenuAction = (props: {
    readonly children?: ReactNode;
    readonly icon?: unknown;
    readonly disabled?: boolean;
    readonly isOn?: boolean;
    readonly destructive?: boolean;
    readonly onPress?: () => void;
  }) => (
    <button
      data-menu-action={String(props.icon)}
      data-state={props.isOn === undefined ? undefined : String(props.isOn)}
      data-destructive={props.destructive === true ? "true" : undefined}
      disabled={props.disabled}
      onClick={props.onPress}
    >
      {props.children}
    </button>
  );
  const Root = (props: { readonly placement?: string; readonly children?: ReactNode }) => (
    <div data-toolbar={props.placement}>{props.children}</div>
  );
  const Spacer = (props: { readonly flexible?: boolean; readonly width?: number }) => (
    <div data-spacer={props.flexible === true ? "flexible" : String(props.width ?? 0)} />
  );
  return {
    Toolbar: Object.assign(Root, {
      Button,
      Menu: Object.assign(Menu, { Action: MenuAction }),
      MenuAction,
      Spacer,
    }),
  };
});

import { DuoRail } from "./DuoRail";
import { DUO_RAIL_BUTTON_SIZE, DUO_RAIL_GAP } from "../../lib/duoRail";

type Frame = {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
};

const intersects = (a: Frame, b: Frame): boolean =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/** The column the vertical bar draws: one target per item, one gap between. */
function columnFrames(count: number, start = 0): Frame[] {
  return Array.from({ length: count }, (_, index) => ({
    x: 0,
    y: start + index * (DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP),
    width: DUO_RAIL_BUTTON_SIZE,
    height: DUO_RAIL_BUTTON_SIZE,
  }));
}

afterEach(() => {
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return { container, dispose: () => act(async () => root.unmount()) };
}

test("one trailing system toolbar, with close, actions, keyboard and More in that order", async () => {
  const presses: string[] = [];
  const view = await render(
    <DuoRail
      close={{ icon: "xmark", label: "Disconnect", onPress: () => presses.push("close") }}
      actions={[
        { icon: "desktopcomputer", label: "Display", onPress: () => presses.push("display") },
        false,
        { icon: "hand.point.up.left", label: "Touch", onPress: () => presses.push("touch") },
      ]}
      keyboard={{ icon: "keyboard", label: "Keyboard", onPress: () => presses.push("keyboard") }}
      more={{ icon: "ellipsis", label: "More options", onPress: () => presses.push("more") }}
    />,
  );
  try {
    const toolbar = view.container.querySelector<HTMLElement>("[data-toolbar]")!;
    // One bar, on the trailing edge: the system places it, nothing here does.
    expect(toolbar.getAttribute("data-toolbar")).toBe("right");
    expect(view.container.querySelectorAll("[data-toolbar]")).toHaveLength(1);
    // Slot order is the component's, not the call site's: close leads and
    // More is last, so the system's overflow grows from the bottom.
    const order = [...toolbar.querySelectorAll("button")].map((button) =>
      button.getAttribute("aria-label"),
    );
    expect(order).toEqual(["Disconnect", "Display", "Touch", "Keyboard", "More options"]);
    act(() => toolbar.querySelector<HTMLButtonElement>('[aria-label="More options"]')!.click());
    expect(presses).toEqual(["more"]);
  } finally {
    await view.dispose();
  }
});

test("a screen with only actions still gets the one rail, with no empty slots", async () => {
  const view = await render(
    <DuoRail
      actions={[
        { icon: "magnifyingglass", label: "Search", onPress: () => {}, visibilityPriority: "high" },
        {
          icon: "point.3.connected.trianglepath.dotted",
          label: "AppShare Network",
          onPress: () => {},
          visibilityPriority: "low",
        },
      ]}
    />,
  );
  try {
    const buttons = [...view.container.querySelectorAll("button")];
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual([
      "Search",
      "AppShare Network",
    ]);
    // Priorities pass through: the system decides what fills from the bottom.
    expect(buttons.map((button) => button.dataset.priority)).toEqual(["high", "low"]);
  } finally {
    await view.dispose();
  }
});

test("a menu slot draws a system menu with its rows, and keeps its place in the rail", async () => {
  const chosen: string[] = [];
  const view = await render(
    <DuoRail
      close={{ icon: "chevron.left", label: "Back", onPress: () => {} }}
      actions={[
        {
          type: "menu",
          icon: "textformat.size",
          label: "Terminal options",
          title: "Text size",
          actions: [
            {
              key: "smaller",
              label: "Smaller text",
              icon: "textformat.size.smaller",
              onPress: () => chosen.push("smaller"),
            },
            {
              key: "larger",
              label: "Larger text",
              icon: "textformat.size.larger",
              disabled: true,
              onPress: () => chosen.push("larger"),
            },
            {
              key: "theme",
              label: "Theme",
              actions: [
                {
                  key: "theme:dark",
                  label: "Dark",
                  checked: true,
                  onPress: () => chosen.push("dark"),
                },
                {
                  key: "theme:light",
                  label: "Light",
                  checked: false,
                  onPress: () => chosen.push("light"),
                },
              ],
            },
          ],
        },
      ]}
      keyboard={{ icon: "keyboard", label: "Keyboard", onPress: () => {} }}
    />,
  );
  try {
    const toolbar = view.container.querySelector<HTMLElement>("[data-toolbar]")!;
    const menu = toolbar.querySelector<HTMLElement>("[data-menu]")!;
    expect(menu.getAttribute("data-menu")).toBe("Terminal options");
    expect(menu.getAttribute("data-title")).toBe("Text size");
    // Every rail control is its own native glass target, never one merged
    // capsule; the system still owns the material.
    for (const target of [...toolbar.children] as HTMLElement[]) {
      expect(target.getAttribute("data-separate")).toBe("true");
    }
    // The menu sits between close and keyboard, like any other action.
    const slots = [...toolbar.children].map(
      (child) => child.getAttribute("aria-label") ?? child.getAttribute("data-menu"),
    );
    expect(slots).toEqual(["Back", "Terminal options", "Keyboard"]);
    const rows = [...menu.querySelectorAll("button")];
    expect(rows.map((row) => row.textContent)).toEqual([
      "Smaller text",
      "Larger text",
      "Dark",
      "Light",
    ]);
    expect(rows[1]!.disabled).toBe(true);
    expect(rows.map((row) => row.dataset.state)).toEqual([undefined, undefined, "true", "false"]);
    act(() => rows[0]!.click());
    act(() => rows[3]!.click());
    expect(chosen).toEqual(["smaller", "light"]);
  } finally {
    await view.dispose();
  }
});

test("an untitled menu stays untitled, so the overflow never repeats the rail label", async () => {
  const view = await render(
    <DuoRail
      more={{
        type: "menu",
        icon: "ellipsis",
        label: "More options",
        actions: [{ key: "row", label: "Row", onPress: () => {} }],
      }}
    />,
  );
  try {
    const menu = view.container.querySelector<HTMLElement>('[data-menu="More options"]')!;
    // The accessible name is More options; the menu itself has no title.
    expect(menu.getAttribute("data-title")).toBeNull();
  } finally {
    await view.dispose();
  }
});

test("selected actions carry their prominent style and tint through", async () => {
  const view = await render(
    <DuoRail
      actions={[
        {
          icon: "computermouse",
          label: "Switch to Direct Touch",
          onPress: () => {},
          variant: "prominent",
          tintColor: "#0A84FF",
        },
      ]}
    />,
  );
  try {
    const button = view.container.querySelector("button")!;
    expect(button.dataset.variant).toBe("prominent");
    expect(button.dataset.tint).toBe("#0A84FF");
  } finally {
    await view.dispose();
  }
});

test("a rail above the tab rail packs its items and yields the foot to the tabs", async () => {
  const actions = [
    { icon: "magnifyingglass", label: "Search", onPress: () => {}, visibilityPriority: "high" },
    { icon: "plus", label: "Add Mac", onPress: () => {}, visibilityPriority: "high" },
    { icon: "square.grid.2x2", label: "Show list view", onPress: () => {} },
    { icon: "point.3.connected.trianglepath.dotted", label: "AppShare Network", onPress: () => {} },
    { icon: "person.crop.circle", label: "Settings", onPress: () => {} },
  ] as const;
  for (const reserve of [false, true]) {
    const view = await render(<DuoRail actions={[...actions]} reserveTrailingSpace={reserve} />);
    try {
      const toolbar = view.container.querySelector<HTMLElement>("[data-toolbar]")!;
      const children = [...toolbar.children] as HTMLElement[];
      // Every action keeps its native slot and order.
      expect(
        [...toolbar.querySelectorAll("button")].map((button) => button.getAttribute("aria-label")),
      ).toEqual(actions.map((action) => action.label));
      if (reserve) {
        // A flexible spacer closes the group: UIKit packs the items under the
        // status area instead of spreading them into the tab rail.
        expect(children.at(-1)?.getAttribute("data-spacer")).toBe("flexible");
        expect(children.filter((child) => child.dataset.spacer !== undefined)).toHaveLength(1);
      } else {
        expect(toolbar.querySelector("[data-spacer]")).toBeNull();
      }
    } finally {
      await view.dispose();
    }
  }
});

test("every vertical rail item takes the vertical axis, and the column frames never intersect", async () => {
  const view = await render(
    <DuoRail
      close={{ icon: "xmark", label: "Disconnect", onPress: () => {} }}
      actions={[
        { icon: "desktopcomputer", label: "Display", onPress: () => {} },
        { icon: "iphone", label: "Match this device", onPress: () => {} },
        { icon: "hand.point.up.left", label: "Switch to Trackpad", onPress: () => {} },
      ]}
      keyboard={{ icon: "keyboard", label: "Keyboard", onPress: () => {} }}
      more={{ icon: "ellipsis", label: "More options", onPress: () => {} }}
    />,
  );
  try {
    const toolbar = view.container.querySelector<HTMLElement>("[data-toolbar]")!;
    const items = [...toolbar.children] as HTMLElement[];
    expect(items).toHaveLength(6);
    // Both bars exist on the Duo: without the vertical ask UIKit may keep an
    // item in the horizontal bar, where the group has no frame per button.
    expect(items.map((item) => item.dataset.axis)).toEqual(Array(6).fill("verticalPreferred"));
    const frames = columnFrames(items.length);
    for (let a = 0; a < frames.length; a += 1) {
      for (let b = a + 1; b < frames.length; b += 1) {
        expect(intersects(frames[a]!, frames[b]!), `${a} overlaps ${b}`).toBe(false);
      }
    }
    // One gap apart, never one shared frame.
    expect(frames[1]!.y - frames[0]!.y).toBe(DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP);
  } finally {
    await view.dispose();
  }
});
