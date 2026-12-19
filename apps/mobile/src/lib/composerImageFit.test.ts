import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import { IMAGE_DIMENSIONS_HEADER_BYTES } from "@t3tools/shared/imageDimensions";

const harness = vi.hoisted(() => ({
  downscalable: vi.fn(),
  fit: vi.fn(),
  readDimensions: vi.fn(),
  fitAnswers: [] as Array<{ width: number; height: number } | null>,
  dimensionAnswers: [] as Array<{ width: number; height: number } | null>,
  files: new Map<string, { size?: number; base64?: string }>(),
  readers: new Map<
    string,
    { readBytes: ReturnType<typeof vi.fn>; close: ReturnType<typeof vi.fn> }
  >(),
  opened: [] as string[],
  openError: null as Error | null,
  deleteError: null as Error | null,
  deleted: [] as string[],
  base64Reads: [] as string[],
  renderQueue: [] as Array<{ width: number; height: number }>,
  renders: 0,
  resizeCalls: [] as Array<{ width: number; height: number }>,
  saveQueue: [] as Array<{ uri: string; base64?: string; size?: number }>,
  saveCalls: [] as Array<{ format: unknown; compress: number; base64: boolean }>,
  releases: 0,
}));

vi.mock("expo-file-system", () => {
  class File {
    readonly uri: string;

    constructor(uri: string) {
      this.uri = uri;
    }

    get size(): number | null {
      return harness.files.get(this.uri)?.size ?? null;
    }

    get exists(): boolean {
      return harness.files.has(this.uri);
    }

    async base64(): Promise<string> {
      harness.base64Reads.push(this.uri);
      const base64 = harness.files.get(this.uri)?.base64;
      if (base64 === undefined) throw new Error(`no base64 for ${this.uri}`);
      return base64;
    }

    open() {
      harness.opened.push(this.uri);
      if (harness.openError !== null) throw harness.openError;
      const reader = harness.readers.get(this.uri);
      if (reader === undefined) throw new Error(`no reader for ${this.uri}`);
      return reader;
    }

    delete(): void {
      if (harness.deleteError !== null) throw harness.deleteError;
      harness.deleted.push(this.uri);
      harness.files.delete(this.uri);
    }
  }
  return { File, FileMode: { ReadOnly: "read-only" } };
});

vi.mock("expo-image-manipulator", () => {
  class Image {
    readonly width: number;
    readonly height: number;

    constructor(width: number, height: number) {
      this.width = width;
      this.height = height;
    }

    release(): void {
      harness.releases += 1;
    }

    async saveAsync(options: { format: unknown; compress: number; base64: boolean }) {
      harness.saveCalls.push(options);
      const saved = harness.saveQueue.shift();
      if (saved === undefined) throw new Error("unexpected saveAsync");
      harness.files.set(saved.uri, { size: saved.size });
      return { uri: saved.uri, base64: saved.base64 };
    }
  }
  return {
    SaveFormat: { PNG: "png", JPEG: "jpeg" },
    ImageManipulator: {
      manipulate() {
        return {
          resize(size: { width: number; height: number }) {
            harness.resizeCalls.push(size);
            return this;
          },
          async renderAsync() {
            harness.renders += 1;
            const next = harness.renderQueue.shift();
            if (next === undefined) throw new Error("unexpected renderAsync");
            return new Image(next.width, next.height);
          },
        };
      },
    },
  };
});

vi.mock("@t3tools/client-runtime/image-attachment-size", () => ({
  downscalableImageMimeType: harness.downscalable,
  fitImageAttachmentSize: harness.fit,
}));

vi.mock("@t3tools/shared/imageDimensions", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@t3tools/shared/imageDimensions")>()),
  readImageDimensions: harness.readDimensions,
}));

import {
  fitComposerImage,
  fitComposerImageFile,
  renderPhoto,
  renderPhotoFile,
} from "./composerImageFit";

const MB = 1024 * 1024;

function queueImage(width: number, height: number): void {
  harness.renderQueue.push({ width, height });
}

function queueSave(uri: string, over: { base64?: string; size?: number } = {}): void {
  harness.saveQueue.push({ uri, ...over });
}

function queueReader(chunks: Array<Uint8Array | Error>) {
  const readBytes = vi.fn(async () => {
    const chunk = chunks.shift();
    if (chunk === undefined) return new Uint8Array(0);
    if (chunk instanceof Error) throw chunk;
    return chunk;
  });
  const close = vi.fn();
  return { readBytes, close };
}

