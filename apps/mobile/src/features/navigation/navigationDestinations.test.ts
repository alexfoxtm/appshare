import { expect, it } from "vite-plus/test";

import {
  activeRootDestinationId,
  isHomeTabDestination,
  ROOT_NAVIGATION_DESTINATIONS,
  shouldShowRootNavigation,
} from "./navigationDestinations";

it("hosts the existing root destinations as tabs", () => {
  expect(ROOT_NAVIGATION_DESTINATIONS.map((destination) => destination.id)).toEqual([
    "favorites",
    "devices",
    "windows",
    "settings",
  ]);
  expect(new Set(ROOT_NAVIGATION_DESTINATIONS.map((destination) => destination.id)).size).toBe(
    ROOT_NAVIGATION_DESTINATIONS.length,
  );
  for (const destination of ROOT_NAVIGATION_DESTINATIONS) {
    expect(destination.icon).toBeTruthy();
    expect(destination.label).toBeTruthy();
  }
});

it("keeps the surface off the full-screen Mirror and Terminal routes", () => {
  expect(shouldShowRootNavigation("Mirror")).toBe(false);
  expect(shouldShowRootNavigation("HomeTerminal")).toBe(false);
  expect(shouldShowRootNavigation("Connections")).toBe(true);
  expect(shouldShowRootNavigation("SettingsAppearance")).toBe(true);
  expect(shouldShowRootNavigation(undefined)).toBe(false);
});

it("marks the active destination from the route and home tab", () => {
  expect(activeRootDestinationId("Connections", "favorites")).toBe("favorites");
  expect(activeRootDestinationId("Connections", "devices")).toBe("devices");
  expect(activeRootDestinationId("Connections", "windows")).toBe("windows");
  expect(activeRootDestinationId("SettingsAppearance", "devices")).toBe("settings");
  expect(activeRootDestinationId("SettingsAppShareNetwork", "devices")).toBe("settings");
  expect(activeRootDestinationId("SettingsOpenSourceLicense", "devices")).toBe("settings");
  expect(activeRootDestinationId("Mirror", "devices")).toBeNull();
  expect(activeRootDestinationId(undefined, "devices")).toBeNull();
});

it("separates the home tabs from the settings destination", () => {
  expect(isHomeTabDestination("favorites")).toBe(true);
  expect(isHomeTabDestination("devices")).toBe(true);
  expect(isHomeTabDestination("windows")).toBe(true);
  expect(isHomeTabDestination("settings")).toBe(false);
});
