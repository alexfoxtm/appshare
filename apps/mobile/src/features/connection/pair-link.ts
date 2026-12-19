import { msg } from "gt-react-native";
import { readPairingAppLink } from "@t3tools/shared/remote";

import { m } from "../../i18n/messages";

/**
 * What an incoming app link asks for. Only `appshare…://pair` links belong
 * here: every other link is left to the app's other entry points, and a pair
 * link that cannot be read is reported instead of disappearing.
 */
export type PairLinkRequest =
  | { readonly kind: "ignore" }
  | { readonly kind: "invalid"; readonly message: string }
  | { readonly kind: "pair"; readonly pairingUrl: string; readonly host: string };

const appLinkProtocol = /^appshare(?:-[a-z]+)?:$/;

export function pairLinkRequest(value: string): PairLinkRequest {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return { kind: "ignore" };
  }
  if (!appLinkProtocol.test(url.protocol) || url.host.toLowerCase() !== "pair") {
    return { kind: "ignore" };
  }
  if (url.pathname !== "" && url.pathname !== "/") {
    return {
      kind: "invalid",
      message: m(msg("That link isn't an AppShare pairing link. Ask for a new one.")),
    };
  }
  const pairingUrl = readPairingAppLink(value);
  if (pairingUrl === null) {
    return {
      kind: "invalid",
      message: m(
        msg(
          "The link is missing its pairing address. Ask for a new link, or add the Mac from Add Mac.",
        ),
      ),
    };
  }
  let target: URL;
  try {
    target = new URL(pairingUrl);
  } catch {
    return {
      kind: "invalid",
      message: m(msg("The link's pairing address can't be read. Ask for a new link.")),
    };
  }
  return { kind: "pair", pairingUrl, host: target.host || pairingUrl };
}
