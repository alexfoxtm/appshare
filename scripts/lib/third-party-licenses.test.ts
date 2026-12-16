// @effect-diagnostics nodeBuiltinImport:off - Tests exercise the Node filesystem build boundary.

import { createHash } from "node:crypto";
import * as NodeFSP from "node:fs/promises";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";

import { afterEach, describe, expect, it } from "vite-plus/test";

import { generateThirdPartyLicenseManifest } from "./third-party-licenses.js";

const tempDirectories: string[] = [];

async function writeJson(path: string, value: unknown): Promise<void> {
  await NodeFSP.mkdir(NodePath.dirname(path), { recursive: true });
  await NodeFSP.writeFile(path, `${JSON.stringify(value)}\n`, "utf8");
}

async function createFixture(): Promise<{
  readonly appManifest: string;
  readonly configFile: string;
  readonly dependencyRoot: string;
  readonly root: string;
}> {
  const root = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "t3code-licenses-"));
  tempDirectories.push(root);
  const appManifest = NodePath.join(root, "package.json");
  const dependencyRoot = NodePath.join(root, "node_modules", "demo-dependency");
  const configFile = NodePath.join(root, "third-party-licenses.config.json");

  await writeJson(appManifest, {
    name: "fixture-app",
    dependencies: { "demo-dependency": "1.2.3" },
  });
  await writeJson(NodePath.join(dependencyRoot, "package.json"), {
    name: "demo-dependency",
    version: "1.2.3",
    license: "MIT",
    main: "index.js",
    repository: "example/demo-dependency",
  });
  await NodeFSP.writeFile(NodePath.join(dependencyRoot, "index.js"), "export {};\n", "utf8");
  await NodeFSP.writeFile(
    NodePath.join(dependencyRoot, "LICENSE"),
    "Demo MIT license text\n",
    "utf8",
  );
  await NodeFSP.writeFile(NodePath.join(root, "asset-notice.txt"), "Asset notice text\n", "utf8");
  await writeJson(configFile, {
    customNotices: [
      {
        name: "demo-asset",
        license: "CC-BY-4.0",
        noticeFile: "asset-notice.txt",
        bundles: ["assets", "web"],
      },
    ],
    packageOverrides: [],
  });
  return { appManifest, configFile, dependencyRoot, root };
}

afterEach(async () => {
  await Promise.all(
    tempDirectories
      .splice(0)
      .map((directory) => NodeFSP.rm(directory, { force: true, recursive: true })),
  );
});

describe("third-party license generation", () => {
  it("collects production packages and custom asset notices", async () => {
    const fixture = await createFixture();
    const manifest = await generateThirdPartyLicenseManifest({
      configFile: fixture.configFile,
      packageManifests: [{ bundle: "web", path: fixture.appManifest }],
    });

    expect(manifest).toEqual({
      schemaVersion: 1,
      entries: [
        {
          bundles: ["assets", "web"],
          kind: "custom",
          license: "CC-BY-4.0",
          name: "demo-asset",
          noticeText: "Asset notice text",
          sourceUrl: null,
          version: null,
        },
        {
          bundles: ["web"],
          kind: "package",
          license: "MIT",
          name: "demo-dependency",
          noticeText: "Demo MIT license text",
          sourceUrl: "https://github.com/example/demo-dependency",
          version: "1.2.3",
        },
      ],
    });
  });

  it("fails when a production package has no distributable notice text", async () => {
    const fixture = await createFixture();
    await NodeFSP.rm(NodePath.join(fixture.dependencyRoot, "LICENSE"));

    await expect(
      generateThirdPartyLicenseManifest({
        configFile: fixture.configFile,
        packageManifests: [{ bundle: "web", path: fixture.appManifest }],
      }),
    ).rejects.toThrow("does not include a license or notice file");
  });

  it("loads the Android scanner notices from the real config for the mobile bundle", async () => {
    const manifest = await generateThirdPartyLicenseManifest({
      configFile: new URL("../../third-party-licenses.config.json", import.meta.url),
      packageManifests: [],
      bundleName: "mobile",
    });

    const zxing = manifest.entries.find(
      (entry) => entry.name === "ZXing core (Android scanner module)",
    );
    const sill = manifest.entries.find((entry) => entry.name === "Sill for Android (unofficial)");
    expect(zxing?.bundles).toEqual(["android", "mobile"]);
    expect(sill?.bundles).toEqual(["android", "mobile"]);

    const zxingDirectory = new URL(
      "../../apps/mobile/modules/appshare-network/android/third_party/zxing/",
      import.meta.url,
    );
    const provenance = JSON.parse(
      await NodeFSP.readFile(new URL("provenance.json", zxingDirectory), "utf8"),
    ) as { files: ReadonlyArray<{ bytes: number; path: string; sha256: string }> };
    const zxingFiles = await Promise.all(
      provenance.files.map(async (file) => {
        const contents = await NodeFSP.readFile(new URL(file.path, zxingDirectory));
        expect(contents.length).toBe(file.bytes);
        expect(createHash("sha256").update(contents).digest("hex")).toBe(file.sha256);
        return contents.toString("utf8").trim();
      }),
    );
    expect(zxing?.noticeText).toBe(zxingFiles.join("\n\n---\n\n"));

    const sillDirectory = new URL(
      "../../apps/mobile/modules/appshare-network/android/third_party/sill/",
      import.meta.url,
    );
    const sillFiles = await Promise.all(
      ["NOTICE", "LICENSE"].map(async (file) =>
        (await NodeFSP.readFile(new URL(file, sillDirectory), "utf8")).trim(),
      ),
    );
    expect(sill?.noticeText).toBe(sillFiles.join("\n\n---\n\n"));
  });

  it("credits upstream Saffsanity Sill for the native mobile modules", async () => {
    const manifest = await generateThirdPartyLicenseManifest({
      configFile: new URL("../../third-party-licenses.config.json", import.meta.url),
      packageManifests: [],
      bundleName: "mobile",
    });

    const sill = manifest.entries.find((entry) => entry.name === "Sill (Saffsanity/sill)");
    expect(sill?.license).toBe("Apache-2.0");
    expect(sill?.bundles).toEqual(["android", "ios", "mobile"]);
    expect(sill?.sourceUrl).toBe(
      "https://github.com/Saffsanity/sill/tree/22ab5a3e36ca59cf08dcdc1587010a735ac87a28",
    );

    const upstreamSillDirectory = new URL(
      "../../apps/mobile/modules/appshare-network/ios/third_party/sill/",
      import.meta.url,
    );
    const [notice, license] = await Promise.all([
      NodeFSP.readFile(new URL("NOTICE", upstreamSillDirectory), "utf8"),
      NodeFSP.readFile(new URL("LICENSE", upstreamSillDirectory)),
    ]);
    expect(createHash("sha256").update(license).digest("hex")).toBe(
      "b3acd21ec69ed33329e788519f2b9aaca40aad4b8dab1d922259efeabc991416",
    );
    expect(notice).toContain("Copyright 2026 Noah Saffer");
    expect(sill?.noticeText).toBe(
      [notice.trim(), license.toString("utf8").trim()].join("\n\n---\n\n"),
    );
  });
});
