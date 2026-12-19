import { describe, expect, test } from "vite-plus/test";

import type { HomeFilesEvent, SendItem, SendStop } from "./sendFilesContract";
import {
  applySendFilesTap,
  clearSendFilesAnnouncement,
  createSendFilesModel,
  failHomeFilesPick,
  receiveHomeFiles,
  receiveHomeFilesPick,
  sendFilesView,
  type SendFilesModel,
} from "./sendFiles";

const OWNER = 7;
const MAC = "Studio";
const NOW = 1_000_000;

function item(overrides: Partial<SendItem> & { id: string }): SendItem {
  return { name: `${overrides.id}.mov`, bytes: 100, state: "ready", sentBytes: 0, ...overrides };
}

function event(overrides: Partial<HomeFilesEvent> = {}): HomeFilesEvent {
  return { owner: OWNER, link: "ready", sending: false, items: [], ...overrides };
}

function view(model: SendFilesModel, nowMs = NOW) {
  return sendFilesView(model, { macName: MAC, nowMs });
}

function receive(model: SendFilesModel, next: HomeFilesEvent, nowMs = NOW) {
  return receiveHomeFiles(model, next, nowMs);
}

describe("send and send remaining ids", () => {
  test("an unconfirmed item is in neither Send nor Send Remaining", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        items: [
          item({ id: "ready" }),
          item({ id: "uncertain", state: "unconfirmed" }),
          item({ id: "done", state: "sent" }),
        ],
      }),
    );
    const shown = view(model);
    expect(shown.sendIds).toEqual(["ready"]);
    expect(shown.sendRemainingIds).toEqual(["ready"]);
  });

  test("a confirmed item never goes again", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "done", state: "sent" }), item({ id: "new" })] }),
    );
    expect(view(model).sendIds).toEqual(["new"]);
    expect(view(model).sendRemainingIds).toEqual(["new"]);
  });

  test("Send Remaining retries a missing answer but not an unreadable file", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        items: [
          item({ id: "silent", state: "failed", reason: "no-answer" }),
          item({ id: "bad", state: "failed", reason: "unreadable" }),
          item({ id: "next" }),
        ],
      }),
    );
    expect(view(model).sendRemainingIds).toEqual(["silent", "next"]);
  });

  test("Send Again passes only the unconfirmed id", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "maybe", state: "unconfirmed" }), item({ id: "ready" })] }),
    );
    expect(applySendFilesTap(model, { kind: "send-again", id: "maybe" }).call).toEqual({
      kind: "send",
      ids: ["maybe"],
    });
    expect(applySendFilesTap(model, { kind: "send-again", id: "ready" }).call).toBeNull();
  });
});

describe("a double tap sends once", () => {
  test("Send", () => {
    const model = receive(createSendFilesModel(OWNER), event({ items: [item({ id: "a" })] }));
    const first = applySendFilesTap(model, { kind: "send" });
    expect(first.call).toEqual({ kind: "send", ids: ["a"] });
    expect(applySendFilesTap(first.model, { kind: "send" }).call).toBeNull();
  });

  test("Send Remaining shares the same lock", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "a" })], stop: "lost" }),
    );
    const first = applySendFilesTap(model, { kind: "send" });
    expect(applySendFilesTap(first.model, { kind: "send-remaining" }).call).toBeNull();
  });

  test("Send Again", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "maybe", state: "unconfirmed" })] }),
    );
    const first = applySendFilesTap(model, { kind: "send-again", id: "maybe" });
    expect(first.call).toEqual({ kind: "send", ids: ["maybe"] });
    expect(applySendFilesTap(first.model, { kind: "send-again", id: "maybe" }).call).toBeNull();
  });

  test("a new event opens the lock again", () => {
    const model = receive(createSendFilesModel(OWNER), event({ items: [item({ id: "a" })] }));
    const first = applySendFilesTap(model, { kind: "send" });
    const after = receive(first.model, event({ items: [item({ id: "a" })] }));
    expect(applySendFilesTap(after, { kind: "send" }).call).toEqual({
      kind: "send",
      ids: ["a"],
    });
  });
});

