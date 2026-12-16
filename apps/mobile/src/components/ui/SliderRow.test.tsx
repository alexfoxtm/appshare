/**
 * The slider's spoken value: iOS hands VoiceOver the formatted value label, and
 * Android hands TalkBack the same label as Compose state semantics, so neither
 * falls back to announcing a bare percentage.
 */

import { act, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const textScale = vi.hoisted(() => ({ fontScale: 1 }));

const sliders = vi.hoisted(() => ({
  android: undefined as
    | {
        onValueChange?: (value: number) => void;
        onValueChangeFinished?: () => void;
      }
    | undefined,
  ios: undefined as
    | {
        onValueChange?: (value: number) => void;
        onEditingChanged?: (editing: boolean) => void;
      }
    | undefined,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    useWindowDimensions: () => ({ fontScale: textScale.fontScale }),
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

vi.mock("./AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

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
    Slider: (props: {
      readonly modifiers?: readonly unknown[];
      readonly onEditingChanged?: (editing: boolean) => void;
      readonly onValueChange?: (value: number) => void;
    }) => {
      sliders.ios = props;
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
    Slider: (props: {
      readonly modifiers?: readonly unknown[];
      readonly onValueChange?: (value: number) => void;
      readonly onValueChangeFinished?: () => void;
    }) => {
      sliders.android = props;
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
import { SliderRow as IosSliderRow } from "./SliderRow.tsx";

const props = {
  icon: "textformat.size" as const,
  label: "Text size",
  max: 20,
  min: 10,
  onChange: () => {},
  step: 1,
  value: 14,
  formatValue: (value: number) => `${value} pt`,
};

function setup(element: ReactElement) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(element));
  return {
    modifiers: (testId: string) =>
      JSON.parse(
        container.querySelector(`[data-testid="${testId}"]`)?.getAttribute("data-modifiers") ??
          "[]",
      ) as Array<Record<string, unknown>>,
    symbols: () =>
      Array.from(container.querySelectorAll("[data-symbol]"), (element) =>
        element.getAttribute("data-symbol"),
      ),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

it("drops the label icon at 2x text but keeps the slider's own icons", () => {
  const row = {
    ...props,
    minimumIcon: "textformat.size.smaller",
    maximumIcon: "textformat.size.larger",
  } as const;
  using regular = setup(<IosSliderRow {...row} />);
  expect(regular.symbols()).toEqual([
    "textformat.size",
    "textformat.size.smaller",
    "textformat.size.larger",
  ]);
  textScale.fontScale = 2;
  try {
    using large = setup(<IosSliderRow {...row} />);
    expect(large.symbols()).toEqual(["textformat.size.smaller", "textformat.size.larger"]);
  } finally {
    textScale.fontScale = 1;
  }
});

it("announces the formatted value on both platforms", () => {
  using ios = setup(<IosSliderRow {...props} />);
  using android = setup(<AndroidSliderRow {...props} />);

  expect(ios.modifiers("ios-slider")).toContainEqual({
    type: "accessibilityValue",
    value: "14 pt",
  });
  expect(android.modifiers("android-slider")).toContainEqual({
    type: "semantics",
    contentDescription: "Text size",
    stateDescription: "14 pt",
  });
});

it("announces the snapped draft during adjustment and commits on finish on both platforms", () => {
  const onChange = vi.fn();
  using ios = setup(<IosSliderRow {...props} onChange={onChange} />);
  using android = setup(<AndroidSliderRow {...props} onChange={onChange} />);

  act(() => sliders.ios?.onEditingChanged?.(true));
  act(() => sliders.ios?.onValueChange?.(15.4));
  act(() => sliders.android?.onValueChange?.(15.4));

  expect(ios.modifiers("ios-slider")).toContainEqual({
    type: "accessibilityValue",
    value: "15 pt",
  });
  expect(android.modifiers("android-slider")).toContainEqual({
    type: "semantics",
    contentDescription: "Text size",
    stateDescription: "15 pt",
  });
  expect(onChange).not.toHaveBeenCalled();

  act(() => sliders.ios?.onEditingChanged?.(false));
  act(() => sliders.android?.onValueChangeFinished?.());

  expect(onChange.mock.calls).toEqual([[15], [15]]);
  expect(ios.modifiers("ios-slider")).toContainEqual({
    type: "accessibilityValue",
    value: "14 pt",
  });
  expect(android.modifiers("android-slider")).toContainEqual({
    type: "semantics",
    contentDescription: "Text size",
    stateDescription: "14 pt",
  });
});
