import { nativeApplicationVersion } from "expo-application";
import Constants from "expo-constants";

import { connectionTracesEnabled } from "./diagnosticsSetting";
import { crashReportingAvailable, crashReportsEnabled } from "./observe";
import {
  buildObservabilityReport,
  createObservabilityReportExport,
  observabilityReportText,
  type ObservabilityReportExport,
} from "./reportExport";

const appVariant: unknown = Constants.expoConfig?.extra?.appVariant;

/**
 * The observability report as the app can build it, written through the caller's
 * export so the existing export control owns where it goes.
 */
export function createAppObservabilityReportExport(options: {
  readonly write: (reportText: string) => Promise<void>;
}): ObservabilityReportExport {
  return createObservabilityReportExport({
    build: () =>
      buildObservabilityReport({
        generatedAt: new Date(),
        appVariant: typeof appVariant === "string" ? appVariant : "AppShare",
        appVersion: nativeApplicationVersion ?? Constants.expoConfig?.version ?? undefined,
        crashReportingAvailable,
        crashReportsEnabled: crashReportsEnabled(),
        connectionTracesEnabled: connectionTracesEnabled(),
      }),
    write: (report) => options.write(observabilityReportText(report)),
  });
}
