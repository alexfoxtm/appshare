// @vitest-environment jsdom

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";

const fixture = vi.hoisted(() => ({
  navigation: { isFocused: () => true, navigate: vi.fn() },
  getMacs: vi.fn<() => string>(),
  refresh: vi.fn<() => void>(),
}));

vi.mock("@react-navigation/native", () => ({ useNavigation: () => fixture.navigation }));
vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  isHomeMirrorAvailable: async () => true,
}));
vi.mock("expo", () => ({ requireOptionalNativeModule: () => fixture }));
vi.mock("react-native", () => ({
  AppState: {
    currentState: "active",
    addEventListener: (_event: string, refresh: () => void) => {
      fixture.refresh.mockImplementation(refresh);
      return { remove: () => fixture.refresh.mockReset() };
    },
  },
  Platform: { OS: "ios" },
  useWindowDimensions: () => ({ fontScale: 1 }),
  View: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: (props: {
    accessibilityLabel: string;
    onPress: () => void;
    children: ReactNode;
  }) => (
    <button aria-label={props.accessibilityLabel} onClick={props.onPress}>
      {props.children}
    </button>
  ),
}));

it("keeps same-name entries distinct and opens the exact saved Mac across refreshes", async () => {
  const first = { name: "Studio", macId: "opaque-a", peer: "peer-a" };
  const second = { name: "Studio", macId: "opaque-b", peer: "peer-b" };
  const office = { name: "Office", macId: "opaque-c" };
  const container = document.createElement("div");
  const root = createRoot(container);
  const checkRows = (expected: [string, string, string][]) => {
    const buttons = Array.from(container.querySelectorAll("button"));
    expect(buttons.map((button) => button.textContent)).toEqual(
      expected.map(([name, description]) => name + description),
    );
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual(
      expected.map(([name, description]) => `${name}, ${description}`),
    );
    fixture.navigation.navigate.mockClear();
    for (const button of buttons) button.click();
    expect(fixture.navigation.navigate.mock.calls).toEqual(
      expected.map(([, , macId]) => ["Mirror", { macId }]),
    );
  };

  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  try {
    const action = "View this Mac's screen";
    fixture.getMacs.mockReturnValue(JSON.stringify([second, office, first]));
    await act(async () => root.render(<SavedMacMirrorSection />));
    checkRows([
      ["Studio", `Entry 2 · ${action}`, second.macId],
      ["Office", action, office.macId],
      ["Studio", `Entry 1 · ${action}`, first.macId],
    ]);

    fixture.getMacs.mockReturnValue(JSON.stringify([first, second]));
    await act(async () => fixture.refresh());
    checkRows([
      ["Studio", `Entry 1 · ${action}`, first.macId],
      ["Studio", `Entry 2 · ${action}`, second.macId],
    ]);

    fixture.getMacs.mockReturnValue(JSON.stringify([second]));
    await act(async () => fixture.refresh());
    checkRows([["Studio", action, second.macId]]);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
  }
});