describe("owner scope", () => {
  test("an event from another owner is ignored", () => {
    const model = createSendFilesModel(OWNER);
    expect(receive(model, event({ owner: OWNER + 1, items: [item({ id: "a" })] }))).toBe(model);
  });

  test("the first event for this owner is taken", () => {
    const model = receive(createSendFilesModel(OWNER), event({ items: [item({ id: "a" })] }));
    expect(view(model).rows.map((row) => row.id)).toEqual(["a"]);
  });
});

describe("a stop keeps the list", () => {
  test("cancelled shows the rows it had", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        items: [item({ id: "a", state: "sent" }), item({ id: "b" })],
        stop: "cancelled",
      }),
    );
    const shown = view(model);
    expect(shown.state).toBe("stopped");
    expect(shown.rows.map((row) => row.id)).toEqual(["a", "b"]);
    expect(shown.sentence).toBe("Stopped. Sent 1 of 2.");
  });

  test("a later close still shows the rows", () => {
    let model = receive(createSendFilesModel(OWNER), event({ items: [item({ id: "a" })] }));
    model = receive(model, event({ items: [item({ id: "a" })], stop: "lost" }));
    model = receive(model, event({ link: "closed", items: [item({ id: "a" })] }));
    const shown = view(model);
    expect(shown.state).toBe("broken-off");
    expect(shown.rows.map((row) => row.id)).toEqual(["a"]);
  });
});

describe("a stop is never shown as its code", () => {
  // Every stop the contract names, plus every reason the Mac can put on the wire.
  const STOPS: SendStop[] = [
    "cancelled",
    "stopped-on-mac",
    "lost",
    "locked",
    "not-allowed",
    "no-room",
    "cant-save",
    "busy",
    "rate-limited",
    "background",
  ];
  const MAC_CODES = [
    "cantSave",
    "noRoom",
    "invalid",
    "hashMismatch",
    "cancelled",
    "busy",
    "timeout",
    "storage",
    "locked",
    "background",
    "unconsented",
    "declined",
    "failed",
    "disconnected",
    "rateLimited",
  ];
  // Spellings that are never a word in a sentence: a raw code shows like this.
  const CODE_TOKENS = [
    "cantSave",
    "noRoom",
    "hashMismatch",
    "rateLimited",
    "no-room",
    "cant-save",
    "stopped-on-mac",
    "not-allowed",
  ];

  test("each named stop has its own sentence", () => {
    for (const stop of STOPS) {
      const sentence = view(receive(createSendFilesModel(OWNER), event({ stop }))).sentence;
      expect(sentence, stop).toBeTruthy();
      expect(sentence, stop).not.toBe("The transfer stopped.");
      for (const code of MAC_CODES) expect(sentence, `${stop} showed ${code}`).not.toBe(code);
      for (const code of CODE_TOKENS) {
        expect(sentence, `${stop} showed ${code}`).not.toContain(code);
      }
    }
  });

  test("an unknown stop gets the plain fallback, not its code", () => {
    const shown = view(
      receive(createSendFilesModel(OWNER), event({ stop: "noRoom" as unknown as SendStop })),
    );
    expect(shown.state).toBe("stopped");
    expect(shown.sentence).toBe("The transfer stopped.");
    expect(shown.sentence).not.toContain("noRoom");
  });

  test("a stop named after an Object member is unknown too", () => {
    for (const stop of ["toString", "constructor", "hasOwnProperty", "__proto__"]) {
      const shown = view(
        receive(createSendFilesModel(OWNER), event({ stop: stop as unknown as SendStop })),
      );
      expect(shown.state, stop).toBe("stopped");
      expect(shown.sentence, stop).toBe("The transfer stopped.");
    }
  });
});

