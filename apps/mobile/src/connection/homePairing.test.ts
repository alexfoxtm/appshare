import { afterEach, describe, expect, it, vi } from "vite-plus/test";

type Native = {
  isHomePairingAvailable: () => boolean;
  presentHomePairing: ReturnType<typeof vi.fn>;
  cancelHomePairing: ReturnType<typeof vi.fn>;
  listHomeMacs: ReturnType<typeof vi.fn>;
  forgetHomeMac: ReturnType<typeof vi.fn>;
};

const harness = vi.hoisted(() => ({
  platform: "ios" as "ios" | "android",
  native: null as unknown,
}));

vi.mock("react-native", () => ({
  Platform: {
    Version: 34,
    get OS() {
      return harness.platform;
    },
  },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => harness.native,
  requireNativeView: () => () => null,
}));

function fakeNative(overrides: Partial<Native> = {}): Native {
  return {
    isHomePairingAvailable: () => true,
    presentHomePairing: vi.fn(),
    cancelHomePairing: vi.fn(),
    listHomeMacs: vi.fn(),
    forgetHomeMac: vi.fn(),
    ...overrides,
  };
}

async function load(platform: "ios" | "android", native: unknown) {
  harness.platform = platform;
  harness.native = native;
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  vi.resetModules();
  const { home } = await import("./homePairing");
  return home;
}

afterEach(() => {
  harness.platform = "ios";
  harness.native = null;
  vi.unstubAllGlobals();
  vi.resetModules();
});

