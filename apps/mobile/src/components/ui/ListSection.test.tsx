/**
 * One leading column for a grouped list: the section heading, the row's text and readout, and
 * the footnote under it all start at the same rail, with or without an icon in the row.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({ platform: "ios" as "ios" | "android" }));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: {
      get OS() {
        return env.platform;
      },
      isPad: false,
    },
    View: (props: {
      readonly children?: React.ReactNode;
      readonly className?: string;
      readonly style?: React.CSSProperties;
      readonly testID?: string;
    }) =>
      React.createElement(
        "div",
        {
          "data-class": props.className,
          "data-testid": props.testID,
          style: props.style,
        },
        props.children,
      ),
  };
});

vi.mock("./AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly className?: string;
      readonly style?: React.CSSProperties;
    }) =>
      React.createElement(
        "span",
        { "data-class": props.className, style: props.style },
        props.children,
      ),
  };
});

vi.mock("./AppSymbol", async () => {
  const React = await import("react");
  return {
    SymbolView: (props: { readonly name: string }) =>
      React.createElement("i", { "data-icon": props.name }),
  };
});

import { MOBILE_LIST_TEXT_COLUMN } from "../../lib/designTokens";
import { ListRowLayout } from "./ListRowLayout";
import { ListSection } from "./ListSection";

function setup(element: React.ReactElement) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(element));
  return {
    container,
    text: (content: string) =>
      [...container.querySelectorAll("span")].find((node) => node.textContent === content) ?? null,
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

const rail = `${MOBILE_LIST_TEXT_COLUMN.rail}px`;

it.each([
  ["an iconless row", undefined],
  ["a row with an icon", "wifi" as const],
])("starts the heading, row text, readout and footnote on one rail for %s", (_name, icon) => {
  for (const platform of ["ios", "android"] as const) {
    env.platform = platform;
    using state = setup(
      <ListSection title="Connection" footer="Connected locally.">
        <ListRowLayout icon={icon} label="Interface" detail="en0" />
      </ListSection>,
    );

    const heading = state.text("Connection")!;
    expect((heading.parentElement as HTMLElement).style.paddingLeft).toBe(rail);

    const column = state.container.querySelector('[data-testid="list-row-text-column"]');
    expect(column).not.toBeNull();
    expect((column as HTMLElement).style.paddingLeft).toBe(rail);

    const label = state.text("Interface")!;
    expect(label.closest('[data-testid="list-row-text-column"]')).toBe(column);

    const readout = state.text("en0")!;
    expect(readout.closest('[data-testid="list-row-text-column"]')).toBe(column);
    expect(readout.getAttribute("data-class")).not.toContain("text-right");

    const mark = state.container.querySelector("i[data-icon]");
    if (icon) {
      expect(mark).not.toBeNull();
      const slot = mark!.parentElement as HTMLElement;
      expect(slot.style.left).toBe(`${MOBILE_LIST_TEXT_COLUMN.inset}px`);
      const slotClass = slot.getAttribute("data-class") ?? "";
      const slotTokens = slotClass.split(/\s+/);
      // Out of flow: an icon left in the row would push the label past the rail.
      expect(slotClass).toContain("absolute");
      expect(slot.closest('[data-testid="list-row-text-column"]')).toBeNull();
      // Both insets and no fixed height: the slot fills the row, so the symbol centers.
      // A pinned slot (`top-0 bottom-0 size-6`) would still pass every check above.
      expect(slotTokens).toContain("inset-y-0");
      expect(slotTokens).not.toContain("top-0");
      expect(slotTokens.some((token) => /^(h-|size-)/.test(token))).toBe(false);
    } else {
      expect(mark).toBeNull();
    }

    const footnote = state.text("Connected locally.")!;
    expect((footnote as HTMLElement).style.paddingLeft).toBe(rail);
  }
});
