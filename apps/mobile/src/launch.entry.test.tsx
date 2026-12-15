import Module from "node:module";
import { act, createElement, type ComponentType, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const mocks = vi.hoisted(() => ({
  registerRootComponent: vi.fn(),
  hideSplash: vi.fn(async () => {}),
  updateReload: vi.fn(async () => {}),
  requiredIds: [] as string[],
}));

vi.mock("expo", () => ({ registerRootComponent: mocks.registerRootComponent }));
vi.mock("expo-splash-screen", () => ({ hideAsync: mocks.hideSplash }));
vi.mock("expo-updates", () => ({ reloadAsync: mocks.updateReload }));

// The entry point's side-effect imports pull native modules that do not exist in this test.
vi.mock("./features/development/render-counter-entry", () => ({}));
vi.mock("./i18n/intl-polyfills", () => ({}));
vi.mock("./features/files/text-decoder-polyfill", () => ({}));
vi.mock("./features/observability/observe", () => ({}));

vi.mock("react-native-safe-area-context", async () => {
  const React = await import("react");
  return {
    SafeAreaView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", { "data-safe-area": "true" }, props.children),
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    ScrollView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", { "data-scroll": "true" }, props.children),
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
    DevSettings: { reload: vi.fn() },
    LogBox: { ignoreAllLogs: vi.fn() },
    useColorScheme: () => "light",
    StyleSheet: { create: <T,>(styles: T) => styles },
  };
});

it("drives the real entry point: a startup module that throws still reaches the recovery UI", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  // index.ts loads startup through require(). Metro caches a module that threw while
  // evaluating and rethrows for the same id, so the intercepted load throws for startup
  // exactly as a retry inside the running app would see it.
  type Load = (request: string, parent: unknown, isMain: boolean) => unknown;
  const moduleInternals = Module as unknown as { _load: Load };
  const originalLoad = moduleInternals._load;
  moduleInternals._load = function (request: string, parent: unknown, isMain: boolean) {
    if (request === "./src/startup") {
      mocks.requiredIds.push(request);
      throw new Error("startup failed at /Users/alex/secret.ts?token=abc");
    }
    return originalLoad.call(this, request, parent, isMain);
  };
  try {
    await import("../index");

    const AppLaunchRoot = mocks.registerRootComponent.mock.calls[0]?.[0] as
      | ComponentType
      | undefined;
    expect(AppLaunchRoot).toBeDefined();

    (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
    const container = document.createElement("div");
    const root = createRoot(container);
    await act(async () => {
      root.render(createElement(AppLaunchRoot as ComponentType));
    });

    // The failure came from the entry point's own startup load, not from a later stage.
    expect(mocks.requiredIds).toContain("./src/startup");
    expect(container.textContent).toContain("The app couldn't start");
    expect(container.textContent).toContain(
      "Something went wrong while starting the app. Try again, or close and reopen it.",
    );
    expect(container.textContent).not.toContain("secret");
    expect(mocks.hideSplash).toHaveBeenCalled();
    expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "error"]]);
    await act(async () => root.unmount());
  } finally {
    moduleInternals._load = originalLoad;
  }
});
