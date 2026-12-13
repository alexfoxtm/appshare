import { describe, expect, it } from "vite-plus/test";

import { createApprovalPromptQueue } from "./approvalPromptQueue";

describe("createApprovalPromptQueue", () => {
  it("shows one prompt at a time and offers a failed one again before the rest", () => {
    const shown: string[] = [];
    const answers: Array<(outcome: "done" | "retry" | "later") => void> = [];
    const queue = createApprovalPromptQueue<{ pairingLinkId: string }>((prompt, answer) => {
      shown.push(prompt.pairingLinkId);
      answers.push(answer);
    });

    queue.offer([{ pairingLinkId: "a" }, { pairingLinkId: "b" }]);
    queue.offer([{ pairingLinkId: "a" }]);
    expect(shown).toEqual(["a"]);

    answers.at(-1)!("retry");
    expect(shown).toEqual(["a", "a"]);
    answers.at(-1)!("done");
    expect(shown).toEqual(["a", "a", "b"]);
  });

  it("keeps a dropped prompt's slot occupied until the native attempt answers", () => {
    const shown: string[] = [];
    const answers: Array<(outcome: "done" | "retry" | "later") => void> = [];
    const queue = createApprovalPromptQueue<{ pairingLinkId: string }>((prompt, answer) => {
      shown.push(prompt.pairingLinkId);
      answers.push(answer);
    });

    queue.offer([{ pairingLinkId: "a" }, { pairingLinkId: "b" }]);
    queue.drop((prompt) => prompt.pairingLinkId === "a");
    // Dropping retires the offer, not the screen: b must not replace it in the same slot.
    expect(shown).toEqual(["a"]);
    answers.at(-1)!("done");
    expect(shown).toEqual(["a", "b"]);
    answers.at(-1)!("done");
    // The dropped prompt was forgotten, so a later offer shows it again.
    queue.offer([{ pairingLinkId: "a" }]);
    expect(shown).toEqual(["a", "b", "a"]);
  });
});
