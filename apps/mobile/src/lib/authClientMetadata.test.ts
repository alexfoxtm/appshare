import type { AuthClientPresentationMetadata } from "@t3tools/contracts";
import { expect, test, vi } from "vite-plus/test";

import { authClientMetadata } from "./authClientMetadata";

const device = vi.hoisted(() => ({
  deviceType: null as number | null,
  osVersion: null as string | null,
  modelName: null as string | null,
}));

const platform = vi.hoisted(() => ({ os: "ios" as string }));

vi.mock("expo-device", () => ({
  DeviceType: { UNKNOWN: 0, PHONE: 1, TABLET: 2, TV: 3, DESKTOP: 4 },
  get deviceType() {
    return device.deviceType;
  },
  get osVersion() {
    return device.osVersion;
  },
  get modelName() {
    return device.modelName;
  },
}));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
}));

type Row = {
  name: string;
  deviceType: number | null;
  osVersion: string | null;
  modelName: string | null;
  platformOs: string;
  appVersion?: string;
  expected: AuthClientPresentationMetadata;
};

const rows: Row[] = [
  {
    name: "a tablet registers as a tablet",
    deviceType: 2,
    osVersion: "17.4.1",
    modelName: "iPad Pro",
    platformOs: "ios",
    appVersion: "1.0.0",
    expected: {
      label: "AppShare Mobile",
      deviceType: "tablet",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPad Pro",
      surface: "mobile",
      appVersion: "1.0.0",
    },
  },
  {
    name: "a phone registers as mobile",
    deviceType: 1,
    osVersion: "18.0",
    modelName: "iPhone 16",
    platformOs: "ios",
    appVersion: "1.0.0",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 18,
      deviceModel: "iPhone 16",
      surface: "mobile",
      appVersion: "1.0.0",
    },
  },
  {
    name: "any other device type is unknown",
    deviceType: 3,
    osVersion: "17.4.1",
    modelName: "Apple TV",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "unknown",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "Apple TV",
      surface: "mobile",
    },
  },
  {
    name: "a missing device type is unknown",
    deviceType: null,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "unknown",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "Android reports its platform and a trimmed model",
    deviceType: 1,
    osVersion: "14.2",
    modelName: "  Pixel 8  ",
    platformOs: "android",
    appVersion: "2.1.0",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "Android",
      osMajorVersion: 14,
      deviceModel: "Pixel 8",
      surface: "mobile",
      appVersion: "2.1.0",
    },
  },
  {
    name: "another platform reports no os",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "web",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "a dotted OS version keeps its major part",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "an empty OS version is omitted",
    deviceType: 1,
    osVersion: "",
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "a non-numeric OS version is omitted",
    deviceType: 1,
    osVersion: "abc",
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "a zero OS version is omitted",
    deviceType: 1,
    osVersion: "0",
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "a missing OS version is omitted",
    deviceType: 1,
    osVersion: null,
    modelName: "iPhone 16",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "a blank model is omitted",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "   ",
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      surface: "mobile",
    },
  },
  {
    name: "a missing model is omitted",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: null,
    platformOs: "ios",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      surface: "mobile",
    },
  },
  {
    name: "an app version is included",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "ios",
    appVersion: "1.2.3",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
      appVersion: "1.2.3",
    },
  },
  {
    name: "a missing app version is omitted",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "ios",
    appVersion: undefined,
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
  {
    name: "an empty app version is omitted",
    deviceType: 1,
    osVersion: "17.4.1",
    modelName: "iPhone 16",
    platformOs: "ios",
    appVersion: "",
    expected: {
      label: "AppShare Mobile",
      deviceType: "mobile",
      os: "iOS",
      osMajorVersion: 17,
      deviceModel: "iPhone 16",
      surface: "mobile",
    },
  },
];

test.each(rows)(
  "$name",
  ({ deviceType, osVersion, modelName, platformOs, appVersion, expected }) => {
    device.deviceType = deviceType;
    device.osVersion = osVersion;
    device.modelName = modelName;
    platform.os = platformOs;

    expect(authClientMetadata(appVersion)).toStrictEqual(expected);
  },
);
