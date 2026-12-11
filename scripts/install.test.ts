// @effect-diagnostics nodeBuiltinImport:off - Drives the real installers and checks they refuse.
import * as HostProcess from "@t3tools/shared/HostProcess";
import * as NodeChildProcess from "node:child_process";
import * as NodeFSP from "node:fs/promises";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { describe, expect, it } from "vite-plus/test";

/** What both installers print instead of installing anything. */
const refusal = "This fork has no public command-line installer yet.";

const exists = (path: string) => NodeFSP.stat(path).then(() => true, () => false);

describe.skipIf(HostProcess.Platform.defaultValue() === "win32")(
  "install.sh refuses to install",
  () => {
    it("exits non-zero with a refusal and writes no version directory", async () => {
      const root = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "t3-install-refuse-"));
      try {
        const home = NodePath.join(root, "home");
        const binDir = NodePath.join(root, "bin");
        const result = NodeChildProcess.spawnSync(
          "sh",
          [NodePath.resolve(import.meta.dirname, "install.sh")],
          {
            encoding: "utf8",
            env: { ...process.env, T3CODE_HOME: home, T3CODE_INSTALL_BIN_DIR: binDir },
          },
        );
        const output = `${result.stdout}${result.stderr}`;
        expect(result.status, output).not.toBe(0);
        expect(output).toContain(refusal);
        expect(await exists(NodePath.join(home, "runtime", "versions"))).toBe(false);
        expect(await exists(binDir)).toBe(false);
      } finally {
        await NodeFSP.rm(root, { recursive: true, force: true });
      }
    });
  },
);

describe.skipIf(HostProcess.Platform.defaultValue() !== "win32")(
  "install.ps1 refuses to install",
  () => {
    it("exits non-zero with a refusal and writes no version directory", async () => {
      const root = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "t3-install-refuse-"));
      try {
        const home = NodePath.join(root, "home");
        const binDir = NodePath.join(root, "bin");
        const result = NodeChildProcess.spawnSync(
          "powershell.exe",
          [
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            NodePath.resolve(import.meta.dirname, "install.ps1"),
          ],
          {
            encoding: "utf8",
            env: { ...process.env, T3CODE_HOME: home, T3CODE_INSTALL_BIN_DIR: binDir },
          },
        );
        const output = `${result.stdout}${result.stderr}`;
        expect(result.status, output).not.toBe(0);
        expect(output).toContain(refusal);
        expect(await exists(NodePath.join(home, "runtime", "versions"))).toBe(false);
        expect(await exists(binDir)).toBe(false);
      } finally {
        await NodeFSP.rm(root, { recursive: true, force: true });
      }
    });
  },
);
