/**
 * The observability report attached to a bug report. A failed export keeps the
 * last report that reached the writer and only adds the reason it failed.
 */

export interface ObservabilityReportEntry {
  readonly label: string;
  readonly value: string;
}

export interface ObservabilityReport {
  readonly generatedAt: string;
  readonly entries: readonly ObservabilityReportEntry[];
}

export interface ObservabilityReportInput {
  readonly generatedAt: Date;
  readonly appVariant: string;
  readonly appVersion?: string | undefined;
  readonly crashReportingAvailable: boolean;
  readonly crashReportsEnabled: boolean;
  readonly connectionTracesEnabled: boolean;
}

export function buildObservabilityReport(input: ObservabilityReportInput): ObservabilityReport {
  const entries: ObservabilityReportEntry[] = [
    {
      label: "App",
      value:
        input.appVersion === undefined
          ? input.appVariant
          : `${input.appVariant} ${input.appVersion}`,
    },
    {
      label: "Crash reports",
      value: input.crashReportingAvailable
        ? input.crashReportsEnabled
          ? "on"
          : "off"
        : "unavailable",
    },
    { label: "Connection traces", value: input.connectionTracesEnabled ? "on" : "off" },
  ];
  return { generatedAt: input.generatedAt.toISOString(), entries };
}

export function observabilityReportText(report: ObservabilityReport): string {
  return [
    "Observability report",
    `Generated: ${report.generatedAt}`,
    ...report.entries.map((entry) => `${entry.label}: ${entry.value}`),
  ].join("\n");
}

export type ObservabilityReportWriter = (report: ObservabilityReport) => Promise<void>;

export interface ObservabilityReportState {
  readonly report: ObservabilityReport | null;
  readonly failure: string | null;
  readonly exporting: boolean;
}

export interface ObservabilityReportExport {
  readonly getState: () => ObservabilityReportState;
  readonly subscribe: (listener: () => void) => () => void;
  readonly exportReport: () => Promise<ObservabilityReportState>;
}

export function exportFailureReason(error: unknown): string {
  if (error instanceof Error && error.message.trim() !== "") return error.message;
  if (typeof error === "string" && error.trim() !== "") return error;
  return "The observability report could not be exported.";
}

export function createObservabilityReportExport(options: {
  readonly build: () => ObservabilityReport;
  readonly write: ObservabilityReportWriter;
}): ObservabilityReportExport {
  let state: ObservabilityReportState = { report: null, failure: null, exporting: false };
  const listeners = new Set<() => void>();
  const setState = (next: ObservabilityReportState) => {
    state = next;
    for (const listener of listeners) listener();
  };
  return {
    getState: () => state,
    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    async exportReport() {
      if (state.exporting) return state;
      setState({ ...state, exporting: true });
      try {
        const report = options.build();
        await options.write(report);
        setState({ report, failure: null, exporting: false });
      } catch (error) {
        // Keep the last report that reached the writer, so a failed export never empties it.
        setState({ report: state.report, failure: exportFailureReason(error), exporting: false });
      }
      return state;
    },
  };
}
