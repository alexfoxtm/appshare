import { AppShareConnection } from "@t3tools/client-runtime/connection";
import { readHostedPairingRequest } from "@t3tools/shared/remote";
import * as Schema from "effect/Schema";
import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";

const MOBILE_PAIRING_URL_PARAM = "pairingUrl";

function isIpLiteral(host: string): boolean {
  try {
    const hostname = new URL(`http://${host}`).hostname.replace(/^\[|\]$/g, "");
    if (hostname.includes(":")) return true;

    const octets = hostname.split(".");
    return (
      octets.length === 4 &&
      octets.every((octet) => /^\d{1,3}$/.test(octet) && Number(octet) <= 255)
    );
  } catch {
    return false;
  }
}

export class PairingQrPayloadEmptyError extends Schema.TaggedError<PairingQrPayloadEmptyError>()(
  "PairingQrPayloadEmptyError",
  {},
) {
  override get message(): string {
    return m(msg("Scanned QR code did not contain a pairing URL."));
  }
}

/**
 * An AppShare offer (or an unreadable wrapper around one) reached a parser.
 * The value is never echoed: the message is fixed and points at the native scan.
 */
export class PairingOfferRefusedError extends Schema.TaggedError<PairingOfferRefusedError>()(
  "PairingOfferRefusedError",
  {},
) {
  override get message(): string {
    return m(msg("Use Scan in AppShare to pair with your Mac."));
  }
}

export function buildPairingUrl(host: string, code: string): string {
  const h = host.trim();
  const c = code.trim();
  if (!h) return "";
  if (!c) return h;

  try {
    const url = new URL(h.includes("://") ? h : `${isIpLiteral(h) ? "http" : "https"}://${h}`);
    // The code goes to the address shown, so a query cannot name another destination.
    url.search = "";
    url.hash = new URLSearchParams([["token", c]]).toString();
    return url.toString();
  } catch {
    return `${h}#token=${c}`;
  }
}

/**
 * Splits a pairing link into an address and a code. Throws
 * `PairingOfferRefusedError` for an AppShare offer, plain or wrapped, so the
 * one-use secret is never rebuilt into a bearer query or fragment.
 */
export function parsePairingUrl(url: string): { host: string; code: string } {
  const trimmed = url.trim();
  if (!trimmed) return { host: "", code: "" };
  if (isAppShareNetworkPairInput(trimmed)) throw new PairingOfferRefusedError();

  try {
    const parsed = new URL(trimmed);
    const hostedPairingRequest = readHostedPairingRequest(parsed);
    if (hostedPairingRequest) {
      return {
        host: hostedPairingRequest.host.replace(/\/$/, ""),
        code: hostedPairingRequest.token,
      };
    }

    const hashParams = new URLSearchParams(parsed.hash.slice(1));
    const hashToken = hashParams.get("token");
    const queryToken = parsed.searchParams.get("token");
    const code = hashToken || queryToken || "";

    parsed.hash = "";
    parsed.search = "";
    parsed.pathname = "/";
    return { host: parsed.toString().replace(/\/$/, ""), code };
  } catch (error) {
    if (Schema.is(PairingOfferRefusedError)(error)) throw error;
    return { host: trimmed, code: "" };
  }
}

/** Unwraps `appshare://pair?pairingUrl=…` links (bounded) to the payload they carry. */
export function unwrapPairingInput(value: string): string {
  return AppShareConnection.unwrapPairingAppLink(value);
}

/**
 * An AppShare QR offer, pasted or deep-linked, wrapped or not, including a
 * wrapper that cannot be resolved inside the bound. It carries the one-use
 * pairing secret, so the UI refuses it and points at the native scan: it is
 * never forwarded, saved, logged or turned into an operation key.
 */
export function isAppShareNetworkPairInput(value: string): boolean {
  return AppShareConnection.isRefusedPairingInput(value);
}

/** The value a controlled pairing field may keep, or null when it must be refused. */
export function pairingFieldValue(next: string): string | null {
  return isAppShareNetworkPairInput(next) ? null : next;
}

