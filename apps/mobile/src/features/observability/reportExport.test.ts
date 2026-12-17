import { describe, expect, test } from "vite-plus/test";

import {
  buildObservabilityReport,
  createObservabilityReportExport,
  exportFailureReason,
  observabilityReportText,
  type ObservabilityReport,
} from "./reportExport";

const report = (generatedAt: string): ObservabilityReport => ({
  generatedAt,
  entries: [{ label: "App", value: "development" }],
});

describe("observability report export", () => {
  test("a failed export shows the reason and keeps the previous report", async () => {
    let fail = false;
    let attempts = 0;
    const exporter = createObservabilityReportExport({
      build: () => {
        attempts += 1;
        return report(attempts === 1 ? "first" : "second");
      },
      write: async () => {
        if (fail) throw new Error("No space left on device");
      },
    });

    const first = await exporter.exportReport();
    expect(first.failure).toBeNull();
    expect(first.report?.generatedAt).toBe("first");

    fail = true;
    const failed = await exporter.exportReport();
    expect(failed.failure).toBe("No space left on device");
    expect(failed.report).toBe(first.report);
    expect(failed.exporting).toBe(false);

    fail = false;
    const recovered = await exporter.exportReport();
    expect(recovered.failure).toBeNull();
    expect(recovered.report?.generatedAt).toBe("second");
  });

  test("a failure without an error message still has a reason", async () => {
    const exporter = createObservabilityReportExport({
      build: () => report("first"),
      write: async () => {
        throw { code: "EPERM" };
      },
    });

    const state = await exporter.exportReport();
    expect(state.report).toBeNull();
    expect(state.failure).toBe("The observability report could not be exported.");
  });

  test("a second export waits for the running one", async () => {
    let release: (() => void) | undefined;
    const exporter = createObservabilityReportExport({
      build: () => report("first"),
      write: () => new Promise<void>((resolve) => (release = resolve)),
    });

    const running = exporter.exportReport();
    const overlapping = await exporter.exportReport();
    expect(overlapping.exporting).toBe(true);

    release?.();
    await running;
  });

  test("the report names the app, the crash reports and the connection traces", () => {
    const built = buildObservabilityReport({
      generatedAt: new Date("2026-01-02T03:04:05.000Z"),
      appVariant: "preview",
      appVersion: "0.7.2",
      crashReportingAvailable: true,
      crashReportsEnabled: false,
      connectionTracesEnabled: true,
    });

    expect(observabilityReportText(built)).toBe(
      [
        "Observability report",
        "Generated: 2026-01-02T03:04:05.000Z",
        "App: preview 0.7.2",
        "Crash reports: off",
        "Connection traces: on",
      ].join("\n"),
    );
  });

  test("a reason prefers the error message, then the thrown string", () => {
    expect(exportFailureReason(new Error("disk full"))).toBe("disk full");
    expect(exportFailureReason("denied")).toBe("denied");
    expect(exportFailureReason(new Error("  "))).toBe(
      "The observability report could not be exported.",
    );
  });
});
