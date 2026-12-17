import type { ProjectEntry } from "@t3tools/contracts";

/**
 * Lists one folder of the app's own Documents directory for the device files
 * screen. Paths are relative to Documents with no leading slash, so the root is
 * the empty string.
 */
export async function listDeviceDirectory(path: string): Promise<ReadonlyArray<ProjectEntry>> {
  const { Directory, File, Paths } = await import("expo-file-system");
  const directory =
    path === "" ? new Directory(Paths.document) : new Directory(Paths.document, ...path.split("/"));
  if (!directory.exists) {
    return [];
  }
  return directory.list().map((entry) => ({
    path: path === "" ? entry.name : `${path}/${entry.name}`,
    kind: entry instanceof File ? "file" : "directory",
  }));
}
