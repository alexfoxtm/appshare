import * as NodeFS from "node:fs";

export interface AppPackageJson {
  readonly name?: string;
  readonly version?: string;
  readonly productName?: string;
  readonly license?: string;
  readonly repository?: unknown;
  readonly dependencies?: Record<string, string>;
}

export interface GnomeExtensionBundle {
  readonly files: ReadonlyArray<string>;
}

/**
 * The AppShare fork ships without the T3 desktop and server app manifests.
 * Packaging scripts must still load: a command that really needs the missing
 * app fails later, when it looks for that app's build output.
 */
export function readOptionalAppJson<T>(url: URL, fallback: T): T {
  if (!NodeFS.existsSync(url)) return fallback;
  return JSON.parse(NodeFS.readFileSync(url, "utf8")) as T;
}
