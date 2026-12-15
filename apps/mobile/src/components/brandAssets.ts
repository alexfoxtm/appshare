import Constants from "expo-constants";

const appVariant = Constants.expoConfig?.extra?.appVariant;

export const APPSHARE_BRAND_MARK_SOURCE =
  appVariant === "development"
    ? require("../../../../assets/dev/appshare-web-apple-touch-180.png")
    : appVariant === "preview"
      ? require("../../../../assets/preview/appshare-web-apple-touch-180.png")
      : require("../../../../assets/prod/appshare-web-apple-touch-180.png");
