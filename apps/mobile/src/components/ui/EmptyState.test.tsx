import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { EmptyState } from "./EmptyState";

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("./AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly accessibilityRole?: string;
      readonly accessibilityLiveRegion?: string;
    }) =>
      React.createElement(
        "span",
        {
          role: props.accessibilityRole,
          "aria-live": props.accessibilityLiveRegion,
        },
        props.children,
      ),
  };
});

vi.mock("./Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});

function setup(element: React.ReactElement) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(element));
  return {
    container,
    text: () => container.textContent ?? "",
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    title: () => container.querySelector("[role='header']"),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

it("renders the card pattern with a header title, one detail and one action", () => {
  const onAction = vi.fn();
  using state = setup(
    <EmptyState
      title="Terminal unavailable"
      detail="Nothing to open."
      actionLabel="Retry"
      onAction={onAction}
    />,
  );
  expect(state.text()).toContain("Terminal unavailable");
  expect(state.text()).toContain("Nothing to open.");
  expect(state.title()?.getAttribute("aria-live")).toBe("polite");
  state.button("Retry")?.click();
  expect(onAction).toHaveBeenCalledOnce();
});

it("renders the plain pattern with the same accessibility shape", () => {
  using state = setup(
    <EmptyState variant="plain" title="No terminal sessions" detail="Open one from a thread." />,
  );
  expect(state.text()).toContain("No terminal sessions");
  expect(state.title()?.getAttribute("aria-live")).toBe("polite");
  expect(state.container.querySelector("button")).toBeNull();
});

it("keeps a supplied action node instead of inventing a button", () => {
  using state = setup(
    <EmptyState title="No Macs saved" detail="Pair a Mac." action={<button>Add Mac</button>} />,
  );
  expect(state.button("Add Mac")).not.toBeNull();
});
