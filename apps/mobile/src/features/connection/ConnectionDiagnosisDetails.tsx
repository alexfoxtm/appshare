import { T, useGT, useMessages } from "gt-react-native";
import { useAtomValue } from "@effect/atom-react";
import {
  AVAILABLE_CONNECTION_STATE,
  type ConnectionDiagnosis,
  connectionDiagnosisText,
  connectionRoutes,
  hasRelayRoute,
  presentConnectionDiagnosis,
  type EnvironmentPresentation,
} from "@t3tools/client-runtime/connection";
import type { EnvironmentId } from "@t3tools/contracts";
import Constants from "expo-constants";
import { AsyncResult } from "effect/reactivity";
import { useCallback, useMemo, useRef, useState } from "react";
import { View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { environmentCatalog } from "../../connection/catalog";
import { cn } from "../../lib/cn";
import { copyTextWithHaptic, tryCopyTextWithHaptic } from "../../lib/copyTextWithHaptic";
import { createAppObservabilityReportExport } from "../observability/appReportExport";

const HOP_MARK = { ok: "✓", failed: "✕", unchecked: "–" } as const;

/** Same model as the web Settings row; null while connected, off, or not failed. */
export function useConnectionDiagnosis(
  environmentId: EnvironmentId,
  presentation: EnvironmentPresentation | null,
) {
  const messages = useMessages();
  const state = AsyncResult.getOrElse(
    useAtomValue(environmentCatalog.stateAtom(environmentId)),
    () => AVAILABLE_CONNECTION_STATE,
  );
  if (presentation === null || !presentation.entry.enabled) return { diagnosis: null, state };
  const phase = presentation.connection.phase;
  if (
    phase === "connected" ||
    phase === "unsupported" ||
    (state.phase === "blocked" &&
      state.lastFailure?._tag === "ConnectionBlockedError" &&
      state.lastFailure.userActionRequired === true)
  ) {
    return { diagnosis: null, state };
  }
  const relayOnly =
    connectionRoutes(presentation.entry).length === 1 && hasRelayRoute(presentation.entry);
  const diagnosis = presentConnectionDiagnosis(
    {
      hostLabel: presentation.entry.target.label,
      state,
      via: relayOnly ? "relay" : "direct",
      clientVersion: Constants.expoConfig?.version,
      serverVersion: presentation.serverConfig?.environment.serverVersion,
    },
    messages,
  );
  return { diagnosis: diagnosis && { ...diagnosis, moreInfoUrl: null }, state };
}

export function ConnectionDiagnosisDetails(props: {
  readonly hostLabel: string;
  readonly diagnosis: ConnectionDiagnosis;
}) {
  const gt = useGT();
  const { diagnosis } = props;
  const diagnosticsText = connectionDiagnosisText(props.hostLabel, diagnosis);
  const diagnosticsTextRef = useRef(diagnosticsText);
  const [exportFailure, setExportFailure] = useState<string | null>(null);
  const exporter = useMemo(
    () =>
      createAppObservabilityReportExport({
        write: async (reportText) => {
          const copied = await tryCopyTextWithHaptic(
            `${diagnosticsTextRef.current}\n\n${reportText}`,
            { target: "connection-diagnostics" },
          );
          if (!copied) throw new Error("Couldn't copy the observability report.");
        },
      }),
    [],
  );
  const copyDiagnostics = useCallback(() => {
    diagnosticsTextRef.current = diagnosticsText;
    setExportFailure(null);
    void exporter.exportReport().then((state) => {
      setExportFailure(state.failure);
      // A failed export still leaves the person the diagnostics they asked for.
      if (state.failure !== null) {
        copyTextWithHaptic(diagnosticsTextRef.current, { target: "connection-diagnostics" });
      }
    });
  }, [diagnosticsText, exporter]);
  return (
    <View className="gap-3">
      <View className="gap-0.5">
        {diagnosis.hops.map((hop) => (
          <Text
            key={hop.hop}
            className={cn(
              "text-sm",
              hop.result === "failed" ? "text-danger-foreground" : "text-foreground-muted",
            )}
          >
            {hop.result === "failed"
              ? gt`${{ mark: HOP_MARK[hop.result] }}  ${{ hop: hop.label }} · Failed`
              : hop.result === "unchecked"
                ? gt`${{ mark: HOP_MARK[hop.result] }}  ${{ hop: hop.label }} · Not checked`
                : `${HOP_MARK[hop.result]}  ${hop.label}`}
          </Text>
        ))}
      </View>
      <View className="gap-0.5">
        <Text className="text-sm font-t3-bold text-foreground">
          <T>What to try</T>
        </Text>
        {diagnosis.steps.map((step, index) => (
          <Text key={step} className="text-sm text-foreground-muted">
            {`${index + 1}. ${step}`}
          </Text>
        ))}
      </View>
      <Text selectable className="font-mono text-xs text-foreground-muted">
        {diagnosis.facts.map(([label, value]) => `${label}: ${value}`).join("\n")}
      </Text>
      <Button label={gt`Copy diagnostics`} icon="doc.on.doc" onPress={copyDiagnostics} />
      {exportFailure ? (
        <Text accessibilityRole="alert" className="text-sm text-danger-foreground">
          {exportFailure}
        </Text>
      ) : null}
    </View>
  );
}
