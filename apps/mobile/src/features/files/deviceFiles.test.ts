import { expect, it, vi } from "vite-plus/test";

const filesystem = vi.hoisted(() => {
  class File {
    constructor(readonly name: string) {}
  }
  class Directory {
    static readonly listings = new Map<string, Array<File | Directory>>();
    readonly path: string;
    constructor(...parts: Array<string | File | Directory>) {
      this.path = parts.map((part) => (typeof part === "string" ? part : part.name)).join("/");
    }
    get name() {
      return this.path.split("/").at(-1) ?? "";
    }
    get exists() {
      return Directory.listings.has(this.path);
    }
    list() {
      return Directory.listings.get(this.path) ?? [];
    }
  }
  return { Directory, File, Paths: { document: "document" } };
});

vi.mock("expo-file-system", () => filesystem);

import { listDeviceDirectory } from "./deviceFiles";

it("lists a folder as paths relative to Documents", async () => {
  const { Directory, File } = filesystem;
  Directory.listings.set("document", [new File("notes.txt"), new Directory("photos")]);
  Directory.listings.set("document/photos", [new File("one.png")]);

  expect(await listDeviceDirectory("")).toEqual([
    { path: "notes.txt", kind: "file" },
    { path: "photos", kind: "directory" },
  ]);
  expect(await listDeviceDirectory("photos")).toEqual([{ path: "photos/one.png", kind: "file" }]);
  expect(await listDeviceDirectory("missing")).toEqual([]);
});