describe("time left", () => {
  test("is hidden before 5 s and shown from acknowledged bytes after it", () => {
    let model = receive(
      createSendFilesModel(OWNER),
      event({
        sending: true,
        items: [item({ id: "a", bytes: 1_000, state: "sending", sentBytes: 200 })],
      }),
      NOW,
    );
    expect(view(model, NOW + 4_999).timeLeft).toBeNull();
    model = receive(
      model,
      event({
        sending: true,
        items: [item({ id: "a", bytes: 1_000, state: "sending", sentBytes: 400 })],
      }),
      NOW + 6_000,
    );
    expect(view(model, NOW + 6_000).timeLeft).toBe("About 1 min left");
  });

  test("a new file starts the measure again", () => {
    let model = receive(
      createSendFilesModel(OWNER),
      event({
        sending: true,
        items: [item({ id: "a", bytes: 1_000, state: "sending", sentBytes: 500 })],
      }),
      NOW,
    );
    model = receive(
      model,
      event({
        sending: true,
        items: [
          item({ id: "a", state: "sent" }),
          item({ id: "b", bytes: 1_000, state: "sending", sentBytes: 500 }),
        ],
      }),
      NOW + 10_000,
    );
    expect(view(model, NOW + 10_000).timeLeft).toBeNull();
  });

  test("no size means no time left", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        sending: true,
        items: [item({ id: "a", bytes: null, state: "sending", sentBytes: 500 })],
      }),
      NOW,
    );
    expect(view(model, NOW + 10_000).timeLeft).toBeNull();
  });
});

describe("announcements as data", () => {
  test("start", () => {
    let model = receive(createSendFilesModel(OWNER), event({ items: [item({ id: "a" })] }));
    model = receive(model, event({ sending: true, items: [item({ id: "a", state: "sending" })] }));
    expect(model.announcement).toEqual({ kind: "start", count: 1 });
    expect(view(model).announcement).toBe("Sending 1 item to Studio.");
    expect(view(model).announcement).not.toContain("%");
  });

  test("a failed item", () => {
    let model = receive(
      createSendFilesModel(OWNER),
      event({ sending: true, items: [item({ id: "a", state: "sending" })] }),
    );
    model = clearSendFilesAnnouncement(model);
    model = receive(
      model,
      event({ items: [item({ id: "a", state: "failed", reason: "unreadable" })] }),
    );
    expect(model.announcement).toEqual({ kind: "failed", name: "a.mov" });
    expect(view(model).announcement).toBe("a.mov can't be sent.");
  });

  test("the end", () => {
    let model = receive(
      createSendFilesModel(OWNER),
      event({ sending: true, items: [item({ id: "a", state: "sending" })] }),
    );
    model = clearSendFilesAnnouncement(model);
    model = receive(model, event({ items: [item({ id: "a", state: "sent" })] }));
    expect(model.announcement).toEqual({ kind: "end", sent: 1, total: 1 });
    expect(view(model).announcement).toBe("Sent 1 of 1 to Studio.");
  });

  test("a refusal", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "a" })], stop: "no-room" }),
    );
    expect(model.announcement).toEqual({ kind: "refusal", stop: "no-room" });
    expect(view(model).announcement).toBe("Not enough free space on Studio.");
  });

  test("a rate-limited Mac says to wait and try again", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "a" })], stop: "rate-limited" }),
    );
    const shown = view(model);
    expect(model.announcement).toEqual({ kind: "refusal", stop: "rate-limited" });
    expect(shown.sentence).toBe(
      "Studio is receiving files too quickly. Wait a moment, then try again.",
    );
    expect(shown.announcement).toBe(shown.sentence);
  });

  test("clearing removes it", () => {
    const model = receive(createSendFilesModel(OWNER), event({ stop: "no-room" }));
    expect(clearSendFilesAnnouncement(model).announcement).toBeNull();
  });
});

