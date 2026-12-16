import { expect, it, vi } from "vite-plus/test";

const expo = vi.hoisted(() => ({
  android: process.env.T3_MOBILE_TEST_PLATFORM === "android",
  listHomeMacs: vi.fn(),
  forgetHomeMac: vi.fn(),
  call: vi.fn(),
}));
vi.mock("react-native", () => ({
  Platform: { OS: expo.android ? "android" : "ios", Version: 34 },
}));
vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) =>
    name === "AppShareHome" ? (expo.android ? expo : null) : name === "AppShareNetwork" ? expo : null,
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
    [{ ...row, peer: "peer-one" }],
    [{ ...row, revision: " " }],
    [{ ...row, name: "bad\nname" }],
    [{ ...row, macId: "short" }],
    [{ ...row, source: "network", peer: "bad peer" }],
    [{ ...row, source: "network", peer: "" }],
  ]) {
    expo.listHomeMacs.mockResolvedValue({ status: "ready", rows });
    expect(await readSavedMacs()).toEqual({ status: "unreadable" });
  }
  // A Network record's own peer crosses as an exact ID on iOS; Android's
  // Saved Macs rows are Home Wi-Fi records and never carry one.
  expo.listHomeMacs.mockResolvedValue({
    status: "ready",
    rows: [{ ...row, source: "network", peer: "peer-one" }],
  });
  expect(await readSavedMacs()).toEqual(
    expo.android
      ? { status: "unreadable" }
      : { status: "ready", rows: [{ ...row, source: "network", peer: "peer-one" }] },
  );
  for (const source of ["legacy", "network"]) {
    expo.listHomeMacs.mockResolvedValue({ status: "ready", rows: [{ ...row, source }] });
    expect((await readSavedMacs()).status).toBe(expo.android ? "unreadable" : "ready");
  }
  expo.listHomeMacs.mockResolvedValue({ status: "locked" });
  expect(await readSavedMacs()).toEqual({ status: "locked" });
});

it("keeps only online stable peer ids from a status reply", async () => {
  const { parseOnlinePeers } = await import("./savedMacsNative");
  expect([
    ...(parseOnlinePeers({
      ok: true,
      state: "running",
      peers: [
        { id: "peer-a", name: "Studio", online: true },
        { id: "peer-b", name: "Mini", online: false },
        { id: "peer-a", name: "Studio again", online: true },
      ],
    }) ?? []),
  ]).toEqual(["peer-a"]);
  // A peer entry only counts with a stable id and an explicit online: true.
  expect([
    ...(parseOnlinePeers({
      ok: true,
      state: "running",
      peers: [
        { id: "", online: true },
        { id: "has space", online: true },
        { id: "10.0.0.1", online: true },
        { id: 7, online: true },
        { id: "peer-c", online: "true" },
        { id: "peer-d", name: "peer-e", online: true },
      ],
    }) ?? []),
  ]).toEqual(["peer-d"]);
  // A name in the reply is never presence.
  expect([...(parseOnlinePeers({ ok: true, state: "running", peers: [], name: "peer-a" }) ?? [])]).toEqual([]);
  // A stopped engine, a failed reply or a malformed peers list makes no claim.
  for (const reply of [
    { ok: true, state: "stopped", peers: [{ id: "peer-a", online: true }] },
    { ok: true, state: "needsLogin", peers: [{ id: "peer-a", online: true }] },
    { ok: false, error: "engine-error" },
    { ok: true, state: "running", peers: "peer-a" },
    { ok: true, state: "running", peers: Array.from({ length: 1025 }, (_, i) => ({ id: `p${i}`, online: true })) },
    null,
    "peer-a",
  ]) {
    expect(parseOnlinePeers(reply)).toBeNull();
  }
});

it("reads status as a local call and clears on every failure", async () => {
  const { readSavedMacPeers } = await import("./savedMacsNative");
  expo.call.mockClear();
  expo.call.mockResolvedValue(
    JSON.stringify({ ok: true, state: "running", peers: [{ id: "peer-a", online: true }] }),
  );
  expect([...(await readSavedMacPeers())!]).toEqual(["peer-a"]);
  // Exactly one allowlisted request: no dir, peer, port or handle from JS.
  expect(expo.call).toHaveBeenCalledExactlyOnceWith('{"op":"status"}');
  // Not running, failed, malformed or rejected: no claim survives.
  for (const reply of [
    { ok: true, state: "stopped" },
    { ok: false, error: "engine-error" },
    { ok: true, state: "running", peers: [{ id: "peer-a", online: false }] },
  ]) {
    expo.call.mockResolvedValue(JSON.stringify(reply));
    expect(await readSavedMacPeers()).toEqual(reply.state === "running" ? new Set() : null);
  }
  expo.call.mockResolvedValue("not json");
  expect(await readSavedMacPeers()).toBeNull();
  expo.call.mockRejectedValue(new Error("gone"));
  expect(await readSavedMacPeers()).toBeNull();
});
