import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { PairingScanCard } from "./PairingScanCard";

/**
 * The real scan card, not a stand-in: the confirm step before the scanner was
 * removed on the strength of the words this card shows.
 */
vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Pressable: (props: {
      readonly children?: ReactNode;
      readonly accessibilityLabel?: string;
      readonly accessibilityHint?: string;
      readonly accessibilityRole?: string;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement(
        "button",
        {
          "aria-label": props.accessibilityLabel,
          "aria-disabled": props.disabled,
          "data-hint": props.accessibilityHint,
          "data-role": props.accessibilityRole,
          onClick: props.onPress,
        },
        props.children,
      ),
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    StyleSheet: { absoluteFill: {} },
  };
});

vi.mock("react-native-svg", () => ({
  default: () => null,
  Defs: () => null,
  RadialGradient: () => null,
  Rect: () => null,
  Stop: () => null,
}));

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("../../lib/cn", () => ({
  cn: (...parts: Array<string | false | undefined>) => parts.filter(Boolean).join(" "),
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark" }),
}));

function render(props: { disabled: boolean; onScanPress: () => void }) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<PairingScanCard {...props} />));
  return {
    container,
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  document.body.innerHTML = "";
});

it("says Scan to connect and that it connects to the Mac showing the code", () => {
  using card = render({ disabled: false, onScanPress: () => {} });
  const button = card.container.querySelector("button")!;
  expect(button.getAttribute("aria-label")).toBe("Scan to connect");
  expect(button.getAttribute("data-hint")).toBe(
    "Opens the scanner and connects to the Mac that shows the code.",
  );
  expect(button.getAttribute("data-role")).toBe("button");
  // The visible words carry the same promise as the spoken label.
  expect(card.container.textContent).toContain("Scan to connect");
  expect(card.container.textContent).toContain("Connects to the Mac showing the code.");
});

it("presses while enabled and keeps its name and disabled state while busy", () => {
  const press = vi.fn();
  using enabled = render({ disabled: false, onScanPress: press });
  act(() => enabled.container.querySelector("button")!.click());
  expect(press).toHaveBeenCalledOnce();

  using disabled = render({ disabled: true, onScanPress: press });
  const button = disabled.container.querySelector("button")!;
  // A running scan still leaves a named, dimmed control, not an unnamed card.
  expect(button.getAttribute("aria-label")).toBe("Scan to connect");
  expect(button.getAttribute("data-hint")).toBe(
    "Opens the scanner and connects to the Mac that shows the code.",
  );
  expect(button.getAttribute("data-role")).toBe("button");
  expect(button.getAttribute("aria-disabled")).toBe("true");
});
