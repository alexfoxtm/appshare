/**
 * Regression pin for the audit-round-2 slider fix: while a drag is in
 * progress the announced value must follow the snapped draft (formatted via
 * `formatValue`), not the last committed value; ending the edit commits the
 * snapped draft and clears the announcement back to the committed value.
 *
 * Mutation that must fail this pin: dropping the `draftValue` mirror (the
 * announcement stays at the committed value mid-drag), or reverting
 * `accessibilityValue`/`stateDescription` to a pre-computed label.
 */

import { act, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const iosCaptured = vi.hoisted(() => ({ props: null as IosSliderProps | null }));
const androidCaptured = vi.hoisted(() => ({ props: null as AndroidSliderProps | null }));

interface IosSliderProps {
  readonly modifiers?: readonly unknown[];
  readonly onValueChange?: (value: number) => void;
  readonly onEditingChanged?: (isEditing: boolean) => void;
}

interface AndroidSliderProps {
  readonly modifiers?: readonly unknown[];
  readonly onValueChange?: (value: number) => void;
  readonly onValueChangeFinished?: () => void;
}

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    useWindowDimensions: () => ({ fontScale: 1 }),
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("expo-haptics", () => ({ selectionAsync: async () => undefined }));

vi.mock("./AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("./AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("./useControlTheme", () => ({
  useControlTheme: () => ({
    colorScheme: "light",
    colors: { "--color-primary": "#000000" },
  }),
}));

vi.mock("@expo/ui/swift-ui", async () => {
  const React = await import("react");
  return {
    Host: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    Slider: (props: IosSliderProps) => {
      iosCaptured.props = props;
      return React.createElement("div", {
        "data-testid": "ios-slider",
        "data-modifiers": JSON.stringify(props.modifiers),
      });
    },
  };
});

vi.mock("@expo/ui/swift-ui/modifiers", () => ({
  tint: (value: string) => ({ type: "tint", value }),
  disabled: (value: boolean) => ({ type: "disabled", value }),
  accessibilityLabel: (value: string) => ({ type: "accessibilityLabel", value }),
  accessibilityValue: (value: string) => ({ type: "accessibilityValue", value }),
}));

vi.mock("@expo/ui/jetpack-compose", async () => {
  const React = await import("react");
  return {
    Host: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    Slider: (props: AndroidSliderProps) => {
      androidCaptured.props = props;
      return React.createElement("div", {
        "data-testid": "android-slider",
        "data-modifiers": JSON.stringify(props.modifiers),
      });
    },
  };
});

vi.mock("@expo/ui/jetpack-compose/modifiers", () => ({
  semantics: (params: Record<string, unknown>) => ({ type: "semantics", ...params }),
}));

import { SliderRow as AndroidSliderRow } from "./SliderRow.android";
import { SliderRow as IosSliderRow } from "./SliderRow";

// The pin targets the fixed props (`formatValue`); the cast keeps this file
// type-clean against the pre-fix API (`valueLabel`) so the failure without
// the fix is behavioral (the draft announcement never appears), not a
// compile break in the suite.
type RowProps = Parameters<typeof IosSliderRow>[0];
function props(onChange: (value: number) => void): RowProps {
  return {
    icon: "textformat.size",
    label: "Text size",
    max: 20,
    min: 10,
    onChange,
    step: 1,
    value: 14,
    formatValue: (value: number) => `${value} pt`,
  } as unknown as RowProps;
}

function setup(element: ReactElement, testId: string) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(element));
  return {
    modifiers: () =>
      JSON.parse(
        container.querySelector(`[data-testid="${testId}"]`)?.getAttribute("data-modifiers") ??
          "[]",
      ) as Array<Record<string, unknown>>,
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

function accessibilityValueOf(modifiers: Array<Record<string, unknown>>): unknown {
  return modifiers.find((entry) => entry["type"] === "accessibilityValue")?.["value"];
}

function stateDescriptionOf(modifiers: Array<Record<string, unknown>>): unknown {
  return modifiers.find((entry) => entry["type"] === "semantics")?.["stateDescription"];
}

it("announces the snapped draft while an iOS drag is in progress", () => {
  const onChange = vi.fn();
  using screen = setup(<IosSliderRow {...props(onChange)} />, "ios-slider");

  // Committed value before the drag.
  expect(accessibilityValueOf(screen.modifiers())).toBe("14 pt");

  // A touch editing session begins, then the drag moves off-step.
  act(() => iosCaptured.props?.onEditingChanged?.(true));
  act(() => iosCaptured.props?.onValueChange?.(16.7));
  expect(accessibilityValueOf(screen.modifiers())).toBe("17 pt");
  // The visible number follows the finger too, not only the announcement.
  expect(screen.text()).toContain("17 pt");

  // Ending the edit commits the snapped draft and clears the announcement.
  act(() => iosCaptured.props?.onEditingChanged?.(false));
  expect(onChange).toHaveBeenCalledTimes(1);
  expect(onChange).toHaveBeenCalledWith(17);
  expect(accessibilityValueOf(screen.modifiers())).toBe("14 pt");
});

it("announces the snapped draft while an Android drag is in progress", () => {
  const onChange = vi.fn();
  using screen = setup(<AndroidSliderRow {...props(onChange)} />, "android-slider");

  expect(stateDescriptionOf(screen.modifiers())).toBe("14 pt");

  act(() => androidCaptured.props?.onValueChange?.(16.7));
  expect(stateDescriptionOf(screen.modifiers())).toBe("17 pt");
  expect(screen.text()).toContain("17 pt");

  act(() => androidCaptured.props?.onValueChangeFinished?.());
  expect(onChange).toHaveBeenCalledTimes(1);
  expect(onChange).toHaveBeenCalledWith(17);
  expect(stateDescriptionOf(screen.modifiers())).toBe("14 pt");
});
