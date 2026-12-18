/**
 * The iOS choice control: the native UISegmentedControl from T3NativeControls,
 * driven with labels, the picked index and the disabled segments. It keeps
 * UIKit's own appearance, so no track or segment fill is forced from JS.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => {
  const props: Record<string, unknown>[] = [];
  const View = (next: Record<string, unknown>) => {
    props.push(next);
    return null;
  };
  return { props, View };
});

vi.mock("expo", () => ({
  requireNativeView: () => native.View,
}));
vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

import { MirrorSegmentedControl } from "./MirrorSegmentedControl.ios";

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  native.props.length = 0;
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(node: ReactNode) {
      await act(async () => root.render(node));
    },
    props: () => native.props[native.props.length - 1]!,
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("drives the native segmented control with the app tint and disabled segments", async () => {
  const onChange = vi.fn();
  const screen = setup();
  try {
    await screen.mount(
      <MirrorSegmentedControl
        accessibilityLabel="Frame rate"
        labels={["Auto", "60 fps", "120 fps"]}
        selectedIndex={1}
        disabledIndices={[2]}
        onChange={onChange}
      />,
    );
    const props = screen.props();
    expect(props.labels).toEqual(["Auto", "60 fps", "120 fps"]);
    expect(props.selectedIndex).toBe(1);
    expect(props.disabledIndices).toEqual([2]);
    expect(props.accessibilityLabel).toBe("Frame rate");
    // The dark appearance matches the always-dark menu; UIKit keeps the tint.
    expect(props.appearance).toBe("dark");
    expect(props).not.toHaveProperty("trackColor");
    expect(props).not.toHaveProperty("selectedColor");
    expect(props).not.toHaveProperty("textColor");
    expect(props).not.toHaveProperty("mutedColor");

    const select = (index: number) =>
      act(() =>
        (props.onSelectionChange as (event: { nativeEvent: { index: number } }) => void)({
          nativeEvent: { index },
        }),
      );
    await select(2);
    expect(onChange).not.toHaveBeenCalled();
    await select(0);
    expect(onChange).toHaveBeenCalledExactlyOnceWith(0);
  } finally {
    await screen.dispose();
  }
});

it("ignores every segment while the whole control is disabled", async () => {
  const onChange = vi.fn();
  const screen = setup();
  try {
    await screen.mount(
      <MirrorSegmentedControl
        labels={["Fit", "Fill"]}
        selectedIndex={0}
        disabled
        onChange={onChange}
      />,
    );
    const props = screen.props();
    expect(props.pointerEvents).toBe("none");
    // The row's 0.38 wash is the only one: no segment is disabled natively.
    expect(props.disabledIndices).toEqual([]);
    expect(props.style).toEqual({ height: 32 });
    await act(() =>
      (props.onSelectionChange as (event: { nativeEvent: { index: number } }) => void)({
        nativeEvent: { index: 1 },
      }),
    );
    expect(onChange).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});