const row = {
  macId: "0123456789ABCDEF",
  name: "Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;

function rows(count: number, overrides: Record<string, unknown> = {}) {
  return Array.from({ length: count }, (_, index) => ({
    ...row,
    macId: index.toString(16).toUpperCase().padStart(16, "0"),
    name: `Mac ${index}`,
    revision: `r${index}`,
    ...overrides,
  }));
}

describe("listHomeMacs", () => {
  it("returns frozen rows from a well-formed ready snapshot", async () => {
    const native = fakeNative();
    native.listHomeMacs.mockResolvedValue({ status: "ready", rows: [row] });
    const home = await load("ios", native);

    const snapshot = await home.listHomeMacs();
    expect(snapshot).toEqual({ status: "ready", rows: [row] });
    if (snapshot.status !== "ready") throw new Error("expected a ready snapshot");
    expect(snapshot.rows[0]).not.toBe(row);
    expect(Object.isFrozen(snapshot.rows[0])).toBe(true);
  });

  it.each(["locked", "unavailable", "unreadable"] as const)(
    "passes the %s status through",
    async (status) => {
      const native = fakeNative();
      native.listHomeMacs.mockResolvedValue({ status });
      const home = await load("ios", native);
      expect(await home.listHomeMacs()).toEqual({ status });
    },
  );

  it.each([
    ["an unknown snapshot key", "ios", { status: "ready", rows: [row], extra: 1 }],
    ["an unknown row key", "ios", { status: "ready", rows: [{ ...row, extra: 1 }] }],
    ["a bad macId", "ios", { status: "ready", rows: [{ ...row, macId: "short" }] }],
    [
      "a macId outside the Crockford alphabet",
      "ios",
      { status: "ready", rows: [{ ...row, macId: "0123456789ABCDEI" }] },
    ],
    ["a blank name", "ios", { status: "ready", rows: [{ ...row, name: "   " }] }],
    ["a control-character name", "ios", { status: "ready", rows: [{ ...row, name: "bad\nname" }] }],
    ["a zero-width name", "ios", { status: "ready", rows: [{ ...row, name: "bad\u200Bname" }] }],
    ["a duplicate macId", "ios", { status: "ready", rows: [row, { ...row, revision: "r2" }] }],
    [
      "a duplicate revision",
      "ios",
      { status: "ready", rows: [row, { ...row, macId: "FEDCBA9876543210" }] },
    ],
    ["a peer on a Wi-Fi row", "ios", { status: "ready", rows: [{ ...row, peer: "peer-one" }] }],
    [
      "too many iOS rows",
      "ios",
      { status: "ready", rows: rows(49, { source: "network", peer: "peer" }) },
    ],
    ["too many Android rows", "android", { status: "ready", rows: rows(17) }],
    ["too many Wi-Fi rows", "ios", { status: "ready", rows: rows(17) }],
  ] as const)("turns %s into unreadable", async (_case, platform, reply) => {
    const native = fakeNative();
    native.listHomeMacs.mockResolvedValue(reply);
    const home = await load(platform, native);
    expect(await home.listHomeMacs()).toEqual({ status: "unreadable" });
  });

  it.each([
    ["a Network row with its peer", { ...row, source: "network", peer: "peer-one" }],
    ["a legacy row", { ...row, source: "legacy" }],
  ] as const)("accepts %s on iOS only", async (_case, candidate) => {
    for (const [platform, expected] of [
      ["ios", "ready"],
      ["android", "unreadable"],
    ] as const) {
      const native = fakeNative();
      native.listHomeMacs.mockResolvedValue({ status: "ready", rows: [candidate] });
      const home = await load(platform, native);
      expect((await home.listHomeMacs()).status, platform).toBe(expected);
    }
  });

  it("turns a thrown list error into unreadable", async () => {
    const native = fakeNative();
    native.listHomeMacs.mockRejectedValue(new Error("native"));
    const home = await load("ios", native);
    expect(await home.listHomeMacs()).toEqual({ status: "unreadable" });
  });

  it("reports a missing module as unavailable", async () => {
    const home = await load("ios", null);
    expect(await home.listHomeMacs()).toEqual({ status: "unavailable" });
  });
});

const copy = {
  choose: "choose",
  unverified: "unverified",
  scan: "scan",
  cancel: "cancel",
  permission: "permission",
  compare: "compare",
  accept: "accept",
  decline: "decline",
  waiting: "waiting",
  discovering: "discovering",
  unconfirmed: "unconfirmed",
  code: "code",
  codeSubmit: "codeSubmit",
} as const;
const request = { anchorTag: 1, mountToken: "mount", requestId: "request", copy };

describe("presentHomePairing", () => {
  it.each([
    [
      "a saved Mac",
      { status: "saved", macId: "0123456789ABCDEF" },
      { status: "saved", macId: "0123456789ABCDEF" },
    ],
    ["a cancellation", { status: "cancelled" }, { status: "cancelled" }],
    [
      "a known failure",
      { status: "failed", code: "wrong-code" },
      { status: "failed", code: "wrong-code" },
    ],
    [
      "an unknown failure",
      { status: "failed", code: "mystery" },
      { status: "failed", code: "unconfirmed" },
    ],
    [
      "an extra key",
      { status: "cancelled", extra: true },
      { status: "failed", code: "unconfirmed" },
    ],
    [
      "a bad saved macId",
      { status: "saved", macId: "short" },
      { status: "failed", code: "unconfirmed" },
    ],
  ] as const)("returns %s as the UI sees it", async (_case, reply, expected) => {
    const native = fakeNative();
    native.presentHomePairing.mockResolvedValue(reply);
    const home = await load("ios", native);

    expect(await home.presentHomePairing(request)).toEqual(expected);
    expect(native.presentHomePairing).toHaveBeenCalledExactlyOnceWith(request);
  });

  it("turns a thrown pairing error into unconfirmed", async () => {
    const native = fakeNative();
    native.presentHomePairing.mockRejectedValue(new Error("native"));
    const home = await load("ios", native);
    expect(await home.presentHomePairing(request)).toEqual({
      status: "failed",
      code: "unconfirmed",
    });
  });
});

describe("forgetHomeMac", () => {
  const macId = "0123456789ABCDEF";
  const revision = "r1";

  it.each(["forgotten", "stale", "managed-elsewhere", "storage-failure"] as const)(
    "passes the %s status through",
    async (status) => {
      const native = fakeNative();
      native.forgetHomeMac.mockResolvedValue({ status });
      const home = await load("ios", native);

      expect(await home.forgetHomeMac(macId, revision)).toEqual({ status });
      expect(native.forgetHomeMac).toHaveBeenCalledExactlyOnceWith(macId, revision);
    },
  );

  it.each([
    ["a bad macId", "short", revision],
    ["a lowercase macId", "0123456789abcdef", revision],
    ["a blank revision", macId, ""],
    ["a revision with a space", macId, "r 1"],
    ["an overlong revision", macId, "r".repeat(97)],
  ] as const)("refuses %s without calling native", async (_case, badMacId, badRevision) => {
    const native = fakeNative();
    const home = await load("ios", native);

    expect(await home.forgetHomeMac(badMacId, badRevision)).toEqual({
      status: "storage-failure",
    });
    expect(native.forgetHomeMac).not.toHaveBeenCalled();
  });

  it("turns an unknown status into storage-failure", async () => {
    const native = fakeNative();
    native.forgetHomeMac.mockResolvedValue({ status: "unknown" });
    const home = await load("ios", native);
    expect(await home.forgetHomeMac(macId, revision)).toEqual({ status: "storage-failure" });
  });

  it("turns a thrown forget error into storage-failure", async () => {
    const native = fakeNative();
    native.forgetHomeMac.mockRejectedValue(new Error("native"));
    const home = await load("ios", native);
    expect(await home.forgetHomeMac(macId, revision)).toEqual({ status: "storage-failure" });
  });
});
