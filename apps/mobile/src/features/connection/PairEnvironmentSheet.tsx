import { readPairingAppLink } from "@t3tools/shared/remote";
import { T, useGT } from "gt-react-native";
import { useState } from "react";
import { View } from "react-native";

import { AppText as Text, AppTextInput } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import { buildPairingUrl, parsePairingUrl, readAppSharePairingOffer } from "./pairing";

/** Pairs this app with an environment from a pairing link, or an address and code. */
export function PairEnvironmentSheet(props: { readonly onClose: () => void }) {
  const gt = useGT();
  const { onConnectPress } = useRemoteConnections();
  const [address, setAddress] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    // A `appshare://pair?pairingUrl=…` link wraps the real URL; parse only after unwrapping,
    // or its query (which holds the target) would be cleared.
    const entered = address.trim();
    const unwrapped = readPairingAppLink(entered) ?? entered;
    // An AppShare offer carries node, fingerprint and secret in its query. Pass it
    // through intact instead of rebuilding it from host and code.
    const appShareOffer = readAppSharePairingOffer(unwrapped);
    const pairingUrl =
      appShareOffer ??
      (() => {
        const parsed = parsePairingUrl(unwrapped);
        return buildPairingUrl(parsed.host, code.trim() || parsed.code);
      })();
    if (!pairingUrl || busy) return;
    setBusy(true);
    setError(null);
    const outcome = await onConnectPress(pairingUrl);
    setBusy(false);
    setError(outcome.error);
    if (outcome.ok) props.onClose();
  };

  const canSubmit = address.trim().length > 0 && !busy;

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose} dismissDisabled={busy}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        <Text className="text-sm leading-5 text-foreground-muted">
          <T>
            Paste the pairing link from the machine you want to reach, or enter its address and
            the code it shows.
          </T>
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
          tone="primary"
        />
      </View>
    </Sheet>
  );
}
