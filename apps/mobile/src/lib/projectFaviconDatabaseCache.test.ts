import {
  PROJECT_FAVICON_MAX_DATA_URL_LENGTH,
  PROJECT_FAVICON_THUMBNAIL_SIZE,
  type ProjectFaviconEntry,
} from "@t3tools/client-runtime/project-favicon-cache";
import { EnvironmentId } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

type Storage = {
  readonly list: () => Promise<ReadonlyArray<unknown>>;
  readonly put: (key: string, entry: ProjectFaviconEntry) => Promise<void>;
  readonly remove: (key: string, entry: ProjectFaviconEntry) => Promise<void>;
};

const harness = vi.hoisted(() => ({
  captured: undefined as { readonly storage: Storage } | undefined,
  image: {
    loadAsync: vi.fn(),
    writeToCacheAsync: vi.fn(),
    getCachePathAsync: vi.fn(),
  },
  file: {
    sizes: [] as Array<number>,
    base64: vi.fn(),
    delete: vi.fn(),
  },
}));

vi.mock("expo-image", () => ({ Image: harness.image }));

vi.mock("expo-file-system", () => ({
  File: class {
    constructor(readonly uri: string) {}
    get size() {
      return harness.file.sizes.shift() ?? 0;
    }
    base64() {
      return harness.file.base64();
    }
    delete() {
      harness.file.delete();
    }
  },
}));

vi.mock("../persistence/mobile-database", () => ({}));

// The storage adapter is internal to the shared cache; capture it while keeping the real cache.
vi.mock("@t3tools/client-runtime/project-favicon-cache", async (importOriginal) => {
  const actual =
    await importOriginal<typeof import("@t3tools/client-runtime/project-favicon-cache")>();
  return {
    ...actual,
    createProjectFaviconCache: (input: Parameters<typeof actual.createProjectFaviconCache>[0]) => {
      harness.captured = input;
      return actual.createProjectFaviconCache(input);
    },
  };
});

type DatabaseService = Parameters<
  typeof import("./projectFaviconDatabaseCache").attachProjectFaviconDatabase
>[0];

const environmentId = EnvironmentId.make("environment-1");
const entry: ProjectFaviconEntry = {
  environmentId,
  cwd: "/workspace",
  faviconPath: null,
  revision: "revision-1",
  dataUrl: "data:image/png;base64,aWNvbg==",
};
const imageUrl = "https://icons.test/project.png";
const signal = () => new AbortController().signal;
const releases: Array<ReturnType<typeof vi.fn>> = [];

function makeDatabase() {
  const rows = new Map<string, { readonly kind: string; readonly payload: string }>();
  const saved: Array<ReadonlyArray<unknown>> = [];
  const removed: Array<ReadonlyArray<unknown>> = [];
  let seeded = 0;
  const rowKey = (environment: string, kind: string, cacheKey: string) =>
    `${environment}\u0000${kind}\u0000${cacheKey}`;
  const service = {
    listCache: (kind: string) =>
      Effect.sync(() =>
        [...rows.values()].filter((row) => row.kind === kind).map((row) => row.payload),
      ),
    saveCache: (
      environment: string,
      kind: string,
      cacheKey: string,
      schemaVersion: number,
      payload: string,
    ) => {
      saved.push([environment, kind, cacheKey, schemaVersion, payload]);
      return Effect.sync(() => {
        rows.set(rowKey(environment, kind, cacheKey), { kind, payload });
      });
    },
    removeCache: (environment: string, kind: string, cacheKey: string) => {
      removed.push([environment, kind, cacheKey]);
      return Effect.sync(() => {
        rows.delete(rowKey(environment, kind, cacheKey));
      });
    },
  };
  return {
    service: service as unknown as DatabaseService,
    rows,
    saved,
    removed,
    seed: (kind: string, payload: string) => {
      rows.set(rowKey("seed-environment", kind, `seed-${seeded++}`), { kind, payload });
    },
  };
}

let cacheModule: typeof import("./projectFaviconDatabaseCache");

function storage(): Storage {
  if (!harness.captured) throw new Error("Project favicon storage was not captured.");
  return harness.captured.storage;
}

beforeEach(async () => {
  vi.resetAllMocks();
  releases.length = 0;
  harness.captured = undefined;
  harness.file.sizes = [];
  harness.image.loadAsync.mockImplementation(async () => {
    const release = vi.fn();
    releases.push(release);
    return { width: 16, height: 16, release };
  });
  harness.image.writeToCacheAsync.mockResolvedValue(undefined);
  harness.image.getCachePathAsync.mockImplementation(
    async (cacheKey: string) => `file:///cache/${cacheKey}`,
  );
  harness.file.base64.mockResolvedValue("iVBORw0KGgoAAAA");
  vi.resetModules();
  cacheModule = await import("./projectFaviconDatabaseCache");
});

