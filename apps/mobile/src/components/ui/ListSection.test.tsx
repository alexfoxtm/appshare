/**
 * One leading column for a grouped list: the section heading, the row's text and readout, and
 * the footnote under it all start at the row inset, on both platforms.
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
    useWindowDimensions: () => ({ fontScale: 1, scale: 2, width: 1024, height: 1366 }),
    View: (props: { readonly children?: React.ReactNode; readonly className?: string }) =>
      React.createElement("div", { "data-class": props.className }, props.children),
  };
});

vi.mock("./AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: React.ReactNode; readonly className?: string }) =>
      React.createElement("span", { "data-class": props.className }, props.children),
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

it("starts the heading, row text, readout and footnote on the row's text column", () => {
  const column = MOBILE_LIST_TEXT_COLUMN.className;
  for (const platform of ["ios", "android"] as const) {
    env.platform = platform;
    using state = setup(
      <ListSection title="Connection" footer="Connected locally.">
        <ListRowLayout label="Interface" detail="en0" />
      </ListSection>,
    );

    const heading = state.text("Connection")!;
    expect(heading.parentElement!.getAttribute("data-class")).toContain(column);

    const row = state.container.querySelector('[data-class*="min-h-14"]')!;
    expect(row.getAttribute("data-class")).toContain(column);

    const readout = state.text("en0")!;
    expect(readout.closest(`[data-class*="${column}"]`)).toBe(row);

    const footnote = state.text("Connected locally.")!;
    expect(footnote.getAttribute("data-class")).toContain(column);
  }
});
