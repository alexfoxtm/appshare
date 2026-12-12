import { AppShareConnection } from "@t3tools/client-runtime/connection";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { type RefObject, use, useCallback, useLayoutEffect, useRef, useState } from "react";
import {
  AccessibilityInfo,
  AppState,
  type EventSubscription,
  findNodeHandle,
  Platform,
  View,
} from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { SheetOpenContext } from "../../components/ui/SheetOpenContext";
import { scanPairing } from "../../connection/onboarding";
import { isAppSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { ConnectionScrollView } from "./ConnectionScrollView";
import { PairingAnchor, isPairingAnchorTag, newMountToken } from "./PairingAnchor";
import { appSharePairingErrorText } from "./pairing";

const isAppShareError = Schema.is(AppShareConnection.AppShareError);

export function canScanPairingCode() {
  return PairingAnchor !== null && isAppSharePairingAvailable();
}

export function PairingUnavailable() {
  return (
    <T>Pairing isn't available in this build. Use a version of AppShare that supports pairing.</T>
  );
}

type SheetError = { readonly text: string; readonly attempt: symbol | null };

function PairingError({
  error,
  pending,
}: {
  readonly error: SheetError;
  readonly pending: RefObject<symbol | null>;
}) {
  const open = use(SheetOpenContext);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- deliver once after the error commits, even if the sheet stays mounted while closing
  useLayoutEffect(() => {
    if (error.attempt === null || pending.current !== error.attempt) return;
    pending.current = null;
    if (open && AppState.currentState === "active") {
      AccessibilityInfo.announceForAccessibility(error.text);
    }
  }, [error, open, pending]);

  return (
    <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
      {error.text}
    </Text>
  );
}

/**
 * Pairs this app with a Mac through the native scan screen. There is no text
 * ingress: the QR payload, the comparison digits and the answer stay native,
 * and JS only passes safe copy out and reads the canonical envelope in.
 */
export function PairEnvironmentSheet(props: {
  readonly onClose: () => void;
  readonly onSaved: () => void;
}) {
  const gt = useGT();
  const scanAvailable = canScanPairingCode();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  // This mount's identity, never reused. It keys the command and rides the
  // anchor view, so a recycled Fabric tag cannot join or stand in for it.
  const [mountToken] = useState(() => newMountToken());
  const anchorRef = useRef<unknown>(null);
  // Scan and Close must exclude each other even before the next render.
  const busyRef = useRef(false);
  const mountedRef = useRef(true);
  const [anchorTag, setAnchorTag] = useState<number | null>(null);
  const [closing, setClosing] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<SheetError | null>(null);
  const activitySubscription = useRef<EventSubscription | null>(null);
  const pendingAnnouncement = useRef<symbol | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps a ref in step with this mount's lifetime so a held native reply cannot dismiss a newer sheet
  useLayoutEffect(() => {
    mountedRef.current = true;
    return () => {
      pendingAnnouncement.current = null;
      mountedRef.current = false;
    };
  }, []);

  // The form sheet can attach its content after the parent mounts.
  const observeSurface = useCallback((node: unknown) => {
    activitySubscription.current?.remove();
    activitySubscription.current = null;
    pendingAnnouncement.current = null;
    if (node === null || Platform.OS !== "ios" || !AppState.isAvailable) return;
    activitySubscription.current = AppState.addEventListener("change", (state) => {
      if (state !== "active") pendingAnnouncement.current = null;
    });
  }, []);

  // The tag comes from the mounted Fabric view, never from a guess. A view
  // that unmounts or reports anything but a positive int32 disables Scan.
  const readAnchorTag = useCallback((node: unknown) => {
    const tag = node === null ? null : findNodeHandle(node as never);
    setAnchorTag(isPairingAnchorTag(tag) ? tag : null);
  }, []);

  const scan = async () => {
    if (!mountedRef.current || busyRef.current || anchorTag === null) return;
    busyRef.current = true;
    const attempt =
      activitySubscription.current !== null && AppState.currentState === "active" ? Symbol() : null;
    pendingAnnouncement.current = attempt;
    const showError = (text: string, announce = true) =>
      setError({ text, attempt: announce ? attempt : null });
    // Captured once: a tag that is lost mid-flight must not be reused.
    const anchorTagForCall = anchorTag;
    setScanning(true);
    setError(null);
    try {
      const cameraPermission = gt`Allow camera access in Settings, then reopen the scanner.`;
      const result = await scanPairingMutation({
        anchorTag: anchorTagForCall,
        mountToken,
        copy: {
          screenTitle: gt`Pair a Mac`,
          cancel: gt`Cancel`,
          cameraPermission,
          deniedTitle: cameraPermission,
          deniedBody: gt`You can cancel and try again later.`,
          openSettings: gt`Open Settings`,
          done: gt`Done`,
          compareCaption: gt`Pair only if both screens show the same six digits. Accept here and on your Mac.`,
          codesMatch: gt`Codes Match`,
          dontMatch: gt`Don't Match`,
          succeededBody: gt`This Mac is saved. You can close this screen.`,
          failedBody: gt`Pairing didn't finish. Try again, or cancel.`,
        },
      });
      // A completion that arrives after this sheet unmounted must not close
      // a newer sheet that the parent may have opened.
      if (!mountedRef.current) return;
      if (AsyncResult.isSuccess(result)) {
        // Native has saved the Mac even when adding the environment failed.
        props.onSaved();
        if (result.value._tag === "registered") {
          props.onClose();
        } else if (result.value._tag === "not-added") {
          showError(
            m(
              msg`Your Mac is saved on this device but wasn't added. Ask your Mac for a new code and scan again.`,
            ),
          );
        } else if (result.value._tag === "skipped") {
          showError(
            m(
              msg`Your Mac is saved, but this connection is managed by the platform and wasn't added here.`,
            ),
          );
        } else {
          showError(
            m(
              msg`Your Mac is saved and listed here, but setup didn't finish. Check Connections, then ask your Mac for a new code and scan again.`,
            ),
          );
        }
        return;
      }
      // An interrupt settles nothing: the native screen may still be up.
      if (Cause.hasInterruptsOnly(result.cause)) return;
      const cause = Cause.squash(result.cause);
      if (isAppShareError(cause)) {
        const text = appSharePairingErrorText(cause.code);
        // Only presentation failures are distinct from a failure already reported by the scanner.
        if (text !== null) {
          showError(
            text,
            cause.code === "anchor-required" ||
              cause.code === "anchor-unavailable" ||
              cause.code === "not-presentable" ||
              cause.code === "pairing-unavailable" ||
              cause.code === "camera-unconfigured",
          );
        }
        return;
      }
      showError(m(msg("Pairing didn't finish. Try again.")), false);
    } finally {
      busyRef.current = false;
      if (mountedRef.current) setScanning(false);
    }
  };

  return (
    <Sheet
      title={gt`Add Mac`}
      onClose={() => {
        pendingAnnouncement.current = null;
        if (mountedRef.current) props.onClose();
      }}
      closing={closing}
      dismissDisabled={scanning}
    >
      <ConnectionScrollView
        ref={observeSurface}
        nestedScrollEnabled
        className="flex-1 bg-sheet-solid"
        contentContainerClassName="gap-5"
        contentContainerStyle={{ padding: 20 }}
      >
        {!scanAvailable || PairingAnchor === null ? null : (
          <PairingAnchor
            collapsable={false}
            onLayout={() => readAnchorTag(anchorRef.current)}
            pointerEvents="none"
            ref={(node) => {
              anchorRef.current = node;
              readAnchorTag(node);
            }}
            style={{ position: "absolute", width: 1, height: 1 }}
            testID={mountToken}
          />
        )}
        {scanAvailable && (scanning || anchorTag !== null) ? (
          <View collapsable={false} className="gap-2">
            <Text className="text-sm text-foreground-muted">
              {Platform.OS === "ios" ? (
                <T>
                  Both devices must already be signed in to AppShare Network. This app can’t sign
                  you in. On your Mac, choose Settings → AppShare Network → Pair Device…
                </T>
              ) : (
                <T>
                  Sign in to AppShare Network on both devices if needed. On your Mac, choose
                  Settings → AppShare Network → Pair Device…
                </T>
              )}
            </Text>
            <Button
              disabled={scanning || closing}
              fullWidth
              icon="qrcode.viewfinder"
              label={scanning ? gt`Opening scanner` : gt`Scan your Mac's code`}
              loading={scanning}
              onPress={() => {
                void scan();
              }}
              scaleOnPress
              tone="primary"
            />
            <Text className="text-sm text-foreground-muted">
              <T>
                Scan the AppShare Network QR code and allow camera access when prompted. Local Wi-Fi
                QR codes and typed codes won’t work here.
              </T>
            </Text>
          </View>
        ) : (
          <Text className="text-sm text-foreground-muted">
            {scanAvailable ? (
              <T>The scanner isn't ready. Close this sheet and try again.</T>
            ) : (
              <PairingUnavailable />
            )}
          </Text>
        )}
        {error === null ? null : <PairingError error={error} pending={pendingAnnouncement} />}
        {Platform.OS === "android" ? (
          <Button
            fullWidth
            label={gt`Close`}
            disabled={scanning || closing}
            onPress={() => {
              if (!mountedRef.current || busyRef.current) return;
              busyRef.current = true;
              setClosing(true);
            }}
          />
        ) : null}
      </ConnectionScrollView>
    </Sheet>
  );
}
