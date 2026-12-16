import { GTProvider, initializeGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";

import { FormattingLocaleContext } from "./formattingLocale";
import { DEFAULT_LOCALE } from "./locales";

initializeGT({ defaultLocale: DEFAULT_LOCALE });

/**
 * The app is English only: it reads neither the phone's language nor a saved
 * one, so the text and the dates, numbers and plurals the app formats stay
 * English on a phone set to anything else. Mounted once in App.
 */
export function I18nProvider(props: { readonly children: ReactNode }) {
  return (
    <GTProvider locale={DEFAULT_LOCALE} fallback={<View className="flex-1 bg-screen" />}>
      <FormattingLocaleContext value={DEFAULT_LOCALE}>{props.children}</FormattingLocaleContext>
    </GTProvider>
  );
}
