import { requireOptionalNativeModule } from "expo";
import { home } from "../../connection/homePairing";
import type { HomeSelection } from "./savedMacs";

export const readSavedMacs = () => home.listHomeMacs();

/** Stable node ID: the same alphabet the engine dials, never a name or address. */
const NODE_ID = /^[A-Za-z0-9_-]{1,128}$/;
const MAX_PEERS = 1024;

type StatusCaller = { readonly call?: (request: string) => Promise<string> };

function nativeStatusCaller(): StatusCaller | null {
  try {
    const native = requireOptionalNativeModule<StatusCaller>("AppShareNetwork");
    return typeof native?.call === "function" ? native : null;
  } catch {
    return null;
  }
}

/**
 * The online peer set from one projected `status` reply. Null means "no
 * claim": a failed or malformed reply, or an engine that is not running.
 * Only stable node IDs with `online: true` survive; a name, address or key
 * can never become presence.
 */
export function parseOnlinePeers(reply: unknown): ReadonlySet<string> | null {
  if (!reply || typeof reply !== "object" || Array.isArray(reply)) return null;
  const value = reply as Record<string, unknown>;
  if (value.ok !== true || value.state !== "running") return null;
  const peers = value.peers;
  if (!Array.isArray(peers) || peers.length > MAX_PEERS) return null;
  const online = new Set<string>();
  for (const peer of peers) {
    if (!peer || typeof peer !== "object" || Array.isArray(peer)) continue;
    const { id, online: present } = peer as Record<string, unknown>;
    if (present === true && typeof id === "string" && NODE_ID.test(id)) online.add(id);
  }
  return online;
}

/**
 * One local `status` read from the embedded engine: it reports the current
 * peer list and never starts, logs in, browses or dials. Null when the native
 * module is absent, the call fails, or the engine is not running.
 */
export async function readSavedMacPeers(): Promise<ReadonlySet<string> | null> {
  const native = nativeStatusCaller();
  if (!native?.call) return null;
  try {
    const raw = await native.call(JSON.stringify({ op: "status" }));
    return typeof raw === "string" ? parseOnlinePeers(JSON.parse(raw)) : null;
  } catch {
    return null;
  }
}

export async function readDisconnectName({ macId, revision }: HomeSelection, owner: string) {
  try {
    const snapshot = await readSavedMacs();
    if (snapshot.status !== "ready") return null;
    const records = snapshot.rows;
    const name = records.find(
      (row) => row.macId === macId && row.revision === revision && row.state === "saved",
    )?.name;
    // Check before trimming so even leading or trailing control characters are rejected.
    if (typeof name !== "string" || name.length > 48 || /[^a-zA-Z ’']/.test(name)) return null;
    const label = name.trim();
    const words = label.split(" ");
    if (
      words.length > 5 ||
      !words.every((word) => /^(?:[A-Z]?[a-z]{1,12}|MacBook|iMac)(?:['’]s)?$/.test(word))
    ) {
      return null;
    }
    if (
      /password|passcode|passwd|passphrase|secret|token|bearer|credential|localhost|https?|ssh|apikey|auth|fingerprint|endpoint|diagnostic|\b[a-f]{6,}\b/i.test(
        label,
      )
    ) {
      return null;
    }
    if (
      /\b(?:id|peer|owner|pin|key|url|host|error|debug|saved mac|code|basic|session|login|pairing|port|address|unknown|failed|offline)\b/i.test(
        label,
      )
    ) {
      return null;
    }
    const lower = label.toLowerCase();
    const contains = (value: unknown) => {
      if (typeof value !== "string") return false;
      const id = value.trim().toLowerCase();
      return id.length > 0 && (id.length < 4 ? lower.split(" ").includes(id) : lower.includes(id));
    };
    if (contains(owner) || records.some((row) => contains(row.macId) || contains(row.revision))) {
      return null;
    }
    return label;
  } catch {
    return null;
  }
}
