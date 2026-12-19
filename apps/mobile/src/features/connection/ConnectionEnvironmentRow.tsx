import { errorDisplayMessage } from "@t3tools/client-runtime/errors";
import { msg, T, useGT, useMessages } from "gt-react-native";
import * as Dialog from "../../components/ui/Dialog";
import { ConnectionTraceId } from "./ConnectionTraceId";
import { SymbolView } from "../../components/ui/AppSymbol";
import { hasSavedBearerRoute, hostFreezeNotice } from "@t3tools/client-runtime/connection";
import type { AtomCommandResult } from "@t3tools/client-runtime/state/runtime";
import { type EnvironmentId, resolveEnvironmentMachineKind } from "@t3tools/contracts";
import { useAtomValue } from "@effect/atom-react";
import * as Cause from "effect/Cause";
import { AsyncResult } from "effect/reactivity";
import { useLayoutEffect, useRef, useState } from "react";
import { AccessibilityInfo, Platform, Pressable, View } from "react-native";
import { m as resolveMessage } from "../../i18n/messages";

import { AppText as Text } from "../../components/ui/AppText";
import { EnvironmentMachineSymbol } from "../../components/EnvironmentMachineSymbol";
import { Button } from "../../components/ui/Button";
import { IconButton } from "../../components/ui/IconButton";
import { ThemedSwitch } from "../../components/ui/ThemedSwitch";
import { cn } from "../../lib/cn";
import type { ConnectedEnvironmentSummary } from "../../state/remote-runtime-types";
import { serverEnvironment } from "../../state/server";
import { environmentPresentations } from "../../state/presentation";
import { ConnectionDiagnosisDetails, useConnectionDiagnosis } from "./ConnectionDiagnosisDetails";
import { ConnectionFormField } from "./ConnectionFormField";
import { ConnectionStatusDot } from "./ConnectionStatusDot";
import { environmentStatusText } from "./environmentStatusText";
import type { MessageResolver } from "../../i18n/messages";

function connectionStatusLabel(
  environment: ConnectedEnvironmentSummary,
  resolve: MessageResolver,
): string | null {
  if (!environment.isEnabled && environment.connectionState !== "unsupported") {
    return resolve(msg({ context: "environment is switched off" })`Off`);
  }
  return environmentStatusText(
    {
      phase: environment.connectionState,
      error: environment.connectionError,
      ...(environment.i18nConnectionError === undefined
        ? {}
        : { i18nError: environment.i18nConnectionError }),
      traceId: environment.connectionErrorTraceId,
    },
    resolve,
  );
}