describe("what the screen shows", () => {
  test("connecting before the first event", () => {
    const shown = view(createSendFilesModel(OWNER));
    expect(shown.state).toBe("connecting");
    expect(shown.sentence).toBe("Connecting to Studio…");
    expect(shown.buttons).toEqual(["cancel"]);
  });

  test("each link state has its words", () => {
    const link = (value: HomeFilesEvent["link"]) =>
      view(receive(createSendFilesModel(OWNER), event({ link: value }))).state;
    expect(link("not-allowed")).toBe("not-allowed");
    expect(link("locked")).toBe("locked");
    expect(link("unreachable")).toBe("unreachable");
    expect(link("outdated")).toBe("outdated");
    expect(link("blocked-by-mirror")).toBe("blocked-by-mirror");
    expect(link("blocked-by-terminal")).toBe("blocked-by-terminal");
    expect(link("closed")).toBe("closed");
  });

  test("not-allowed sends nobody to a Mac setting that no longer exists", () => {
    const shown = view(receive(createSendFilesModel(OWNER), event({ link: "not-allowed" })));
    expect(shown.state).toBe("not-allowed");
    expect(shown.sentence).toBe(
      "Studio isn't accepting files from this device. Update AppShare on Studio, or pair it again.",
    );
    expect(shown.sentence).not.toContain("Settings → Devices");
    expect(shown.sentence).not.toContain("Allow sending files");
    expect(shown.detail).toBeNull();
    expect(shown.buttons).toEqual([]);
  });

  test("ready shows the Mac's folder and both pickers", () => {
    const shown = view(
      receive(createSendFilesModel(OWNER), event({ folder: "Downloads/AppShare" })),
    );
    expect(shown.state).toBe("ready");
    expect(shown.sentence).toBe("Files go to Downloads/AppShare on Studio.");
    expect(shown.buttons).toEqual(["choose-photos", "choose-files"]);
  });

  test("picked shows the total and mobile data", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        items: [item({ id: "a", bytes: 500_000 }), item({ id: "b", bytes: 500_000 })],
      }),
    );
    const shown = sendFilesView(model, { macName: MAC, nowMs: NOW, mobileData: true });
    expect(shown.state).toBe("picked");
    expect(shown.total).toBe("2 items · 1 MB");
    expect(shown.detail).toBe("You're on mobile data.");
    expect(shown.buttons).toEqual(["send", "add-more"]);
  });

  test.each<[number, string]>([
    [999_499, "999 KB"],
    [999_500, "1 MB"],
    [999_600, "1 MB"],
    [0, "0 KB"],
    [9_950_000, "10 MB"],
    [999_400_000, "999 MB"],
    [999_500_000, "1 GB"],
    [999_999_999, "1 GB"],
    [1_000_000_000, "1 GB"],
    [1_500_000_000, "1.5 GB"],
    [4_000_000_000, "4 GB"],
    [12_400_000_000, "12 GB"],
  ])("a total of %i bytes reads %s", (bytes, label) => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "a", bytes })] }),
    );
    expect(view(model).total).toBe(`1 item · ${label}`);
  });

  test("a total of known sizes that sums to zero reads 0 KB", () => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({ items: [item({ id: "a", bytes: 0 }), item({ id: "b", bytes: 0 })] }),
    );
    expect(view(model).total).toBe("2 items · 0 KB");
  });

  test("one file that can't go never hides Send for the rest", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({
          items: [
            item({ id: "big", state: "failed", reason: "too-large" }),
            item({ id: "a" }),
            item({ id: "b", state: "preparing" }),
          ],
        }),
      ),
    );
    expect(shown.buttons).toEqual(["send", "add-more"]);
    expect(shown.sendIds).toEqual(["a"]);
  });

  test("a refused file can be tried again, an unreadable one can't", () => {
    const buttons = (reason: "refused" | "unreadable") =>
      view(
        receive(
          createSendFilesModel(OWNER),
          event({
            items: [item({ id: "a", state: "sent" }), item({ id: "b", state: "failed", reason })],
          }),
        ),
      ).buttons;
    expect(buttons("refused")).toEqual(["send-remaining", "done"]);
    expect(buttons("unreadable")).toEqual(["done"]);
  });

  test("sending names the file and its percent", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({
          sending: true,
          items: [item({ id: "a", bytes: 100, state: "sending", sentBytes: 50 })],
        }),
      ),
    );
    expect(shown.state).toBe("sending");
    expect(shown.sentence).toBe("Sending 1 of 1 · a.mov · 50%");
    expect(shown.detail).toBe("Keep AppShare open.");
    expect(shown.buttons).toEqual(["stop"]);
  });

  test.each<[number, number | null, string]>([
    [0, 1_000, "Sending 1 of 1 · a.mov · 0%"],
    [500, -1, "Sending 1 of 1 · a.mov"],
    [995, 1_000, "Sending 1 of 1 · a.mov · 99%"],
    [999_999, 1_000_000, "Sending 1 of 1 · a.mov · 99%"],
    [1_000, 1_000, "Sending 1 of 1 · a.mov · 100%"],
    [1_500, 1_000, "Sending 1 of 1 · a.mov · 100%"],
    [-100, 1_000, "Sending 1 of 1 · a.mov · 0%"],
    [500, 0, "Sending 1 of 1 · a.mov"],
    [500, null, "Sending 1 of 1 · a.mov"],
  ])("sending %i of %s bytes reads %s", (sentBytes, bytes, sentence) => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({
          sending: true,
          items: [item({ id: "a", bytes, state: "sending", sentBytes })],
        }),
      ),
    );
    expect(shown.sentence).toBe(sentence);
  });

  test("done shows the receipt folder", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({ folder: "Downloads/AppShare", items: [item({ id: "a", state: "sent" })] }),
      ),
    );
    expect(shown.state).toBe("done");
    expect(shown.sentence).toBe("Sent 1 item to Studio.");
    expect(shown.detail).toBe("Saved in Downloads/AppShare.");
  });

  test("a lock after the last receipt still shows Done", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({
          link: "locked",
          stop: "locked",
          items: [item({ id: "a", state: "sent" })],
        }),
      ),
    );
    expect(shown.state).toBe("done");
    expect(shown.buttons).toEqual(["done", "send-more"]);
  });

  test("a blocked screen can try again in place", () => {
    const blocked = (value: "blocked-by-mirror" | "blocked-by-terminal") =>
      view(receive(createSendFilesModel(OWNER), event({ link: value }))).buttons;
    expect(blocked("blocked-by-mirror")).toEqual(["try-again"]);
    expect(blocked("blocked-by-terminal")).toEqual(["try-again"]);
  });

  test("a Stop that closed the link still says Stopped", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({ link: "closed", stop: "cancelled", items: [item({ id: "a" })] }),
      ),
    );
    expect(shown.state).toBe("stopped");
    expect(shown.sentence).toBe("Stopped. Sent 0 of 1.");
  });

  test("a renamed file says its new name", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({ items: [item({ id: "a", state: "sent", savedName: "a (2).mov" })] }),
      ),
    );
    expect(shown.rows[0]?.sentence).toBe("Saved as a (2).mov.");
  });

  test("a failed row shows its own reason", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({
          items: [
            item({ id: "unreadable", state: "failed", reason: "unreadable" }),
            item({ id: "changed", state: "failed", reason: "changed" }),
            item({ id: "too-large", state: "failed", reason: "too-large" }),
            item({ id: "refused", state: "failed", reason: "refused" }),
            item({ id: "no-answer", state: "failed", reason: "no-answer" }),
            item({ id: "unknown", state: "failed" }),
          ],
        }),
      ),
    );
    expect(shown.rows.map((row) => row.sentence)).toEqual([
      "unreadable.mov can't be read.",
      "changed.mov changed while sending.",
      "too-large.mov is too large.",
      "Studio refused refused.mov.",
      "Studio didn't answer for no-answer.mov.",
      "unknown.mov couldn't be sent.",
    ]);
  });

  test("an unconfirmed row carries the warning and Send Again", () => {
    const shown = view(
      receive(
        createSendFilesModel(OWNER),
        event({ items: [item({ id: "a", state: "unconfirmed" })] }),
      ),
    );
    expect(shown.state).toBe("broken-off");
    expect(shown.rows[0]?.sentence).toBe(
      "Check Studio for a.mov. Sending again may save a second copy.",
    );
    expect(shown.rows[0]?.canSendAgain).toBe(true);
    expect(shown.sendAgainIds).toEqual(["a"]);
  });
});

