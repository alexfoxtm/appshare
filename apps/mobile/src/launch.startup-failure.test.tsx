import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

// Startup mounts registries while it evaluates, so its evaluation is allowed to throw. The
// recovery UI must mount anyway: if launch imports startup, this whole file fails to load.
vi.mock("./startup", () => {
  throw new Error("startup failed");
});

vi.mock("expo-splash-screen", () => ({ hideAsync: vi.fn(async () => {}) }));
vi.mock("expo-updates", () => ({ reloadAsync: vi.fn(async () => {}) }));
vi.mock("react-native", async () => {
  const React = await import("react");
  return {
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

it("shows the recovery UI when startup throws synchronously", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  // The startup module cannot even evaluate in this test.
  await expect(import("./startup")).rejects.toThrow();

  const { createAppLoader, LaunchRoot } = await import("./launch");
  // The entry point loads startup inside the loader; a synchronous throw becomes a failed load.
  const loader = createAppLoader(() => {
    throw new Error("startup failed");
  });

  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<LaunchRoot loader={loader} />);
  });
  expect(container.textContent).toContain("The app couldn't start");
  expect(container.textContent).toContain("Something went wrong while starting the app.");
  await act(async () => root.unmount());
});
