/**
 * Shows approval prompts one at a time: an Android alert replaces the one on screen, which
 * would drop an unanswered request. A prompt answered with "retry" goes back to the front;
 * "later" puts it back without showing anything until the next offer.
 *
 * Ported verbatim from T3 Code (MIT), `apps/mobile/src/features/connection/connectDeviceApproval.ts`
 * at 7baf3b25d018ec8a719c81a55898346d978486e3:49-96. It stays dependency-free so the
 * pairing sheet can own one native presentation at a time.
 */
export function createApprovalPromptQueue<P extends { readonly pairingLinkId: string }>(
  present: (prompt: P, answer: (outcome: "done" | "retry" | "later") => void) => void,
) {
  const known = new Set<string>();
  const waiting: P[] = [];
  let showing: { readonly prompt: P; dropped: boolean } | null = null;
  const next = () => {
    if (showing) return;
    const prompt = waiting.shift();
    if (prompt === undefined) return;
    const current = { prompt, dropped: false };
    showing = current;
    let answered = false;
    present(prompt, (outcome) => {
      if (answered) return;
      answered = true;
      showing = null;
      // A dropped prompt is forgotten, so its host can offer it again when it comes back.
      if (outcome !== "done" && !current.dropped) waiting.unshift(prompt);
      if (outcome !== "later") next();
    });
  };
  return {
    known: known as ReadonlySet<string>,
    /** Forgets waiting prompts that match, such as a host that went away. */
    drop(matches: (prompt: P) => boolean) {
      if (showing && matches(showing.prompt)) {
        showing.dropped = true;
        known.delete(showing.prompt.pairingLinkId);
      }
      for (let index = waiting.length - 1; index >= 0; index--) {
        const prompt = waiting[index]!;
        if (!matches(prompt)) continue;
        waiting.splice(index, 1);
        known.delete(prompt.pairingLinkId);
      }
    },
    offer(prompts: ReadonlyArray<P>) {
      // Also re-shows a prompt deferred because another dialog took the screen.
      for (const prompt of prompts) {
        if (known.has(prompt.pairingLinkId)) continue;
        known.add(prompt.pairingLinkId);
        waiting.push(prompt);
      }
      next();
    },
  };
}
