// @vitest-environment jsdom

import { act, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const preferences = vi.hoisted(() => ({ language: "de" as string, ready: true }));
const save = vi.hoisted(() => vi.fn(async () => undefined));

vi.mock("@effect/atom-react", () => ({
  useAtomValue: () => ({ _tag: "Success", waiting: !preferences.ready, value: {} }),
}));

vi.mock("effect/reactivity", () => ({
  AsyncResult: { isSuccess: (result: { _tag: string }) => result._tag === "Success" },
}));

vi.mock("../../state/preferences", () => ({
  mobilePreferencesAtom: {},
  saveMobilePreferences: {},
}));

vi.mock("../../state/use-atom-command", () => ({ useAtomCommand: () => save }));

vi.mock("../../i18n/I18nProvider", () => ({
  useLanguagePreference: () => preferences.language,
}));

vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));

vi.mock("../../components/ui/ScreenScrollView", () => ({
  ScreenScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("../../components/ui/ListChoiceRow", () => ({
  ListChoiceRow: ({
    label,
    selected,
    disabled,
    onPress,
  }: {
    label: string;
    selected: boolean;
    disabled?: boolean;
    onPress: () => void;
  }) => (
    <button
      type="button"
      role="radio"
      aria-checked={selected}
      aria-label={label}
      disabled={disabled}
      onClick={onPress}
    >
      {label}
    </button>
  ),
}));

vi.mock("./components/SettingsRow", () => ({
  SettingsRow: ({ label, value }: { label: string; value?: string }) => (
    <span>
      {label}: {value}
    </span>
  ),
}));

vi.mock("./components/SettingsScreen", () => ({
  SettingsScreen: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("./components/SettingsSection", () => ({
  SettingsSection: ({ children }: { children?: ReactNode }) => <section>{children}</section>,
}));

import {
  LanguageSettingsSection,
  SettingsLanguageRouteScreen,
} from "./SettingsLanguageRouteScreen";

async function mount(ui: ReactElement) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(ui));
  return {
    container,
    async renderAgain(next: ReactElement) {
      await act(async () => root.render(next));
    },
    async unmount() {
      await act(async () => root.unmount());
    },
  };
}

const rows = (container: HTMLElement) =>
  [...container.querySelectorAll<HTMLButtonElement>('button[role="radio"]')].map((row) => ({
    label: row.getAttribute("aria-label"),
    checked: row.getAttribute("aria-checked") === "true",
    disabled: row.disabled,
  }));

it("lists System default first, then every language in its own name, marking the saved one", async () => {
  preferences.language = "de";
  preferences.ready = true;
  const screen = await mount(<SettingsLanguageRouteScreen />);
  const listed = rows(screen.container);
  expect(listed[0]).toEqual({ label: "System default", checked: false, disabled: false });
  expect(listed[1]).toEqual({ label: "English", checked: false, disabled: false });
  expect(listed.map((row) => row.label)).toContain("Deutsch");
  expect(listed.map((row) => row.label)).toContain("日本語");
  expect(listed.filter((row) => row.checked)).toEqual([
    { label: "Deutsch", checked: true, disabled: false },
  ]);
  await screen.unmount();
});

it("marks System default when the saved choice follows the device", async () => {
  preferences.language = "system";
  const screen = await mount(<SettingsLanguageRouteScreen />);
  expect(rows(screen.container).filter((row) => row.checked)).toEqual([
    { label: "System default", checked: true, disabled: false },
  ]);
  await screen.unmount();
});

it("disables the rows until the saved preferences are readable", async () => {
  preferences.language = "de";
  preferences.ready = false;
  const screen = await mount(<SettingsLanguageRouteScreen />);
  expect(rows(screen.container).every((row) => row.disabled)).toBe(true);
  expect(rows(screen.container).some((row) => row.checked)).toBe(false);
  await screen.unmount();
});

it("saves the pressed language", async () => {
  preferences.language = "de";
  preferences.ready = true;
  save.mockClear();
  const screen = await mount(<SettingsLanguageRouteScreen />);
  const japanese = [
    ...screen.container.querySelectorAll<HTMLButtonElement>('button[role="radio"]'),
  ].find((row) => row.getAttribute("aria-label") === "日本語");
  await act(async () => japanese?.click());
  expect(save).toHaveBeenCalledWith({ language: "ja" });
  await screen.unmount();
});

it("shows the current choice on the Settings row", async () => {
  preferences.language = "ja";
  const screen = await mount(<LanguageSettingsSection />);
  expect(screen.container.textContent).toBe("Language: 日本語");
  preferences.language = "system";
  await screen.renderAgain(<LanguageSettingsSection />);
  expect(screen.container.textContent).toBe("Language: System default");
  await screen.unmount();
});
