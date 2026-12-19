import { afterEach, beforeEach, describe, expect, test, vi } from "vite-plus/test";

type SavedPreferences = { connectionTracesEnabled?: boolean };

const loadPreferences = vi.hoisted(() => vi.fn<() => Promise<SavedPreferences>>());

vi.mock("../../persistence/imperative", () => ({ loadPreferences }));

type DiagnosticsSetting = typeof import("./diagnosticsSetting");

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

// The module loads its saved preference through a floating `import(...).then(...).then(...)`
// chain, so a fresh module instance is imported per case and its dynamic import awaited.
async function importSetting(): Promise<DiagnosticsSetting> {
  vi.resetModules();
  const setting = await import("./diagnosticsSetting");
  await vi.dynamicImportSettled();
  return setting;
}

async function flushMicrotasks(): Promise<void> {
  for (let i = 0; i < 10; i += 1) await Promise.resolve();
}

beforeEach(() => {
  loadPreferences.mockReset();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("connection traces setting", () => {
  test("starts off until the saved preference loads", async () => {
    const load = deferred<SavedPreferences>();
    loadPreferences.mockReturnValue(load.promise);

    const setting = await importSetting();

    expect(setting.connectionTracesEnabled()).toBe(false);
  });

  test.each([true, false])(
    "setConnectionTracesEnabled(%s) applies immediately",
    async (enabled) => {
      const load = deferred<SavedPreferences>();
      loadPreferences.mockReturnValue(load.promise);
      const setting = await importSetting();

      setting.setConnectionTracesEnabled(enabled);

      expect(setting.connectionTracesEnabled()).toBe(enabled);
    },
  );

  for (const [saved, expected] of [
    [true, true],
    [undefined, true],
    [false, false],
  ] as const) {
    test(`a saved ${String(saved)} preference ${
      expected ? "turns traces on" : "leaves traces off"
    } when nothing changed`, async () => {
      const load = deferred<SavedPreferences>();
      loadPreferences.mockReturnValue(load.promise);
      const setting = await importSetting();
      expect(setting.connectionTracesEnabled()).toBe(false);

      load.resolve({ connectionTracesEnabled: saved });
      await flushMicrotasks();

      expect(setting.connectionTracesEnabled()).toBe(expected);
    });
  }

  test.each([true, false])("a set(%s) before the load wins", async (chosen) => {
    const load = deferred<SavedPreferences>();
    loadPreferences.mockReturnValue(load.promise);
    const setting = await importSetting();

    setting.setConnectionTracesEnabled(chosen);
    load.resolve({ connectionTracesEnabled: !chosen });
    await flushMicrotasks();

    expect(setting.connectionTracesEnabled()).toBe(chosen);
  });

  test("a rejected load keeps the current value and warns once", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const load = deferred<SavedPreferences>();
    loadPreferences.mockReturnValue(load.promise);
    const setting = await importSetting();
    setting.setConnectionTracesEnabled(true);

    load.reject(new Error("storage unavailable"));
    await flushMicrotasks();

    expect(setting.connectionTracesEnabled()).toBe(true);
    expect(warn).toHaveBeenCalledTimes(1);
  });
});
