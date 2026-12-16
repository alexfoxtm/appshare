import { home } from "../../connection/homePairing";
import type { HomeSelection } from "./savedMacs";

export const readSavedMacs = () => home.listHomeMacs();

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
