import { act } from "react";
import { createRoot } from "react-dom/client";
import type { ReactNode } from "react";
import { expect, it, vi } from "vite-plus/test";

/**
 * The JS text fallback (no native terminal view) must substitute prompt
 * symbols only when the active font lacks Nerd Font coverage: the System
 * monospace choice maps every separator and any other private-use codepoint
 * to a real glyph, while MesloLGS NF passes the prompt through untouched.
 */

const mocks = vi.hoisted(() => ({
  monoFontFamily: "ui-monospace",
  appTexts: [] as Array<{ readonly children?: ReactNode }>,
}));

vi.mock("expo", () => ({
  requireNativeView: () => {
    throw new Error("no native view");
  },
  requireOptionalNativeModule: () => ({}),
}));
vi.mock("react-native", () => ({
  View: ({ children }: { readonly children?: ReactNode }) => children,
  ScrollView: ({ children }: { readonly children?: ReactNode }) => children,
  TextInput: () => null,
  Pressable: ({ children }: { readonly children?: ReactNode }) => children,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: (props: { readonly children?: ReactNode }) => {
    mocks.appTexts.push(props);
    return null;
  },
}));
vi.mock("../../lib/typography", () => ({ MOBILE_TYPOGRAPHY: { label: { fontSize: 10 } } }));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    themeAppearance: "dark",
    themeId: "default",
    monoFontFamily: mocks.monoFontFamily,
  }),
}));
vi.mock("./terminalTheme", () => ({
  buildGhosttyThemeConfig: () => "theme",
  getMobileTerminalTheme: () => ({}),
}));
vi.mock("gt-react-native", () => ({ useGT: () => () => "" }));

import { TerminalSurface } from "./NativeTerminalSurface";

const PROMPT_BUFFER = "\uE0B0\uE0A5 ~/proj \uF00C";

function renderedBufferText(): string | undefined {
  const match = mocks.appTexts.find(
    (props) =>
      typeof props.children === "string" && (props.children as string).includes("~/proj"),
  );
  return match?.children as string | undefined;
}

async function renderWithMonoFont(family: string) {
  mocks.monoFontFamily = family;
  mocks.appTexts = [];
  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const root = createRoot(container as unknown as HTMLElement);
  await act(async () => {
    root.render(
      <TerminalSurface
        terminalKey="environment:thread:term-1"
        buffer={PROMPT_BUFFER}
        output={null}
        isRunning
        onInput={() => {}}
        onResize={() => {}}
      />,
    );
  });
  const text = renderedBufferText();
  await act(async () => root.unmount());
  vi.unstubAllGlobals();
  return text;
}

it("substitutes prompt symbols on the System font and passes Meslo through", async () => {
  expect(await renderWithMonoFont("ui-monospace")).toBe("▶? ~/proj ✓");
  expect(await renderWithMonoFont("MesloLGS-NF-Regular")).toBe(PROMPT_BUFFER);
});
