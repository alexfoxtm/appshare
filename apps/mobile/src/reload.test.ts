import { afterEach, expect, it, vi } from "vite-plus/test";

import { reloadApp } from "./reload";

const mocks = vi.hoisted(() => ({
  devReload: vi.fn(),
  updateReload: vi.fn(async () => {}),
}));

vi.mock("react-native", () => ({ DevSettings: { reload: mocks.devReload } }));
vi.mock("expo-updates", () => ({ reloadAsync: mocks.updateReload }));

afterEach(() => {
  vi.unstubAllGlobals();
  vi.clearAllMocks();
});

it("reloads through dev settings in development", async () => {
  vi.stubGlobal("__DEV__", true);
  await reloadApp();
  expect(mocks.devReload).toHaveBeenCalledOnce();
  expect(mocks.updateReload).not.toHaveBeenCalled();
});

it("reloads through expo-updates in a shipped build", async () => {
  vi.stubGlobal("__DEV__", false);
  await reloadApp();
  expect(mocks.updateReload).toHaveBeenCalledOnce();
  expect(mocks.devReload).not.toHaveBeenCalled();
});