describe("project favicon storage adapter", () => {
  it("rejects list, put and remove before the database is attached", async () => {
    await expect(storage().list()).rejects.toThrow("Project icon storage is not attached.");
    await expect(storage().put("key-1", entry)).rejects.toThrow(
      "Project icon storage is not attached.",
    );
    await expect(storage().remove("key-1", entry)).rejects.toThrow(
      "Project icon storage is not attached.",
    );
  });

  it("lists parsed payloads and drops one that is not JSON", async () => {
    const database = makeDatabase();
    cacheModule.attachProjectFaviconDatabase(database.service);
    database.seed("project-favicon", JSON.stringify(entry));
    database.seed("project-favicon", "{not json");
    database.seed("shell", JSON.stringify({ ...entry, cwd: "/other" }));

    await expect(storage().list()).resolves.toEqual([entry]);
  });

  it("saves an entry with its environment, cache kind and schema version", async () => {
    const database = makeDatabase();
    cacheModule.attachProjectFaviconDatabase(database.service);

    await storage().put("favicon-key", entry);

    expect(database.saved).toEqual([
      [environmentId, "project-favicon", "favicon-key", 1, JSON.stringify(entry)],
    ]);
  });

  it("removes an entry from its own environment", async () => {
    const database = makeDatabase();
    cacheModule.attachProjectFaviconDatabase(database.service);
    await storage().put("favicon-key", entry);

    await storage().remove("favicon-key", entry);

    expect(database.removed).toEqual([[environmentId, "project-favicon", "favicon-key"]]);
    expect(database.rows.size).toBe(0);
  });
});

describe("downscaleProjectFavicon", () => {
  const run = (abortSignal: AbortSignal = signal()) =>
    cacheModule.downscaleProjectFavicon({ url: imageUrl }, abortSignal);

  it("falls back to the smaller size when the thumbnail is over the cache limit", async () => {
    harness.file.sizes = [PROJECT_FAVICON_MAX_DATA_URL_LENGTH + 1, 32];
    harness.file.base64.mockResolvedValue("iVBORw0KGgoAAAA");

    await expect(run()).resolves.toBe("data:image/png;base64,iVBORw0KGgoAAAA");

    expect(harness.image.loadAsync.mock.calls).toEqual([
      [
        imageUrl,
        { maxWidth: PROJECT_FAVICON_THUMBNAIL_SIZE, maxHeight: PROJECT_FAVICON_THUMBNAIL_SIZE },
      ],
      [
        imageUrl,
        {
          maxWidth: PROJECT_FAVICON_THUMBNAIL_SIZE / 2,
          maxHeight: PROJECT_FAVICON_THUMBNAIL_SIZE / 2,
        },
      ],
    ]);
    expect(harness.image.writeToCacheAsync.mock.calls.map(([, key]) => key)).toEqual([
      `t3-favicon-thumbnail:${PROJECT_FAVICON_THUMBNAIL_SIZE}:${imageUrl}`,
      `t3-favicon-thumbnail:${PROJECT_FAVICON_THUMBNAIL_SIZE / 2}:${imageUrl}`,
    ]);
    expect(harness.file.delete).toHaveBeenCalledTimes(2);
    expect(releases).toHaveLength(2);
    releases.forEach((release) => expect(release).toHaveBeenCalledTimes(1));
  });

  it("returns a data URL that fits the cache limit", async () => {
    harness.file.sizes = [PROJECT_FAVICON_MAX_DATA_URL_LENGTH];
    harness.file.base64.mockResolvedValue("iVBORw0KGgoAAAA");

    await expect(run()).resolves.toBe("data:image/png;base64,iVBORw0KGgoAAAA");

    expect(harness.image.loadAsync).toHaveBeenCalledTimes(1);
    expect(harness.file.delete).toHaveBeenCalledTimes(1);
  });

  it("throws for an unsupported thumbnail encoding after deleting the file", async () => {
    harness.file.base64.mockResolvedValue("AAAA");

    await expect(run()).rejects.toThrow("Unsupported project icon thumbnail encoding.");

    expect(harness.file.delete).toHaveBeenCalledTimes(1);
    expect(releases).toHaveLength(1);
    expect(releases[0]).toHaveBeenCalledTimes(1);
  });

  it("returns JPEG for /9j/ bytes and PNG for a PNG header", async () => {
    harness.file.base64.mockResolvedValueOnce("/9j/4AAQ").mockResolvedValueOnce("iVBORw0KGgoAAAA");

    await expect(run()).resolves.toBe("data:image/jpeg;base64,/9j/4AAQ");
    await expect(run()).resolves.toBe("data:image/png;base64,iVBORw0KGgoAAAA");

    expect(harness.file.delete).toHaveBeenCalledTimes(2);
  });

  it("throws when both sizes exceed the cache limit", async () => {
    harness.file.sizes = [
      PROJECT_FAVICON_MAX_DATA_URL_LENGTH + 1,
      PROJECT_FAVICON_MAX_DATA_URL_LENGTH + 1,
    ];

    await expect(run()).rejects.toThrow("Project icon thumbnail exceeds the cache limit.");

    expect(harness.image.loadAsync).toHaveBeenCalledTimes(2);
    expect(harness.file.delete).toHaveBeenCalledTimes(2);
    expect(releases).toHaveLength(2);
    releases.forEach((release) => expect(release).toHaveBeenCalledTimes(1));
  });

  it("aborts before decoding or writing for an already-aborted signal", async () => {
    await expect(run(AbortSignal.abort())).rejects.toThrow(/aborted/i);

    expect(harness.image.loadAsync).not.toHaveBeenCalled();
    expect(harness.image.writeToCacheAsync).not.toHaveBeenCalled();
    expect(harness.file.delete).not.toHaveBeenCalled();
  });

  it("aborts before writing when the signal aborts during decoding", async () => {
    const controller = new AbortController();
    harness.image.loadAsync.mockImplementation(async () => {
      const release = vi.fn();
      releases.push(release);
      controller.abort();
      return { width: 16, height: 16, release };
    });

    await expect(run(controller.signal)).rejects.toThrow(/aborted/i);

    expect(harness.image.writeToCacheAsync).not.toHaveBeenCalled();
    expect(harness.file.delete).not.toHaveBeenCalled();
    expect(releases[0]).toHaveBeenCalledTimes(1);
  });
});
