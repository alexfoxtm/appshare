/**
 * The exported support report is assembled from constants captured at import and
 * settings read at build time. These cases pin each fallback so a change to one
 * shows up as a failing row instead of a silently different report.
 */

import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

import type {
  ObservabilityReport,
  ObservabilityReportExport,
  ObservabilityReportInput,
} from "./reportExport";

const harness = vi.hoisted(() => {
  const crashReportsEnabled = vi.fn();
  const connectionTracesEnabled = vi.fn();
  const buildObservabilityReport = vi.fn();
  const createObservabilityReportExport = vi.fn();
  const observabilityReportText = vi.fn();
  return {
    appVariant: undefined as unknown,
    expoConfigVersion: undefined as string | undefined,
    nativeApplicationVersion: undefined as string | undefined,
    crashReportingAvailable: true,
    crashReportsEnabled,
    connectionTracesEnabled,
    buildObservabilityReport,
    createObservabilityReportExport,
    observabilityReportText,
  };
});

vi.mock("expo-application", () => ({
  get nativeApplicationVersion() {
    return harness.nativeApplicationVersion;
  },
}));

vi.mock("expo-constants", () => ({
  default: {
    get expoConfig() {
      return {
        version: harness.expoConfigVersion,
        extra: { appVariant: harness.appVariant },
      };
    },
  },
}));

vi.mock("./diagnosticsSetting", () => ({
  connectionTracesEnabled: harness.connectionTracesEnabled,
}));

vi.mock("./observe", () => ({
  get crashReportingAvailable() {
    return harness.crashReportingAvailable;
  },
  crashReportsEnabled: harness.crashReportsEnabled,
}));

vi.mock("./reportExport", () => ({
  buildObservabilityReport: harness.buildObservabilityReport,
  createObservabilityReportExport: harness.createObservabilityReportExport,
  observabilityReportText: harness.observabilityReportText,
}));

const report: ObservabilityReport = {
  generatedAt: "2026-01-02T03:04:05.000Z",
  entries: [{ label: "App", value: "AppShare" }],
};

const exportState = { report: null, failure: null, exporting: false } as const;

const exported: ObservabilityReportExport = {
  getState: () => exportState,
  subscribe: () => () => {},
  exportReport: async () => exportState,
};

interface ExportOptions {
  readonly build: () => ObservabilityReport;
  readonly write: (report: ObservabilityReport) => Promise<void>;
}

function lastBuildInput(): ObservabilityReportInput {
  const call = harness.buildObservabilityReport.mock.calls.at(-1);
  if (!call) throw new Error("buildObservabilityReport was not called");
  return call[0] as ObservabilityReportInput;
}

function lastExportOptions(): ExportOptions {
  const call = harness.createObservabilityReportExport.mock.calls.at(-1);
  if (!call) throw new Error("createObservabilityReportExport was not called");
  return call[0] as ExportOptions;
}

async function loadModule() {
  vi.resetModules();
  return import("./appReportExport");
}

async function createExport(write: (text: string) => Promise<void> = async () => {}) {
  const { createAppObservabilityReportExport } = await loadModule();
  return createAppObservabilityReportExport({ write });
}

async function buildReport(): Promise<ObservabilityReport> {
  await createExport();
  return lastExportOptions().build();
}

beforeEach(() => {
  harness.appVariant = undefined;
  harness.expoConfigVersion = undefined;
  harness.nativeApplicationVersion = undefined;
  harness.crashReportingAvailable = true;
  harness.crashReportsEnabled.mockReset();
  harness.crashReportsEnabled.mockReturnValue(true);
  harness.connectionTracesEnabled.mockReset();
  harness.connectionTracesEnabled.mockReturnValue(true);
  harness.buildObservabilityReport.mockReset();
  harness.buildObservabilityReport.mockReturnValue(report);
  harness.createObservabilityReportExport.mockReset();
  harness.createObservabilityReportExport.mockReturnValue(exported);
  harness.observabilityReportText.mockReset();
  harness.observabilityReportText.mockReturnValue("rendered report");
});

describe("the app variant", () => {
  it.each([
    ["a string variant", "preview", "preview"],
    ["a missing variant", undefined, "AppShare"],
    ["a non-string variant", 7, "AppShare"],
  ])("uses %s", async (_case, appVariant, expected) => {
    harness.appVariant = appVariant;

    await buildReport();

    expect(lastBuildInput().appVariant).toBe(expected);
  });
});

describe("the app version", () => {
  it.each([
    ["the native version first", "1.2.3", "9.9.9", "1.2.3"],
    ["the Expo config version second", undefined, "9.9.9", "9.9.9"],
    ["undefined when both are missing", undefined, undefined, undefined],
  ])("uses %s", async (_case, native, config, expected) => {
    harness.nativeApplicationVersion = native;
    harness.expoConfigVersion = config;

    await buildReport();

    expect(lastBuildInput().appVersion).toBe(expected);
  });
});

describe("the report input", () => {
  it.each([true, false])("passes crashReportingAvailable through as %s", async (available) => {
    harness.crashReportingAvailable = available;

    await buildReport();

    expect(lastBuildInput().crashReportingAvailable).toBe(available);
  });

  it("reads the saved settings when the report is built, not when the export is created", async () => {
    await createExport();

    expect(harness.crashReportsEnabled).not.toHaveBeenCalled();
    expect(harness.connectionTracesEnabled).not.toHaveBeenCalled();

    lastExportOptions().build();

    expect(harness.crashReportsEnabled).toHaveBeenCalledOnce();
    expect(harness.connectionTracesEnabled).toHaveBeenCalledOnce();
    expect(lastBuildInput()).toMatchObject({
      crashReportsEnabled: true,
      connectionTracesEnabled: true,
    });
  });

  it("stamps the report with a Date", async () => {
    const before = Date.now();

    await buildReport();

    const generatedAt = lastBuildInput().generatedAt;
    expect(generatedAt).toBeInstanceOf(Date);
    expect(generatedAt.getTime()).toBeGreaterThanOrEqual(before);
  });
});

describe("the export", () => {
  it("writes the rendered report text instead of the report object", async () => {
    const write = vi.fn(async () => {});
    await createExport(write);

    await lastExportOptions().write(report);

    expect(harness.observabilityReportText).toHaveBeenCalledExactlyOnceWith(report);
    expect(write).toHaveBeenCalledExactlyOnceWith("rendered report");
    expect(write).not.toHaveBeenCalledWith(report);
  });

  it("exposes the shape createObservabilityReportExport returns", async () => {
    const result = await createExport();

    expect(result).toBe(exported);
    expect(Object.keys(result).sort()).toEqual(["exportReport", "getState", "subscribe"]);
  });
});