beforeEach(() => {
  vi.clearAllMocks();
  harness.fitAnswers.length = 0;
  harness.dimensionAnswers.length = 0;
  harness.files.clear();
  harness.readers.clear();
  harness.opened.length = 0;
  harness.openError = null;
  harness.deleteError = null;
  harness.deleted.length = 0;
  harness.base64Reads.length = 0;
  harness.renderQueue.length = 0;
  harness.renders = 0;
  harness.resizeCalls.length = 0;
  harness.saveQueue.length = 0;
  harness.saveCalls.length = 0;
  harness.releases = 0;
  harness.downscalable.mockImplementation((mimeType: string) =>
    mimeType === "image/png" ? "image/png" : mimeType === "image/jpeg" ? "image/jpeg" : null,
  );
  harness.fit.mockImplementation(() => harness.fitAnswers.shift() ?? null);
  harness.readDimensions.mockImplementation(() => harness.dimensionAnswers.shift() ?? null);
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("fitComposerImage", () => {
  it("returns null without rendering for a MIME type that cannot be downscaled", async () => {
    harness.downscalable.mockReturnValue(null);

    const result = await fitComposerImage({
      uri: "file:///photo.gif",
      mimeType: "image/gif",
      base64: "AAAA",
    });

    expect(result).toBeNull();
    expect(harness.readDimensions).not.toHaveBeenCalled();
    expect(harness.renders).toBe(0);
  });

  it("returns null when the header has no dimensions", async () => {
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImage({
      uri: "file:///photo.png",
      mimeType: "image/png",
      base64: "AAAA",
    });

    expect(result).toBeNull();
    expect(harness.fit).not.toHaveBeenCalled();
    expect(harness.renders).toBe(0);
  });

  it("returns null when the dimensions already fit", async () => {
    harness.dimensionAnswers.push({ width: 1200, height: 800 });
    harness.fitAnswers.push(null);

    const result = await fitComposerImage({
      uri: "file:///photo.png",
      mimeType: "image/png",
      base64: "AAAA",
    });

    expect(result).toBeNull();
    expect(harness.renders).toBe(0);
  });

  it.each([
    { mimeType: "image/png", downscalable: "image/png", format: "png" },
    { mimeType: "image/jpg", downscalable: "image/jpeg", format: "jpeg" },
  ])("renders $mimeType as $format when the dimensions are oversized", async (row) => {
    harness.downscalable.mockReturnValue(row.downscalable);
    harness.dimensionAnswers.push({ width: 4000, height: 3000 });
    harness.fitAnswers.push({ width: 2000, height: 1500 }, null);
    queueImage(2000, 1500);
    queueSave("file:///render-0", { base64: "AAAA" });

    const result = await fitComposerImage({
      uri: "file:///photo",
      mimeType: row.mimeType,
      base64: "AAAA",
    });

    expect(result).toEqual({ base64: "AAAA", uri: "file:///render-0" });
    expect(harness.saveCalls).toHaveLength(1);
    expect(harness.saveCalls[0]?.format).toBe(row.format);
  });

  it("warns and returns null when rendering throws", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    harness.dimensionAnswers.push({ width: 4000, height: 3000 });
    harness.fitAnswers.push({ width: 2000, height: 1500 });

    const result = await fitComposerImage({
      uri: "file:///photo.png",
      mimeType: "image/png",
      base64: "AAAA",
    });

    expect(result).toBeNull();
    expect(warn).toHaveBeenCalledWith(
      "[composer-images] could not scale an oversized image",
      expect.any(Error),
    );
    expect(harness.releases).toBe(0);
  });
});

describe("readLocalImageHeaderBytes through fitComposerImageFile", () => {
  it("reads the bounded header for a file: URI until a short chunk", async () => {
    const reader = queueReader([new Uint8Array([1, 2, 3, 4]), new Uint8Array(0)]);
    harness.readers.set("file:///photo.png", reader);
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImageFile({ uri: "file:///photo.png", mimeType: "image/png" });

    expect(result).toBeNull();
    expect(harness.opened).toEqual(["file:///photo.png"]);
    expect(harness.base64Reads).toEqual([]);
    const headerReadBytes = Math.ceil(IMAGE_DIMENSIONS_HEADER_BYTES / 3) * 3;
    expect(reader.readBytes.mock.calls).toEqual([[headerReadBytes], [headerReadBytes - 4]]);
    expect(reader.close).toHaveBeenCalledTimes(1);
    expect(harness.readDimensions.mock.calls[0]?.[0]).toHaveProperty("byteLength", 4);
  });

  it("returns null for a non-file: URI and reads File.base64() instead", async () => {
    harness.files.set("content://photo.png", { base64: "AAAA" });
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImageFile({
      uri: "content://photo.png",
      mimeType: "image/png",
    });

    expect(result).toBeNull();
    expect(harness.opened).toEqual([]);
    expect(harness.base64Reads).toEqual(["content://photo.png"]);
  });

  it("closes the reader and falls back to base64 when a read fails", async () => {
    const reader = queueReader([new Uint8Array([1, 2]), new Error("read failed")]);
    harness.readers.set("file:///photo.png", reader);
    harness.files.set("file:///photo.png", { base64: "AAAA" });
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImageFile({ uri: "file:///photo.png", mimeType: "image/png" });

    expect(result).toBeNull();
    expect(reader.readBytes).toHaveBeenCalledTimes(2);
    expect(reader.close).toHaveBeenCalledTimes(1);
    expect(harness.base64Reads).toEqual(["file:///photo.png"]);
  });

  it("returns null when opening fails and reads File.base64() instead", async () => {
    harness.openError = new Error("open failed");
    harness.files.set("file:///photo.png", { base64: "AAAA" });
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImageFile({ uri: "file:///photo.png", mimeType: "image/png" });

    expect(result).toBeNull();
    expect(harness.opened).toEqual(["file:///photo.png"]);
    expect(harness.base64Reads).toEqual(["file:///photo.png"]);
  });

  it("returns null when the header dimensions are unknown", async () => {
    const reader = queueReader([new Uint8Array([1, 2, 3]), new Uint8Array(0)]);
    harness.readers.set("file:///photo.png", reader);
    harness.dimensionAnswers.push(null);

    const result = await fitComposerImageFile({ uri: "file:///photo.png", mimeType: "image/png" });

    expect(result).toBeNull();
    expect(harness.renders).toBe(0);
  });

  it("returns null when the header dimensions already fit", async () => {
    const reader = queueReader([new Uint8Array([1, 2, 3]), new Uint8Array(0)]);
    harness.readers.set("file:///photo.png", reader);
    harness.dimensionAnswers.push({ width: 100, height: 100 });
    harness.fitAnswers.push(null);

    const result = await fitComposerImageFile({ uri: "file:///photo.png", mimeType: "image/png" });

    expect(result).toBeNull();
    expect(harness.renders).toBe(0);
  });
});

describe("renderPhotoLoop", () => {
  it("re-renders and discards the previous render while the saved bytes exceed the limit", async () => {
    queueImage(1000, 1000);
    harness.fitAnswers.push({ width: 800, height: 800 });
    queueImage(800, 800);
    queueImage(657, 657);
    queueSave("file:///render-0", { size: 12 * MB });
    queueSave("file:///render-1", { size: 5 * MB });

    const result = await renderPhotoFile("file:///photo.jpg");

    expect(result).toEqual({ sizeBytes: 5 * MB, uri: "file:///render-1" });
    expect(harness.resizeCalls).toEqual([
      { width: 800, height: 800 },
      { width: 657, height: 657 },
    ]);
    expect(harness.saveCalls).toHaveLength(2);
    expect(harness.deleted).toEqual(["file:///render-0"]);
    expect(harness.releases).toBe(3);
  });

  it("stops after three shrinks and returns the last render when it still does not fit", async () => {
    queueImage(1000, 1000);
    harness.fitAnswers.push(null);
    queueImage(821, 821);
    queueImage(674, 674);
    queueImage(553, 553);
    for (let index = 0; index < 4; index += 1)
      queueSave(`file:///render-${index}`, { size: 12 * MB });

    const result = await renderPhotoFile("file:///photo.jpg");

    expect(result).toEqual({ sizeBytes: 12 * MB, uri: "file:///render-3" });
    expect(harness.resizeCalls).toHaveLength(3);
    expect(harness.saveCalls).toHaveLength(4);
    expect(harness.deleted).toEqual(["file:///render-0", "file:///render-1", "file:///render-2"]);
  });

  it("throws when a render has zero bytes", async () => {
    queueImage(100, 100);
    harness.fitAnswers.push(null);
    queueSave("file:///render-0", { base64: "" });

    await expect(renderPhoto("file:///photo.jpg")).rejects.toThrow(
      "The rendered photo has no bytes.",
    );
    expect(harness.releases).toBe(1);
  });

  it("takes the next shrink when a PNG saves larger than its previous render", async () => {
    queueImage(1000, 1000);
    harness.fitAnswers.push(null);
    queueImage(858, 858);
    queueImage(546, 546);
    queueSave("file:///render-0", { size: 11 * MB });
    queueSave("file:///render-1", { size: 20 * MB });
    queueSave("file:///render-2", { size: 5 * MB });

    const result = await renderPhotoFile("file:///photo.png", "png");

    expect(result).toEqual({ sizeBytes: 5 * MB, uri: "file:///render-2" });
    expect(harness.resizeCalls).toEqual([
      { width: 858, height: 858 },
      { width: 546, height: 546 },
    ]);
    expect(harness.saveCalls.map((call) => call.format)).toEqual(["png", "png", "png"]);
  });

  it("warns but keeps the render when deleting a discarded render fails", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    queueImage(1000, 1000);
    harness.fitAnswers.push(null);
    queueImage(821, 821);
    queueSave("file:///render-0", { size: 12 * MB });
    queueSave("file:///render-1", { size: 5 * MB });
    harness.deleteError = new Error("delete refused");

    const result = await renderPhotoFile("file:///photo.jpg");

    expect(result).toEqual({ sizeBytes: 5 * MB, uri: "file:///render-1" });
    expect(warn).toHaveBeenCalledWith(
      "[composer-images] could not remove discarded render",
      harness.deleteError,
    );
  });
});