export function ConnectionEnvironmentRow(props: {
  readonly environment: ConnectedEnvironmentSummary;
  readonly expanded: boolean;
  readonly opensDetails?: boolean;
  readonly getEditorRevision: () => number;
  readonly onToggle: () => void;
  readonly onReconnect: (environmentId: EnvironmentId) => void;
  readonly onRemove: (environmentId: EnvironmentId) => void;
  readonly onSetEnabled: (environmentId: EnvironmentId, enabled: boolean) => void;
  readonly onSetPinned?: (environmentId: EnvironmentId, pinned: boolean) => void;
  readonly pinFailed: boolean;
  readonly draftUrl?: string | undefined;
  readonly onDraftUrlChange?: (environmentId: EnvironmentId, url: string | undefined) => void;
  readonly onUpdate: (
    environmentId: EnvironmentId,
    updates: { readonly displayUrl: string },
  ) => Promise<AtomCommandResult<unknown, unknown>>;
}) {
  const gt = useGT();
  const m = useMessages();
  const [localUrl, setLocalUrl] = useState(props.environment.displayUrl);
  const latestSave = useRef(0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire pending completions when the editable row goes away
  useLayoutEffect(
    () => () => {
      latestSave.current++;
    },
    [props.environment.isRelayManaged], // oxlint-disable-line react/exhaustive-effect-dependencies -- isRelayManaged is the reset trigger, not a value read here
  );
  const pinError = props.pinFailed
    ? props.environment.isPinned
      ? gt`Couldn't unpin this environment. Try again.`
      : gt`Couldn't pin this environment. Try again.`
    : null;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- iOS does not announce live regions
  useLayoutEffect(() => {
    if (Platform.OS === "ios" && pinError) AccessibilityInfo.announceForAccessibility(pinError);
  }, [pinError]);
  const url = props.draftUrl ?? localUrl;
  const setUrl = (nextUrl: string) => {
    if (!props.onDraftUrlChange) setLocalUrl(nextUrl);
    props.onDraftUrlChange?.(props.environment.environmentId, nextUrl);
  };
  const serverConfig = useAtomValue(
    serverEnvironment.configValueAtom(props.environment.environmentId),
  );
  const unsupported = props.environment.connectionState === "unsupported";
  const presentation = useAtomValue(
    environmentPresentations.presentationAtom(props.environment.environmentId),
  );
  const canRetry = presentation !== null && hasSavedBearerRoute(presentation.entry);
  const { diagnosis, state: connectionState } = useConnectionDiagnosis(
    props.environment.environmentId,
    presentation,
  );
  const enabled = props.environment.isEnabled && !unsupported;
  const statusLabel = connectionStatusLabel(props.environment, m);
  const statusTraceId = enabled ? props.environment.connectionErrorTraceId : null;
  const hasConnectionFailure = enabled && props.environment.connectionError !== null;
  const freeze = enabled
    ? hostFreezeNotice(props.environment.environmentLabel, serverConfig?.lastEventLoopStall, m)
    : null;
  const isRetrying =
    enabled &&
    (props.environment.connectionState === "connecting" ||
      props.environment.connectionState === "reconnecting");
  const handleSave = async () => {
    const save = ++latestSave.current;
    const revision = props.getEditorRevision();
    const trimmedUrl = url.trim();
    const result = await props.onUpdate(props.environment.environmentId, {
      displayUrl: trimmedUrl,
    });
    if (save !== latestSave.current) return;
    if (AsyncResult.isSuccess(result)) {
      if (revision !== props.getEditorRevision()) return;
      setLocalUrl(trimmedUrl);
      props.onDraftUrlChange?.(props.environment.environmentId, undefined);
      props.onToggle();
      return;
    }
    const error = Cause.squash(result.cause);
    Dialog.alert(
      gt`Could not update environment`,
      error instanceof Error
        ? (errorDisplayMessage(error, resolveMessage) ?? error.message)
        : gt`The environment could not be updated.`,
    );
  };

  const toggleLabel = props.opensDetails
    ? gt`Manage ${{ environment: props.environment.environmentLabel }}`
    : props.expanded
      ? gt`Collapse details for ${{ environment: props.environment.environmentLabel }}`
      : gt`Expand details for ${{ environment: props.environment.environmentLabel }}`;
  const retryText =
    diagnosis && connectionState.phase !== "offline" && connectionState.attempt > 0
      ? gt`Retrying · attempt ${{ attempt: connectionState.attempt }}`
      : null;
  const freezeText = freeze ? `${freeze.title}. ${freeze.description}` : null;
  // An explicit label replaces the Pressable's children, so the status lines
  // below it are only announced when they are part of the label.
  const spokenStatus = [diagnosis?.headline ?? statusLabel, retryText, freezeText]
    .filter((part): part is string => Boolean(part))
    .join(". ");
  const rowLabel = spokenStatus ? `${toggleLabel}. ${spokenStatus}` : toggleLabel;

  return (
    <View className="bg-grouped-card">
      <View className="flex-row items-center gap-3 px-4 py-3.5">
        <Pressable
          className="min-w-0 flex-1 gap-0.5 active:opacity-70"
          accessibilityRole="button"
          accessibilityLabel={rowLabel}
          // iOS announces the expanded state on its own. Android would
          // advertise separate expand/collapse actions that must do what the
          // press does, so they are declared explicitly here.
          accessibilityActions={
            Platform.OS === "android" && !props.opensDetails
              ? [{ name: props.expanded ? "collapse" : "expand" }]
              : undefined
          }
          onAccessibilityAction={
            Platform.OS === "android" && !props.opensDetails
              ? (event) => {
                  if (
                    event.nativeEvent.actionName === "expand" ||
                    event.nativeEvent.actionName === "collapse"
                  ) {
                    props.onToggle();
                  }
                }
              : undefined
          }
          accessibilityState={props.opensDetails ? undefined : { expanded: props.expanded }}
          onPress={props.onToggle}
        >
          <View className="flex-row items-center gap-1.5">
            <ConnectionStatusDot
              state={enabled || unsupported ? props.environment.connectionState : "available"}
              pulse={isRetrying}
              size={8}
            />
            <EnvironmentMachineSymbol
              kind={resolveEnvironmentMachineKind(serverConfig)}
              size={14}
              tintColorClassName="accent-foreground-muted"
            />
            <Text
              className="min-w-0 flex-shrink text-base font-t3-bold leading-snug text-foreground"
              numberOfLines={1}
            >
              {props.environment.environmentLabel}
            </Text>
          </View>
          {!props.environment.isRelayManaged && props.environment.displayUrl.trim() ? (
            <Text className="text-xs text-foreground-muted" numberOfLines={1}>
              {props.environment.displayUrl}
            </Text>
          ) : null}
          {diagnosis ? (
            <>
              <Text className="text-xs text-danger-foreground">{diagnosis.headline}</Text>
              {retryText ? (
                <Text className="text-xs text-foreground-muted">{retryText}</Text>
              ) : null}
            </>
          ) : statusLabel ? (
            <Text
              className={cn(
                "text-xs",
                hasConnectionFailure ? "text-danger-foreground" : "text-foreground-muted",
              )}
              numberOfLines={props.expanded ? undefined : 1}
              selectable={props.expanded}
            >
              {statusLabel}
              {statusTraceId ? (
                <ConnectionTraceId
                  traceId={statusTraceId}
                  tone={hasConnectionFailure ? "danger" : "muted"}
                  activation="longPress"
                />
              ) : null}
            </Text>
          ) : null}
          {freeze ? (
            <Text
              className="text-xs text-warning-foreground"
              numberOfLines={props.expanded ? undefined : 1}
            >
              {freezeText}
            </Text>
          ) : null}
        </Pressable>

        {props.onSetPinned ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={
              props.environment.isPinned
                ? gt`Unpin ${{ environment: props.environment.environmentLabel }}`
                : gt`Pin ${{ environment: props.environment.environmentLabel }}`
            }
            accessibilityState={{ selected: props.environment.isPinned }}
            onPress={() =>
              props.onSetPinned?.(props.environment.environmentId, !props.environment.isPinned)
            }
            className="min-h-11 min-w-11 items-center justify-center rounded-xl active:opacity-65 android:min-h-12 android:min-w-12"
          >
            <SymbolView
              name="pin"
              size={15}
              tintColorClassName={
                props.environment.isPinned ? "accent-foreground" : "accent-icon-subtle"
              }
              type="monochrome"
            />
          </Pressable>
        ) : null}

        <ThemedSwitch
          accessibilityLabel={gt`Enable ${{ environment: props.environment.environmentLabel }}`}
          style={{ alignSelf: "center" }}
          disabled={unsupported && !canRetry}
          onValueChange={(next) => props.onSetEnabled(props.environment.environmentId, next)}
          value={enabled}
        />
        <Pressable
          accessible={false}
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          onPress={props.onToggle}
          style={{
            minWidth: 44,
            minHeight: 44,
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          <SymbolView
            name={props.opensDetails ? "chevron.right" : "chevron.down"}
            size={12}
            tintColorClassName="accent-icon-subtle"
            type="monochrome"
            style={{ transform: [{ rotate: props.expanded ? "180deg" : "0deg" }] }}
          />
        </Pressable>
      </View>

      {pinError ? (
        <Text accessibilityLiveRegion="polite" className="px-4 pb-3 text-sm text-danger-foreground">
          {pinError}
        </Text>
      ) : null}

      {/* Opens in place without a resize or fade: those animations held the details back for
          about half a second on slower Android phones. */}
      {props.expanded ? (
        <View className="gap-3 px-4 pb-4">
          {diagnosis ? (
            <ConnectionDiagnosisDetails
              hostLabel={props.environment.environmentLabel}
              diagnosis={diagnosis}
            />
          ) : null}
          {props.environment.isRelayManaged ? (
            <Text className="text-sm text-foreground-muted">
              {gt`Managed by ${{ product: "relay" }}. Tunnel details update automatically.`}
            </Text>
          ) : (
            <ConnectionFormField
              label="URL"
              autoCapitalize="none"
              autoCorrect={false}
              keyboardType="url"
              placeholder="192.168.1.100:8080"
              value={url}
              onChangeText={setUrl}
            />
          )}

          {Platform.OS === "android" ? (
            <View className="flex-row items-center justify-end gap-2">
              {props.environment.isRelayManaged ? null : (
                <View className="flex-1">
                  <Button
                    label={gt`Save`}
                    tone="primary"
                    fullWidth
                    onPress={() => {
                      void handleSave();
                    }}
                  />
                </View>
              )}
              <IconButton
                accessibilityLabel={gt`Reconnect ${{ environment: props.environment.environmentLabel }}`}
                icon="arrow.clockwise"
                variant="tonal"
                disabled={!enabled}
                onPress={() => props.onReconnect(props.environment.environmentId)}
              />
              <IconButton
                accessibilityLabel={gt`Remove ${{ environment: props.environment.environmentLabel }}`}
                icon="trash"
                variant="danger"
                onPress={() => props.onRemove(props.environment.environmentId)}
              />
            </View>
          ) : (
            <View className="flex-row justify-end gap-2">
              {props.environment.isRelayManaged ? null : (
                <Pressable
                  accessibilityRole="button"
                  className="min-h-11 flex-1 android:min-h-12 flex-row items-center justify-center gap-1.5 rounded-[14px] bg-primary px-3.5 py-2.5 active:opacity-70"
                  onPress={handleSave}
                >
                  <SymbolView
                    name="checkmark"
                    size={13}
                    tintColorClassName="accent-primary-foreground"
                    type="monochrome"
                  />
                  <Text className="text-xs font-t3-bold tracking-[0.8px] uppercase text-primary-foreground">
                    <T>Save</T>
                  </Text>
                </Pressable>
              )}

              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Reconnect ${{ environment: props.environment.environmentLabel }}`}
                accessibilityState={{ disabled: !enabled }}
                className="h-11 w-11 android:h-12 android:w-12 items-center justify-center rounded-[14px] border border-input-border bg-input active:opacity-70 disabled:opacity-40"
                disabled={!enabled}
                onPress={() => props.onReconnect(props.environment.environmentId)}
              >
                <SymbolView
                  name="arrow.clockwise"
                  size={14}
                  tintColorClassName="accent-icon-subtle"
                  type="monochrome"
                />
              </Pressable>

              <Pressable
                accessibilityRole="button"
                accessibilityLabel={gt`Remove ${{ environment: props.environment.environmentLabel }}`}
                className="h-11 w-11 android:h-12 android:w-12 items-center justify-center rounded-[14px] border border-danger-border bg-danger active:opacity-70"
                onPress={() => props.onRemove(props.environment.environmentId)}
              >
                <SymbolView
                  name="trash"
                  size={14}
                  tintColorClassName="accent-danger-foreground"
                  type="monochrome"
                />
              </Pressable>
            </View>
          )}
        </View>
      ) : null}
    </View>
  );
}
