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
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AccessibilityInfo, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { environmentCatalog } from "../../connection/catalog";
import { cn } from "../../lib/cn";
import { copyTextWithHaptic, tryCopyTextWithHaptic } from "../../lib/copyTextWithHaptic";
import { createAppObservabilityReportExport } from "../observability/appReportExport";

const HOP_MARK = { ok: "✓", failed: "✕", unchecked: "–" } as const;
const COPIED_LABEL_MS = 2_000;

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
  const [exportFailure, setExportFailure] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const copiedTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const exporter = useMemo(
    () =>
      createAppObservabilityReportExport({
        write: async (reportText) => {
          const copiedText = await tryCopyTextWithHaptic(`${diagnosticsText}\n\n${reportText}`, {
            target: "connection-diagnostics",
          });
          if (!copiedText) throw new Error("Couldn't copy the observability report.");
        },
      }),
    [diagnosticsText],
  );
  // The Copied label is backed by a timer the component owns while mounted; unmounting drops it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- clears the Copied reset timer when the details unmount
  useEffect(
    () => () => {
      if (copiedTimer.current !== null) clearTimeout(copiedTimer.current);
    },
    [],
  );
  const copyDiagnostics = useCallback(() => {
    setExportFailure(null);
    void exporter.exportReport().then((state) => {
      setExportFailure(state.failure);
      if (state.failure !== null) {
        // A failed export still leaves the person the diagnostics they asked for.
        copyTextWithHaptic(diagnosticsText, { target: "connection-diagnostics" });
        return;
      }
      // A press during an export joins it instead of confirming a copy that has not finished.
      if (state.exporting) return;
      setCopied(true);
      AccessibilityInfo.announceForAccessibility(gt`Copied`);
      if (copiedTimer.current !== null) clearTimeout(copiedTimer.current);
      copiedTimer.current = setTimeout(() => {
        copiedTimer.current = null;
        setCopied(false);
      }, COPIED_LABEL_MS);
    });
  }, [diagnosticsText, exporter, gt]);
  return (
    <View className="gap-3">
      <View className="gap-0.5">
        {diagnosis.hops.map((hop) => (
          <Text
            key={hop.hop}
            accessibilityLabel={
              hop.result === "failed"
                ? gt`${{ hop: hop.label }} · Failed`
                : hop.result === "unchecked"
                  ? gt`${{ hop: hop.label }} · Not checked`
                  : gt`${{ hop: hop.label }} · Passed`
            }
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
          // Steps are static strings that may repeat; the row's position is its only identity.
          // oxlint-disable-next-line react/no-array-index-key -- repeated step text leaves the index as the only stable key
          <Text key={index} className="text-sm text-foreground-muted">
            {`${index + 1}. ${step}`}
          </Text>
        ))}
      </View>
      <Text selectable className="font-mono text-xs text-foreground-muted">
        {diagnosis.facts.map(([label, value]) => `${label}: ${value}`).join("\n")}
      </Text>
      <Button
        label={copied ? gt`Copied` : gt`Copy diagnostics`}
        icon="doc.on.doc"
        onPress={copyDiagnostics}
      />
      {exportFailure ? (
        <Text accessibilityRole="alert" className="text-sm text-danger-foreground">
          {exportFailure}
        </Text>
      ) : null}
    </View>
  );
}