export type PairingAssembly =
  | { readonly _tag: "empty" }
  | { readonly _tag: "refused" }
  | { readonly _tag: "url"; readonly url: string };

/**
 * Builds the pairing URL from the two fields. Refuses before assembly when
 * either field carries an offer, and again after, so a secret is never put into
 * a bearer query or fragment.
 */
export function assemblePairingUrl(address: string, code: string): PairingAssembly {
  const entered = address.trim();
  if (entered.length === 0) return { _tag: "empty" };
  const typedCode = code.trim();
  if (pairingFieldValue(entered) === null || pairingFieldValue(typedCode) === null) {
    return { _tag: "refused" };
  }
  const unwrapped = unwrapPairingInput(entered);
  let parsed: { host: string; code: string };
  try {
    parsed = parsePairingUrl(unwrapped);
  } catch (error) {
    if (Schema.is(PairingOfferRefusedError)(error)) return { _tag: "refused" };
    throw error;
  }
  const chosen = typedCode.length > 0 ? typedCode : parsed.code;
  if (pairingFieldValue(chosen) === null) return { _tag: "refused" };
  const url = buildPairingUrl(parsed.host, chosen);
  return url.length === 0 || isAppShareNetworkPairInput(url)
    ? { _tag: "refused" }
    : { _tag: "url", url };
}

/**
 * Fixed user-safe text for a native pairing failure. `null` means the person
 * cancelled, so nothing is shown. Unknown codes get the generic line.
 */
export function appSharePairingErrorText(code: string): string | null {
  switch (code) {
    case "cancelled":
      return null;
    case "pairing-unavailable":
      return m(msg("Pairing isn't available in this build."));
    case "camera-unconfigured":
      return m(msg("The camera isn't configured for scanning."));
    case "denied":
      return m(msg("Camera access was denied. Allow it in Settings, or pair from your Mac."));
    case "timeout":
      return m(msg("Pairing timed out. Try again."));
    case "wrong-mac":
      return m(msg("That code belongs to a different Mac."));
    case "identity-mismatch":
      return m(msg("The Mac's identity didn't match. Try again."));
    case "not-paired":
      return m(msg("The Mac isn't reachable. Make sure it shows the pairing screen."));
    case "proof-rejected":
      return m(msg("The Mac couldn't verify this device. Try again."));
    case "invalid-request":
      return m(msg("The pairing request was invalid. Try again."));
    case "identity-unavailable":
      return m(msg("This device's identity isn't available. Try again."));
    case "bridge-unavailable":
      return m(msg("The AppShare network isn't available in this build."));
    case "busy":
    case "refused-busy":
      return m(msg("Your Mac is busy pairing with another device. Wait a moment and try again."));
    case "refused-declined":
      return m(msg("Your Mac declined the pairing."));
    case "refused":
      return m(msg("Your Mac refused the pairing. Try again."));
    case "refused-expired":
      return m(msg("The code expired. Show a new code on your Mac."));
    case "refused-stopped":
      return m(msg("The pairing screen on your Mac closed. Try again."));
    case "refused-closed":
      return m(msg("The Mac closed the connection. Try again."));
    case "refused-code":
      return m(msg("The Mac rejected the code. Try again."));
    default:
      return m(msg("Pairing didn't finish. Try again."));
  }
}

export function extractPairingUrlFromQrPayload(payload: string): string {
  const trimmed = payload.trim();
  if (!trimmed) {
    throw new PairingQrPayloadEmptyError({});
  }
  if (isAppShareNetworkPairInput(trimmed)) throw new PairingOfferRefusedError();

  try {
    const url = new URL(trimmed);
    if (url.protocol === "appshare:") {
      const pairingUrl = url.searchParams.get(MOBILE_PAIRING_URL_PARAM)?.trim() ?? "";
      if (pairingUrl.length > 0) {
        if (isAppShareNetworkPairInput(pairingUrl)) throw new PairingOfferRefusedError();
        return pairingUrl;
      }
    }
  } catch (error) {
    if (Schema.is(PairingOfferRefusedError)(error)) throw error;
  }

  return trimmed;
}
