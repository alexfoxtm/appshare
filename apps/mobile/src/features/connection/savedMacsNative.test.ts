import { expect, it, vi } from "vite-plus/test";

const expo = vi.hoisted(() => ({
  android: process.env.T3_MOBILE_TEST_PLATFORM === "android",
  listHomeMacs: vi.fn(),
  forgetHomeMac: vi.fn(),
}));
vi.mock("react-native", () => ({
  Platform: { OS: expo.android ? "android" : "ios", Version: 34 },
}));
vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) =>
    name === (expo.android ? "AppShareHome" : "AppShareNetwork") ? expo : null,
}));

const row = {
  macId: "0123456789ABCDEF",
  name: "Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
};

it("lists without scanner or decoder and names only the selected revision", async () => {
  const { readSavedMacs, readDisconnectName } = await import("./savedMacsNative");
  const { home } = await import("../../connection/homePairing");
  expo.listHomeMacs.mockResolvedValue({ status: "ready", rows: [row] });
  expect(await readSavedMacs()).toEqual({ status: "ready", rows: [row] });
  expect(await readDisconnectName(row, "owner")).toBe("Studio");
  expect(await readDisconnectName({ ...row, revision: "r2" }, "owner")).toBeNull();
  expo.forgetHomeMac.mockResolvedValue({ status: "stale" });
  expect(await home.forgetHomeMac(row.macId, row.revision)).toEqual({ status: "stale" });
  expect(expo.forgetHomeMac).toHaveBeenCalledExactlyOnceWith(row.macId, row.revision);
});

it("rejects malformed or conflicting lists and never imports an Android overlay", async () => {
  const { readSavedMacs } = await import("./savedMacsNative");
  for (const rows of [
    [row, row],
    [{ ...row, peer: "extra" }],
    [{ ...row, revision: " " }],
    [{ ...row, name: "bad\nname" }],
    [{ ...row, macId: "short" }],
  ]) {
    expo.listHomeMacs.mockResolvedValue({ status: "ready", rows });
    expect(await readSavedMacs()).toEqual({ status: "unreadable" });
  }
  for (const source of ["legacy", "network"]) {
    expo.listHomeMacs.mockResolvedValue({ status: "ready", rows: [{ ...row, source }] });
    expect((await readSavedMacs()).status).toBe(expo.android ? "unreadable" : "ready");
  }
  expo.listHomeMacs.mockResolvedValue({ status: "locked" });
  expect(await readSavedMacs()).toEqual({ status: "locked" });
});
