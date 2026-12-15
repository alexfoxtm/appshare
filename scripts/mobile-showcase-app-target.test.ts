// @effect-diagnostics nodeBuiltinImport:off - The regression writes synthetic root env files.
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { afterEach, describe, expect, it } from "vite-plus/test";

import { resolveShowcaseAppIdentity } from "./mobile-showcase-app-target.ts";

const temporaryDirectories: string[] = [];

afterEach(() => {
  for (const directory of temporaryDirectories.splice(0)) {
    NodeFS.rmSync(directory, { recursive: true, force: true });
  }
});

describe("resolveShowcaseAppIdentity", () => {
  it("uses the app.config root, local, then process precedence for the iOS Personal Team override", () => {
    const repoRoot = makeTemporaryDirectory();
    NodeFS.writeFileSync(
      NodePath.join(repoRoot, ".env"),
      "T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID=com.example.root\n",
    );
    NodeFS.writeFileSync(
      NodePath.join(repoRoot, ".env.local"),
      "T3CODE_IOS_PERSONAL_TEAM=1\n",
    );

    // Opt-in from .env.local plus the override from .env: the merge app.config sees.
    expect(resolveShowcaseAppIdentity("production", { baseEnv: {}, repoRoot })).toEqual({
      variant: "production",
      scheme: "appshare",
      iosBundleIdentifier: "com.example.root",
      androidPackage: "dev.appshare.android",
    });
    // The process environment still wins over both files.
    expect(
      resolveShowcaseAppIdentity("production", {
        baseEnv: { T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID: "com.example.process" },
        repoRoot,
      }).iosBundleIdentifier,
    ).toBe("com.example.process");
    // A process opt-in still pairs with the override from the repo files.
    expect(
      resolveShowcaseAppIdentity("production", {
        baseEnv: { T3CODE_IOS_PERSONAL_TEAM: "1" },
        repoRoot,
      }).iosBundleIdentifier,
    ).toBe("com.example.root");
    // A process opt-out disables the override even though .env.local opts in.
    expect(
      resolveShowcaseAppIdentity("production", {
        baseEnv: { T3CODE_IOS_PERSONAL_TEAM: "0" },
        repoRoot,
      }),
    ).toEqual({
      variant: "production",
      scheme: "appshare",
      iosBundleIdentifier: "dev.appshare.ipad",
      androidPackage: "dev.appshare.android",
    });
  });

  it("refuses a Personal Team opt-in without a reverse-DNS override in the effective environment", () => {
    const repoRoot = makeTemporaryDirectory();
    NodeFS.writeFileSync(
      NodePath.join(repoRoot, ".env.local"),
      "T3CODE_IOS_PERSONAL_TEAM=1\n",
    );

    expect(() => resolveShowcaseAppIdentity("production", { baseEnv: {}, repoRoot })).toThrow(
      "T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID must be a reverse-DNS identifier",
    );
  });
});

function makeTemporaryDirectory() {
  const directory = NodeFS.mkdtempSync(
    NodePath.join(NodeOS.tmpdir(), "t3code-showcase-app-target-"),
  );
  temporaryDirectories.push(directory);
  return directory;
}
