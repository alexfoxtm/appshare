import { act, type ComponentType, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

// Startup mounts registries while it evaluates; the entry point must survive it throwing.
vi.mock("./src/startup", () => {
  throw new Error("startup failed");
});
vi.mock("./src/features/development/render-counter-entry", () => ({}));
vi.mock("./src/i18n/intl-polyfills", () => ({}));
vi.mock("./src/features/files/text-decoder-polyfill", () => ({}));
vi.mock("./src/features/observability/observe", () => ({}));

const mocks = vi.hoisted(() => ({
  registerRoot: vi.fn(),
  hideSplash: vi.fn(async () => {}),
}));

vi.mock("expo", () => ({ registerRootComponent: mocks.registerRoot }));
vi.mock("expo-splash-screen", () => ({ hideAsync: mocks.hideSplash }));
vi.mock("expo-updates", () => ({ reloadAsync: vi.fn(async () => {}) }));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    LogBox: { ignoreAllLogs: vi.fn() },
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    Text: (props: { readonly children?: ReactNode; readonly accessibilityRole?: string }) =>
      React.createElement("span", { role: props.accessibilityRole }, props.children),
    Pressable: (props: {
      readonly children?: ReactNode;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement(
        "button",
        { disabled: props.disabled, onClick: props.onPress },
        props.children,
      ),
    ScrollView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    DevSettings: { reload: vi.fn() },
    useColorScheme: () => "light",
    StyleSheet: { create: <T,>(styles: T) => styles },
  };
});

vi.mock("react-native-safe-area-context", () => {
  const React = require("react") as typeof import("react");
  return {
    SafeAreaView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

it("registers a root that recovers when startup throws during evaluation", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  // The startup module cannot even evaluate in this test.
  await expect(import("./src/startup")).rejects.toThrow();

  await import("./index");
  expect(mocks.registerRoot).toHaveBeenCalledOnce();
  const Root = mocks.registerRoot.mock.calls[0]?.[0] as ComponentType;

  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<Root />);
  });

  expect(container.textContent).toContain("The app couldn't start");
  expect(container.textContent).toContain("Something went wrong while starting the app.");
  expect(container.textContent).toContain("Try again");
  expect(mocks.hideSplash).toHaveBeenCalled();
  await act(async () => root.unmount());
});
