/**
 * The in-window overlay host: one entry per portal instance, in mount order,
 * re-projected in place, and removed only when that portal unmounts.
 */

import { act, memo } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: {
      readonly children?: React.ReactNode;
      readonly className?: string;
      readonly pointerEvents?: string;
    }) => React.createElement("div", { "data-class": props.className }, props.children),
  };
});

import { OverlayPortal, OverlayPortalHost } from "./OverlayPortal";

// Memoized and keyed so re-rendering (or unmounting) A leaves B untouched: if B
// re-projected too, it would land after A and hide a restack.
const Later = memo(function Later() {
  return (
    <OverlayPortal>
      <span>B</span>
    </OverlayPortal>
  );
});

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const render = (portals: React.ReactNode) => act(() => root.render(<>{portals}</>));
  return {
    container,
    render,
    texts: () => [...container.querySelectorAll("span")].map((node) => node.textContent),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

it("renders nothing when no portal is mounted", () => {
  using state = setup();
  state.render(<OverlayPortalHost />);
  expect(state.container.innerHTML).toBe("");
});

it("renders two portals in mount order, once each", () => {
  using state = setup();
  state.render(
    <>
      <OverlayPortal key="a">
        <span>A</span>
      </OverlayPortal>
      <OverlayPortal key="b">
        <span>B</span>
      </OverlayPortal>
      <OverlayPortalHost />
    </>,
  );
  expect(state.texts()).toEqual(["A", "B"]);
});

it("re-projects a portal in place when its children change", () => {
  using state = setup();
  const tree = (a: string) => (
    <>
      <OverlayPortal key="a">
        <span>{a}</span>
      </OverlayPortal>
      <Later key="b" />
      <OverlayPortalHost />
    </>
  );
  state.render(tree("A1"));
  state.render(tree("A2"));
  expect(state.texts()).toEqual(["A2", "B"]);
});

it("leaves the later portal in place when an earlier one unmounts", () => {
  using state = setup();
  state.render(
    <>
      <OverlayPortal key="a">
        <span>A</span>
      </OverlayPortal>
      <Later key="b" />
      <OverlayPortalHost />
    </>,
  );
  state.render(
    <>
      <Later key="b" />
      <OverlayPortalHost />
    </>,
  );
  expect(state.texts()).toEqual(["B"]);
});

it("renders two portals with identical children", () => {
  using state = setup();
  state.render(
    <>
      <OverlayPortal key="a">
        <span>same</span>
      </OverlayPortal>
      <OverlayPortal key="b">
        <span>same</span>
      </OverlayPortal>
      <OverlayPortalHost />
    </>,
  );
  expect(state.texts()).toEqual(["same", "same"]);
});
