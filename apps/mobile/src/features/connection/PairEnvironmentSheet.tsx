import { errorDisplayMessage } from "@t3tools/client-runtime/errors";
import * as Cause from "effect/Cause";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { useState } from "react";
import { View } from "react-native";

import { AppText as Text, AppTextInput } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { scanPairing } from "../../connection/onboarding";
import { appSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import {
  buildPairingUrl,
  isAppShareNetworkPairInput,
  parsePairingUrl,
  unwrapPairingInput,
} from "./pairing";

/** Pairs this app with an environment from a pairing link, or an address and code. */
export function PairEnvironmentSheet(props: { readonly onClose: () => void }) {
  const gt = useGT();
  const { onConnectPress } = useRemoteConnections();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  const [address, setAddress] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    // A `appshare://pair?pairingUrl=…` link wraps the real URL; parse only after unwrapping,
    // or its query (which holds the target) would be cleared.
    const entered = address.trim();
    // An AppShare QR offer carries the one-use pairing secret. It is never
    // forwarded, saved or logged: the native scan screen owns that exchange.
    if (isAppShareNetworkPairInput(entered)) {
      setError(gt`Use Scan in AppShare to pair with your Mac.`);
      return;
    }
    const unwrapped = unwrapPairingInput(entered);
    const parsed = parsePairingUrl(unwrapped);
    const pairingUrl = buildPairingUrl(parsed.host, code.trim() || parsed.code);
    if (!pairingUrl || busy) return;
    setBusy(true);
    setError(null);
    const outcome = await onConnectPress(pairingUrl);
    setBusy(false);
    setError(outcome.error);
    if (outcome.ok) props.onClose();
  };

  const scan = async () => {
    if (scanning || busy) return;
    setScanning(true);
    setError(null);
    const result = await scanPairingMutation({
      copy: {
        screenTitle: gt`Pair a Mac`,
        cancel: gt`Cancel`,
        done: gt`Done`,
        compareCaption: gt`Pair only if both screens show the same six digits. Accept here and on your Mac.`,
        codesMatch: gt`Codes Match`,
        dontMatch: gt`Don't Match`,
        succeededBody: gt`This Mac is saved. You can close this screen.`,
        failedBody: gt`Pairing didn't finish. Try again, or cancel.`,
      },
    });
    setScanning(false);
    if (AsyncResult.isSuccess(result)) {
      props.onClose();
      return;
    }
    const cause = Cause.squash(result.cause);
    setError(errorDisplayMessage(cause, m) ?? m(msg`Pairing did not finish.`));
  };

  const canSubmit = address.trim().length > 0 && !busy && !scanning;

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose} dismissDisabled={busy || scanning}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        {appSharePairingAvailable ? (
          <View collapsable={false} className="gap-2">
            <Button
              disabled={busy || scanning}
              fullWidth
              icon="qrcode.viewfinder"
              label={scanning ? gt`Opening scanner` : gt`Scan your Mac's code`}
              loading={scanning}
              onPress={() => {
                void scan();
              }}
              tone="primary"
            />
            <Text className="text-sm leading-5 text-foreground-muted">
              <T>
                Pair with the code on your Mac's screen. The code stays in the scanner and never
                enters the app.
              </T>
            </Text>
          </View>
        ) : null}
        <Text className="text-sm leading-5 text-foreground-muted">
          {appSharePairingAvailable ? (
            <T>Or paste a pairing link from the machine you want to reach.</T>
          ) : (
            <T>
              Paste the pairing link from the machine you want to reach, or enter its address and
              the code it shows.
            </T>
          )}
        </Text>
        <View collapsable={false} className="gap-2">
          <Text className="text-sm font-t3-medium text-foreground-muted">
            <T>Address or pairing link</T>
          </Text>
          <AppTextInput
            accessibilityLabel={gt`Address or pairing link`}
            autoCapitalize="none"
            autoCorrect={false}
            keyboardType="url"
            onChangeText={(next) => {
              setAddress(next);
              setError(null);
            }}
            placeholder={gt`machine.example or https://machine.example#token=…`}
            value={address}
          />
        </View>
        <View collapsable={false} className="gap-2">
          <Text className="text-sm font-t3-medium text-foreground-muted">
            <T>Code</T>
          </Text>
          <AppTextInput
            accessibilityLabel={gt`Pairing code`}
            autoCapitalize="characters"
            autoCorrect={false}
            onChangeText={(next) => {
              setCode(next);
              setError(null);
            }}
            placeholder={gt`ABC123`}
            value={code}
          />
        </View>
        {error === null ? null : (
          <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
            {error}
          </Text>
        )}
        <Button
          disabled={!canSubmit}
          fullWidth
          label={busy ? gt`Connecting` : gt`Connect`}
          loading={busy}
          onPress={() => {
            void submit();
          }}
          tone={appSharePairingAvailable ? "secondary" : "primary"}
        />
      </View>
    </Sheet>
  );
}
