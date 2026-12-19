import type { NativeStackNavigationOptions } from "@react-navigation/native-stack";

/**
 * Files is the root stack's only modal. Its header must be part of the modal's
 * first presentation: react-native-screens builds a modal's navigation bar when
 * it presents the modal, so a bar turned on later (AppBar's setOptions) never
 * reaches the sheet.
 */
export const FILES_ROUTE_OPTIONS: NativeStackNavigationOptions = {
  presentation: "modal",
  headerShown: true,
};
