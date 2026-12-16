// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const gt = vi.hoisted(() => ({
  locale: undefined as string | undefined,
  config: undefined as { defaultLocale?: string; locales?: string[] } | undefined,
}));

vi.mock("gt-react-native", () => ({
  initializeGT: (config: { defaultLocale?: string; locales?: string[] }) => {
    gt.config = config;
  },
  GTProvider: ({ locale, children }: { locale?: string; children?: ReactNode }) => {
    gt.locale = locale;
    return <div>{children}</div>;
  },
}));

vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

import { useFormattingLocale } from "./formattingLocale";
import { I18nProvider } from "./I18nProvider";

function LocaleProbe() {
  return <span>{useFormattingLocale()}</span>;
}

it("is English whatever the phone or an older saved choice says", async () => {
  // The phone is Japanese and an older build saved Japanese. Nothing in the
  // provider may read either: no getNativeLocales, no saved language.
  vi.stubGlobal("navigator", { language: "ja-JP", languages: ["ja-JP"] });
  vi.stubGlobal("Intl", Intl);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(
      <I18nProvider>
        <LocaleProbe />
      </I18nProvider>,
    );
  });
  expect(gt.config).toEqual({ defaultLocale: "en" });
  expect(gt.locale).toBe("en");
  expect(container.textContent).toBe("en");
  await act(async () => root.unmount());
  vi.unstubAllGlobals();
});