describe("a pick's shortfall is said once", () => {
  function picked(count: number): SendFilesModel {
    return receive(
      createSendFilesModel(OWNER),
      event({ items: Array.from({ length: count }, (_, index) => item({ id: String(index) })) }),
    );
  }

  test("refused items get one line", () => {
    const model = receiveHomeFilesPick(picked(1), { added: 0, refused: 3 });
    expect(view(model).notice).toEqual({
      text: "3 items couldn't be added",
      tone: "warning",
    });
  });

  test("one refused item is singular", () => {
    const model = receiveHomeFilesPick(picked(1), { added: 1, refused: 1 });
    expect(view(model).notice?.text).toBe("1 item couldn't be added");
  });

  test("a clean pick clears an older line", () => {
    const refused = receiveHomeFilesPick(picked(1), { added: 0, refused: 2 });
    const clean = receiveHomeFilesPick(refused, { added: 2, refused: 0 });
    expect(view(clean).notice).toBeNull();
  });

  test("a picker that never opened is an error, not a warning", () => {
    expect(view(failHomeFilesPick(picked(1))).notice).toEqual({
      text: "Couldn't open the picker.",
      tone: "error",
    });
  });

  test("at the cap Add More is disabled and the cap is the reason", () => {
    const shown = view(picked(50));
    expect(shown.state).toBe("picked");
    expect(shown.buttons).toEqual(["send", "add-more"]);
    expect(shown.pickDisabled).toBe(true);
    expect(shown.notice).toEqual({ text: "Up to 50 files per send", tone: "warning" });
  });

  test("below the cap a pick stays open", () => {
    const shown = view(picked(49));
    expect(shown.pickDisabled).toBe(false);
    expect(shown.notice).toBeNull();
  });

  test("a pick tap at the cap does nothing", () => {
    expect(applySendFilesTap(picked(50), { kind: "pick", source: "files" }).call).toBeNull();
    expect(applySendFilesTap(picked(49), { kind: "pick", source: "files" }).call).toEqual({
      kind: "pick",
      source: "files",
    });
  });

  test("a sent row takes no room", () => {
    const items = Array.from({ length: 50 }, (_, index) =>
      item({ id: String(index), state: index === 49 ? "ready" : "sent" }),
    );
    const shown = view(receive(createSendFilesModel(OWNER), event({ items })));
    expect(shown.state).toBe("picked");
    expect(shown.pickDisabled).toBe(false);
    expect(shown.notice).toBeNull();
    expect(
      applySendFilesTap(receive(createSendFilesModel(OWNER), event({ items })), {
        kind: "pick",
        source: "files",
      }).call,
    ).toEqual({ kind: "pick", source: "files" });
  });

  test("a full batch of sent rows leaves Send More open", () => {
    const items = Array.from({ length: 50 }, (_, index) =>
      item({ id: String(index), state: "sent" as const }),
    );
    const shown = view(receive(createSendFilesModel(OWNER), event({ items })));
    expect(shown.state).toBe("done");
    expect(shown.buttons).toEqual(["done", "send-more"]);
    expect(shown.pickDisabled).toBe(false);
    expect(shown.notice).toBeNull();
  });

  test("the cap line waits for a pick entry, not every full list", () => {
    const shown = view(
      receive(
        picked(50),
        event({
          sending: true,
          items: Array.from({ length: 50 }, (_, index) =>
            item({ id: String(index), state: "sending" as const }),
          ),
        }),
      ),
    );
    expect(shown.state).toBe("sending");
    expect(shown.notice).toBeNull();
  });

  test.each([
    {
      label: "a mixed pick keeps the accepted rows",
      items: [item({ id: "a" }), item({ id: "b" })],
      outcome: { added: 2, refused: 3 },
      notice: { text: "3 items couldn't be added", tone: "warning" },
      state: "picked",
    },
    {
      label: "zero accepted leaves the list empty",
      items: [],
      outcome: { added: 0, refused: 3 },
      notice: { text: "3 items couldn't be added", tone: "warning" },
      state: "ready",
    },
    {
      label: "duplicate file names stay separate rows",
      items: [item({ id: "a", name: "same.jpg" }), item({ id: "b", name: "same.jpg" })],
      outcome: { added: 2, refused: 1 },
      notice: { text: "1 item couldn't be added", tone: "warning" },
      state: "picked",
    },
  ])("$label", ({ items, outcome, notice, state }) => {
    const model = receiveHomeFilesPick(
      receive(createSendFilesModel(OWNER), event({ items })),
      outcome,
    );
    const shown = view(model);
    expect(shown.rows.map((row) => [row.id, row.name])).toEqual(
      items.map((row) => [row.id, row.name]),
    );
    expect(shown.state).toBe(state);
    expect(shown.notice).toEqual(notice);
  });

  test.each([
    ["a trimmed pick", receiveHomeFilesPick(picked(50), { added: 50, refused: 10 })],
    ["a failed picker", failHomeFilesPick(picked(50))],
  ])("at the cap the cap line wins over %s", (_label, model) => {
    const shown = view(model);
    expect(shown.pickDisabled).toBe(true);
    expect(shown.rows).toHaveLength(50);
    expect(shown.notice).toEqual({ text: "Up to 50 files per send", tone: "warning" });
  });

  test.each([
    {
      label: "a later picker failure replaces a refusal",
      start: receiveHomeFilesPick(picked(1), { added: 0, refused: 2 }),
      next: (model: SendFilesModel) => failHomeFilesPick(model),
      notice: { text: "Couldn't open the picker.", tone: "error" },
    },
    {
      label: "a later refusal replaces a picker failure",
      start: failHomeFilesPick(picked(1)),
      next: (model: SendFilesModel) => receiveHomeFilesPick(model, { added: 1, refused: 2 }),
      notice: { text: "2 items couldn't be added", tone: "warning" },
    },
    {
      label: "a clean pick clears a picker failure",
      start: failHomeFilesPick(picked(1)),
      next: (model: SendFilesModel) => receiveHomeFilesPick(model, { added: 1, refused: 0 }),
      notice: null,
    },
  ])("$label", ({ start, next, notice }) => {
    expect(view(next(start)).notice).toEqual(notice);
  });

  const RAW_NOTICE_CODES = [
    "refused",
    "failed",
    "notOffered",
    "busy",
    "maxFiles",
    "noRoom",
    "no-room",
    "cant-save",
    "unavailable",
  ];
  test.each([
    ["the cap line", picked(50)],
    ["a picker failure", failHomeFilesPick(picked(1))],
    ["one refused item", receiveHomeFilesPick(picked(1), { added: 0, refused: 1 })],
    ["several refused items", receiveHomeFilesPick(picked(1), { added: 0, refused: 3 })],
  ])("%s shows no raw code", (_label, model) => {
    const notice = view(model).notice;
    expect(notice?.text).toBeTruthy();
    for (const code of RAW_NOTICE_CODES) {
      expect(notice?.text, code).not.toContain(code);
    }
  });

  test.each([
    {
      label: "49 held plus one sent stays under the cap",
      states: [...Array.from({ length: 49 }, () => "ready" as const), "sent" as const],
      disabled: false,
      notice: null,
    },
    {
      label: "50 held plus one sent is at the cap",
      states: [...Array.from({ length: 50 }, () => "ready" as const), "sent" as const],
      disabled: true,
      notice: { text: "Up to 50 files per send", tone: "warning" },
    },
    {
      label: "a failed row still takes a slot",
      states: [...Array.from({ length: 49 }, () => "ready" as const), "failed" as const],
      disabled: true,
      notice: { text: "Up to 50 files per send", tone: "warning" },
    },
  ])("$label", ({ states, disabled, notice }) => {
    const model = receive(
      createSendFilesModel(OWNER),
      event({
        items: states.map((state, index) => item({ id: String(index), state })),
      }),
    );
    const shown = view(model);
    expect(shown.pickDisabled).toBe(disabled);
    expect(shown.notice).toEqual(notice);
    expect(applySendFilesTap(model, { kind: "pick", source: "files" }).call).toEqual(
      disabled ? null : { kind: "pick", source: "files" },
    );
  });
});
