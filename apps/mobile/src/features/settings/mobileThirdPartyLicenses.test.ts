import * as NodeModule from "node:module";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const MANIFEST_MODULE = "@t3tools/mobile-third-party-licenses";

const MANIFEST = {
  schemaVersion: 1,
  entries: [
    {
      bundles: ["mobile"],
      kind: "package",
      license: "MIT",
      name: "react",
      noticeText: "React license",
      sourceUrl: "https://react.dev",
      version: "19.2.6",
    },
  ],
};

const DECODED = {
  schemaVersion: 1,
  entries: [
    {
      bundles: ["mobile"],
      kind: "package",
      license: "MIT",
      name: "react",
      noticeText: "React license",
      sourceUrl: "https://react.dev",
      version: "19.2.6",
    },
  ],
};

const mocks = vi.hoisted(() => ({
  decode: vi.fn(),
  manifestLoads: 0,
  manifest: undefined as unknown,
}));

vi.mock("@t3tools/shared/thirdPartyLicenses", () => ({
  decodeThirdPartyLicenseManifest: mocks.decode,
}));

async function loadMobileThirdPartyLicenses() {
  const module = await import("./mobileThirdPartyLicenses");
  const { m } = await import("../../i18n/messages");
  return { getLicenses: module.getMobileThirdPartyLicenses, m };
}

beforeEach(() => {
  vi.resetModules();
  mocks.decode.mockReset();
  mocks.manifest = MANIFEST;
  mocks.manifestLoads = 0;
  const originalRequire = NodeModule.Module.prototype.require;
  vi.spyOn(NodeModule.Module.prototype, "require").mockImplementation(function (
    this: NodeModule.Module,
    id: string,
  ) {
    if (id === MANIFEST_MODULE) {
      mocks.manifestLoads += 1;
      return mocks.manifest;
    }
    return originalRequire.call(this, id);
  });
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("mobile third-party licenses", () => {
  it("requires the generated manifest, decodes it with m and returns the decoded value", async () => {
    mocks.decode.mockReturnValue(DECODED);

    const { getLicenses, m } = await loadMobileThirdPartyLicenses();

    expect(getLicenses()).toBe(DECODED);
    expect(mocks.manifestLoads).toBe(1);
    expect(mocks.decode).toHaveBeenCalledTimes(1);
    expect(mocks.decode).toHaveBeenCalledWith(MANIFEST, m);
  });

  it("returns the cached manifest on a second call without requiring the manifest again", async () => {
    mocks.decode.mockReturnValue(DECODED);

    const { getLicenses } = await loadMobileThirdPartyLicenses();

    expect(getLicenses()).toBe(DECODED);
    expect(getLicenses()).toBe(DECODED);
    expect(mocks.manifestLoads).toBe(1);
    expect(mocks.decode).toHaveBeenCalledTimes(1);
  });

  it("surfaces a malformed manifest error without caching it, so the next call retries", async () => {
    const error = new Error("The open-source license manifest has an unsupported format.");
    mocks.decode.mockImplementationOnce(() => {
      throw error;
    });

    const { getLicenses } = await loadMobileThirdPartyLicenses();

    expect(() => getLicenses()).toThrow(error);
    expect(mocks.manifestLoads).toBe(1);
    expect(mocks.decode).toHaveBeenCalledTimes(1);

    mocks.decode.mockReturnValue(DECODED);

    expect(getLicenses()).toBe(DECODED);
    expect(mocks.manifestLoads).toBe(2);
    expect(mocks.decode).toHaveBeenCalledTimes(2);
  });
});
