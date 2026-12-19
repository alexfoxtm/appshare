import { msg, part, plural } from "gt-react-native";

import { m } from "../../i18n/messages";
import {
  SEND_FILES_MAX_FILES,
  type HomeFilesEvent,
  type SendItem,
  type SendItemState,
  type SendStop,
} from "./sendFilesContract";

const SEND_KEY = "send";
const STOP_KEY = "stop";
const AGAIN_PREFIX = "again:";

export type SendFilesScreenState =
  | "connecting"
  | "ready"
  | "not-allowed"
  | "locked"
  | "unreachable"
  | "outdated"
  | "blocked-by-mirror"
  | "blocked-by-terminal"
  | "closed"
  | "picked"
  | "preparing"
  | "sending"
  | "done"
  | "some-failed"
  | "stopped"
  | "broken-off";

export type SendFilesButton =
  | "choose-photos"
  | "choose-files"
  | "send"
  | "add-more"
  | "cancel"
  | "stop"
  | "send-remaining"
  | "done"
  | "send-more"
  | "try-again";

export type SendFilesTap =
  | { readonly kind: "pick"; readonly source: "photos" | "files" }
  | { readonly kind: "remove"; readonly id: string }
  | { readonly kind: "send" }
  | { readonly kind: "send-remaining" }
  | { readonly kind: "send-again"; readonly id: string }
  | { readonly kind: "stop" };

export type SendFilesCall =
  | { readonly kind: "pick"; readonly source: "photos" | "files" }
  | { readonly kind: "remove"; readonly id: string }
  | { readonly kind: "send"; readonly ids: readonly string[] }
  | { readonly kind: "stop" };

export type SendFilesAnnouncement =
  | { readonly kind: "start"; readonly count: number }
  | { readonly kind: "failed"; readonly name: string }
  | { readonly kind: "end"; readonly sent: number; readonly total: number }
  | { readonly kind: "refusal"; readonly stop: SendStop };

/** What the last pick attempt could not take: items over the cap or failed copies, or a picker that never opened. */
export type SendFilesPickNotice =
  | { readonly kind: "refused"; readonly count: number }
  | { readonly kind: "failed" };

export type SendFilesNotice = {
  readonly text: string;
  readonly tone: "warning" | "error";
};

export type SendFilesRow = {
  readonly id: string;
  readonly name: string;
  readonly state: SendItemState;
  readonly sentence: string | null;
  readonly canRemove: boolean;
  readonly canSendAgain: boolean;
};

export type SendFilesView = {
  readonly state: SendFilesScreenState;
  readonly sentence: string;
  readonly detail: string | null;
  readonly buttons: readonly SendFilesButton[];
  readonly rows: readonly SendFilesRow[];
  readonly total: string | null;
  readonly timeLeft: string | null;
  readonly sendIds: readonly string[];
  readonly sendRemainingIds: readonly string[];
  readonly sendAgainIds: readonly string[];
  readonly announcement: string | null;
  /** One line about what the last pick could not take, or the cap. */
  readonly notice: SendFilesNotice | null;
  /** A picker entry is shown but the run already holds the most files. */
  readonly pickDisabled: boolean;
};

export type SendFilesModel = {
  readonly owner: number;
  readonly event: HomeFilesEvent | null;
  /** When the current file first showed as sending, for the time-left estimate. */
  readonly timing: { readonly id: string; readonly startedAtMs: number } | null;
  readonly announcement: SendFilesAnnouncement | null;
  /** The last pick's shortfall, kept until a newer pick replaces it. */
  readonly pickNotice: SendFilesPickNotice | null;
  /** Actions already tapped since the last event; a second tap sends nothing. */
  readonly pending: ReadonlySet<string>;
};

export type SendFilesContext = {
  readonly macName: string;
  readonly nowMs: number;
  readonly mobileData?: boolean;
};

export function createSendFilesModel(owner: number): SendFilesModel {
  return {
    owner,
    event: null,
    timing: null,
    announcement: null,
    pickNotice: null,
    pending: new Set(),
  };
}

export function receiveHomeFiles(
  model: SendFilesModel,
  event: HomeFilesEvent,
  nowMs: number,
): SendFilesModel {
  if (event.owner !== model.owner) return model;
  const pending = new Set<string>();
  if (event.sending) pending.add(SEND_KEY);
  if (event.stop) pending.add(STOP_KEY);
  return {
    ...model,
    event,
    timing: nextTiming(model.timing, event, nowMs),
    announcement: nextAnnouncement(model.event, event) ?? model.announcement,
    pending,
  };
}

export function clearSendFilesAnnouncement(model: SendFilesModel): SendFilesModel {
  return model.announcement === null ? model : { ...model, announcement: null };
}

/**
 * The picker came back: a shortfall becomes one line the screen keeps until
 * the next pick. Zero refused clears an older line.
 */
export function receiveHomeFilesPick(
  model: SendFilesModel,
  outcome: { readonly added: number; readonly refused: number },
): SendFilesModel {
  if (outcome.refused <= 0) {
    return model.pickNotice === null ? model : { ...model, pickNotice: null };
  }
  return { ...model, pickNotice: { kind: "refused", count: outcome.refused } };
}

/** The picker never opened: the screen says so instead of staying silent. */
export function failHomeFilesPick(model: SendFilesModel): SendFilesModel {
  return model.pickNotice?.kind === "failed" ? model : { ...model, pickNotice: { kind: "failed" } };
}

export function applySendFilesTap(
  model: SendFilesModel,
  tap: SendFilesTap,
): { readonly model: SendFilesModel; readonly call: SendFilesCall | null } {
  const event = model.event;
  switch (tap.kind) {
    case "pick":
      // The cap is native's too: a pick at it would open a picker that can
      // take nothing, or nothing at all.
      if (heldCount(event?.items ?? []) >= SEND_FILES_MAX_FILES) return { model, call: null };
      return { model, call: { kind: "pick", source: tap.source } };
    case "remove": {
      const item = event?.items.find((candidate) => candidate.id === tap.id);
      if (!item || !removable(item.state)) return { model, call: null };
      return { model, call: { kind: "remove", id: tap.id } };
    }
    case "send":
    case "send-remaining": {
      if (!event || model.pending.has(SEND_KEY)) return { model, call: null };
      const ids = tap.kind === "send" ? sendableIds(event) : remainingIds(event);
      if (ids.length === 0) return { model, call: null };
      return { model: lock(model, SEND_KEY), call: { kind: "send", ids } };
    }
    case "send-again": {
      const key = `${AGAIN_PREFIX}${tap.id}`;
      const item = event?.items.find((candidate) => candidate.id === tap.id);
      if (item?.state !== "unconfirmed" || model.pending.has(key)) {
        return { model, call: null };
      }
      return { model: lock(model, key), call: { kind: "send", ids: [tap.id] } };
    }
    case "stop":
      if (!event || model.pending.has(STOP_KEY)) return { model, call: null };
      return { model: lock(model, STOP_KEY), call: { kind: "stop" } };
  }
}

export function sendFilesView(model: SendFilesModel, context: SendFilesContext): SendFilesView {
  const { macName, nowMs } = context;
  const event = model.event;
  const items = event?.items ?? [];
  const state = screenState(event);
  const sending = items.find((item) => item.state === "sending");
  const preparing = items.find((item) => item.state === "preparing");
  const sent = items.filter((item) => item.state === "sent").length;
  const remaining = event ? remainingIds(event) : [];
  const unconfirmed = items.filter((item) => item.state === "unconfirmed");
  const next = items.find((item) => item.state === "ready");

  const copy = sentenceFor(state, {
    event,
    items,
    macName,
    sending,
    preparing,
    sent,
    next,
    mobileData: context.mobileData === true,
  });
  const buttons = buttonsFor(state, remaining.length > 0);
  const atLimit = heldCount(items) >= SEND_FILES_MAX_FILES;
  const pickOffered = buttons.includes("add-more") || buttons.includes("send-more");

  return {
    state,
    sentence: copy.sentence,
    detail: copy.detail,
    buttons,
    rows: items.map((item) => rowFor(item, macName)),
    total: totalLabel(items),
    timeLeft: timeLeftLabel(model, nowMs),
    sendIds: event ? sendableIds(event) : [],
    sendRemainingIds: remaining,
    sendAgainIds: unconfirmed.map((item) => item.id),
    announcement:
      model.announcement === null ? null : announcementText(model.announcement, macName),
    notice: pickNoticeText(model.pickNotice, atLimit && pickOffered),
    pickDisabled: atLimit,
  };
}

function pickNoticeText(
  notice: SendFilesPickNotice | null,
  atLimit: boolean,
): SendFilesNotice | null {
  // The cap is the reason a pick cannot open, so it wins over a launch error.
  if (atLimit) {
    return {
      text: m(msg`Up to ${{ limit: SEND_FILES_MAX_FILES }} files per send`),
      tone: "warning",
    };
  }
  if (notice?.kind === "failed") {
    return { text: m(msg`Couldn't open the picker.`), tone: "error" };
  }
  if (notice?.kind !== "refused") return null;
  const count = notice.count;
  return {
    text: m(
      msg`${plural(
        { count },
        {
          one: part`${{ count }} item couldn't be added`,
          other: part`${{ count }} items couldn't be added`,
        },
      )}`,
    ),
    tone: "warning",
  };
}

export function announcementText(announcement: SendFilesAnnouncement, macName: string): string {
  switch (announcement.kind) {
    case "start":
      return m(
        msg`${plural(
          { count: announcement.count },
          {
            one: part`Sending ${{ count: announcement.count }} item to ${{ macName }}.`,
            other: part`Sending ${{ count: announcement.count }} items to ${{ macName }}.`,
          },
        )}`,
      );
    case "failed":
      return m(msg`${{ name: announcement.name }} can't be sent.`);
    case "end":
      return m(
        msg`Sent ${{ sent: announcement.sent }} of ${{ total: announcement.total }} to ${{ macName }}.`,
      );
    case "refusal":
      return stopSentence(announcement.stop, macName);
  }
}

function lock(model: SendFilesModel, key: string): SendFilesModel {
  const pending = new Set(model.pending);
  pending.add(key);
  return { ...model, pending };
}

function nextTiming(
  previous: SendFilesModel["timing"],
  event: HomeFilesEvent,
  nowMs: number,
): SendFilesModel["timing"] {
  const sending = event.items.find((item) => item.state === "sending");
  if (!sending) return null;
  if (previous?.id === sending.id) return previous;
  return { id: sending.id, startedAtMs: nowMs };
}

function nextAnnouncement(
  previous: HomeFilesEvent | null,
  event: HomeFilesEvent,
): SendFilesAnnouncement | null {
  if (event.stop && isRefusal(event.stop)) return { kind: "refusal", stop: event.stop };
  const before = new Map((previous?.items ?? []).map((item) => [item.id, item.state]));
  const failed = event.items.find(
    (item) => item.state === "failed" && before.get(item.id) !== "failed",
  );
  if (failed) return { kind: "failed", name: failed.name };
  const wasSending = previous?.sending === true;
  if (wasSending && !event.sending && !event.stop) {
    const sent = event.items.filter((item) => item.state === "sent").length;
    if (sent > 0) return { kind: "end", sent, total: event.items.length };
  }
  if (!wasSending && event.sending) {
    const count = event.items.filter(
      (item) => item.state === "ready" || item.state === "preparing" || item.state === "sending",
    ).length;
    return { kind: "start", count };
  }
  return null;
}

function isRefusal(stop: SendStop): boolean {
  return (
    stop === "locked" ||
    stop === "not-allowed" ||
    stop === "no-room" ||
    stop === "cant-save" ||
    stop === "busy" ||
    stop === "rate-limited" ||
    stop === "stopped-on-mac"
  );
}

function removable(state: SendItemState): boolean {
  return state === "ready" || state === "failed" || state === "unconfirmed";
}

/**
 * The picks the native store still holds. A sent row stays on screen after
 * its receipt, but the store released it then, so it takes no room.
 */
function heldCount(items: readonly SendItem[]): number {
  return items.filter((item) => item.state !== "sent").length;
}

/** Send passes only ready items: a confirmed one never goes again. */
function sendableIds(event: HomeFilesEvent): string[] {
  return event.items.filter((item) => item.state === "ready").map((item) => item.id);
}

/**
 * Send Remaining also retries a refusal or a missing answer; it never passes an
 * unconfirmed item (Send Again is its own button) or one that cannot succeed.
 */
function remainingIds(event: HomeFilesEvent): string[] {
  return event.items
    .filter(
      (item) =>
        item.state === "ready" ||
        (item.state === "failed" && (item.reason === "no-answer" || item.reason === "refused")),
    )
    .map((item) => item.id);
}

function screenState(event: HomeFilesEvent | null): SendFilesScreenState {
  if (!event) return "connecting";
  // Every row saved is done, whatever the link says now: the Mac may lock
  // right after the last receipt, and that must not replace Done.
  if (event.items.length > 0 && event.items.every((item) => item.state === "sent")) {
    return "done";
  }
  switch (event.link) {
    case "connecting":
      return "connecting";
    case "not-allowed":
      return "not-allowed";
    case "locked":
      return "locked";
    case "unreachable":
      return "unreachable";
    case "outdated":
      return "outdated";
    case "blocked-by-mirror":
      return "blocked-by-mirror";
    case "blocked-by-terminal":
      return "blocked-by-terminal";
    case "closed":
      // A Stop that closed the link is still a Stop, never a lost connection.
      if (event.stop && event.stop !== "lost" && event.stop !== "background") return "stopped";
      return hasList(event) ? "broken-off" : "closed";
    case "ready":
      break;
  }
  if (event.sending) {
    return event.items.some((item) => item.state === "sending") ? "sending" : "preparing";
  }
  if (event.stop) {
    return event.stop === "lost" || event.stop === "background" ? "broken-off" : "stopped";
  }
  if (event.items.length === 0) return "ready";
  if (event.items.every((item) => item.state === "sent")) return "done";
  if (event.items.some((item) => item.state === "unconfirmed")) return "broken-off";
  // A file that can't go never hides Send for the ones that can.
  if (event.items.some((item) => item.state === "ready")) return "picked";
  if (event.items.some((item) => item.state === "preparing")) return "preparing";
  if (event.items.some((item) => item.state === "failed")) return "some-failed";
  return "ready";
}

function hasList(event: HomeFilesEvent): boolean {
  return event.items.some((item) => item.state !== "preparing");
}

function buttonsFor(state: SendFilesScreenState, canSendRemaining: boolean): SendFilesButton[] {
  switch (state) {
    case "connecting":
    case "preparing":
      return ["cancel"];
    case "ready":
      return ["choose-photos", "choose-files"];
    case "unreachable":
    case "closed":
      return ["try-again"];
    case "picked":
      return ["send", "add-more"];
    case "sending":
      return ["stop"];
    case "done":
      return ["done", "send-more"];
    case "some-failed":
    case "stopped":
    case "broken-off":
      return canSendRemaining ? ["send-remaining", "done"] : ["done"];
    case "blocked-by-mirror":
    case "blocked-by-terminal":
      return ["try-again"];
    case "not-allowed":
    case "locked":
    case "outdated":
      return [];
  }
}

function sentenceFor(
  state: SendFilesScreenState,
  input: {
    event: HomeFilesEvent | null;
    items: SendItem[];
    macName: string;
    sending: SendItem | undefined;
    preparing: SendItem | undefined;
    sent: number;
    next: SendItem | undefined;
    mobileData: boolean;
  },
): { sentence: string; detail: string | null } {
  const { event, items, macName, sending, preparing, sent, next } = input;
  const total = items.length;
  switch (state) {
    case "connecting":
      return { sentence: m(msg`Connecting to ${{ macName }}…`), detail: null };
    case "ready": {
      const folder = event?.folder;
      return {
        sentence: folder
          ? m(msg`Files go to ${{ folder }} on ${{ macName }}.`)
          : m(msg`Files go to the folder chosen on ${{ macName }}.`),
        detail: null,
      };
    }
    case "not-allowed":
      return {
        sentence: m(
          msg`${{ macName }} isn't accepting files from this device. Update AppShare on ${{ macName }}, or pair it again.`,
        ),
        detail: null,
      };
    case "locked":
      return {
        sentence: m(msg`${{ macName }} is locked. Unlock it to send files.`),
        detail: null,
      };
    case "unreachable":
      return {
        sentence: m(msg`Can't reach ${{ macName }}. Make sure it's awake and AppShare is open.`),
        detail: null,
      };
    case "outdated":
      return { sentence: m(msg`Update AppShare on ${{ macName }} to send files.`), detail: null };
    case "blocked-by-mirror":
      return { sentence: m(msg`Close Mirror first.`), detail: null };
    case "blocked-by-terminal":
      return { sentence: m(msg`End Terminal first.`), detail: null };
    case "closed":
      return { sentence: m(msg`The connection to ${{ macName }} closed.`), detail: null };
    case "picked":
      return {
        sentence: "",
        detail: input.mobileData ? m(msg`You're on mobile data.`) : null,
      };
    case "preparing":
      return {
        sentence: preparing
          ? m(msg`Preparing ${{ name: preparing.name }}…`)
          : m(msg`Preparing your files…`),
        detail: null,
      };
    case "sending": {
      if (!sending) return { sentence: m(msg`Sending…`), detail: null };
      const index = items.findIndex((item) => item.id === sending.id) + 1;
      const percent = sentPercent(sending.sentBytes, sending.bytes);
      return {
        sentence:
          percent === null
            ? m(msg`Sending ${{ index }} of ${{ count: total }} · ${{ name: sending.name }}`)
            : m(
                msg`Sending ${{ index }} of ${{ count: total }} · ${{ name: sending.name }} · ${{ percent }}%`,
              ),
        detail: m(msg`Keep AppShare open.`),
      };
    }
    case "done":
      return {
        sentence: m(
          msg`${plural(
            { count: total },
            {
              one: part`Sent ${{ count: total }} item to ${{ macName }}.`,
              other: part`Sent ${{ count: total }} items to ${{ macName }}.`,
            },
          )}`,
        ),
        detail: event?.folder ? m(msg`Saved in ${{ folder: event.folder }}.`) : null,
      };
    case "some-failed":
      return {
        sentence: m(msg`Sent ${{ sent }} of ${{ total }}.`),
        detail: null,
      };
    case "stopped": {
      const stop = event?.stop;
      if (!stop) return { sentence: m(msg`Stopped.`), detail: null };
      if (stop === "cancelled") {
        return {
          sentence: m(msg`Stopped. Sent ${{ sent }} of ${{ total }}.`),
          detail: null,
        };
      }
      return { sentence: stopSentence(stop, macName), detail: null };
    }
    case "broken-off": {
      const stop = event?.stop;
      if (stop === "background") {
        return {
          sentence: m(
            msg`Sent ${{ sent }} of ${{ total }}. Sending stopped when you left AppShare.`,
          ),
          detail: next ? m(msg`${{ name: next.name }} starts again from the beginning.`) : null,
        };
      }
      return {
        sentence: m(msg`Sent ${{ sent }} of ${{ total }}. The connection was lost.`),
        detail: next ? m(msg`${{ name: next.name }} starts again from the beginning.`) : null,
      };
    }
  }
}

/** One sentence per stop; the record makes a new contract value a compile error. */
const STOP_SENTENCES: Record<SendStop, (macName: string) => string> = {
  cancelled: () => m(msg`Stopped.`),
  "stopped-on-mac": (macName) => m(msg`Stopped on ${{ macName }}.`),
  lost: () => m(msg`The connection was lost.`),
  locked: (macName) => m(msg`${{ macName }} is locked. The transfer stopped.`),
  "not-allowed": (macName) => m(msg`${{ macName }} isn't accepting files from this device.`),
  "no-room": (macName) => m(msg`Not enough free space on ${{ macName }}.`),
  "cant-save": (macName) => m(msg`${{ macName }} can't save to the chosen folder.`),
  busy: (macName) => m(msg`${{ macName }} is receiving another file. Try again when it's done.`),
  "rate-limited": (macName) =>
    m(msg`${{ macName }} is receiving files too quickly. Wait a moment, then try again.`),
  background: () => m(msg`Sending stopped when you left AppShare.`),
};

function stopSentence(stop: SendStop, macName: string): string {
  // A newer Mac can name a stop this build does not know: say what happened in
  // plain words, never show its wire code. The record is a plain object, so a
  // name from its prototype chain ("toString", "__proto__") must count as unknown.
  const sentence: ((macName: string) => string) | undefined = Object.hasOwn(STOP_SENTENCES, stop)
    ? STOP_SENTENCES[stop]
    : undefined;
  return sentence ? sentence(macName) : m(msg`The transfer stopped.`);
}

function rowFor(item: SendItem, macName: string): SendFilesRow {
  return {
    id: item.id,
    name: item.name,
    state: item.state,
    sentence: rowSentence(item, macName),
    canRemove: removable(item.state),
    canSendAgain: item.state === "unconfirmed",
  };
}

function rowSentence(item: SendItem, macName: string): string | null {
  if (item.state === "unconfirmed") {
    return m(
      msg`Check ${{ macName }} for ${{ name: item.name }}. Sending again may save a second copy.`,
    );
  }
  if (item.state === "sent" && item.savedName && item.savedName !== item.name) {
    return m(msg`Saved as ${{ name: item.savedName }}.`);
  }
  if (item.state !== "failed") return null;
  switch (item.reason) {
    case "unreadable":
      return m(msg`${{ name: item.name }} can't be read.`);
    case "changed":
      return m(msg`${{ name: item.name }} changed while sending.`);
    case "too-large":
      return m(msg`${{ name: item.name }} is too large.`);
    case "refused":
      return m(msg`${{ macName }} refused ${{ name: item.name }}.`);
    case "no-answer":
      return m(msg`${{ macName }} didn't answer for ${{ name: item.name }}.`);
    case undefined:
      return m(msg`${{ name: item.name }} couldn't be sent.`);
  }
}

function totalLabel(items: SendItem[]): string | null {
  if (items.length === 0) return null;
  const count = items.length;
  const known = items.filter((item) => item.bytes !== null);
  const bytes = known.reduce((sum, item) => sum + (item.bytes ?? 0), 0);
  if (known.length === 0) {
    return m(
      msg`${plural({ count }, { one: part`${{ count: count }} item`, other: part`${{ count: count }} items` })}`,
    );
  }
  const size = sizeLabel(bytes);
  return m(
    msg`${plural(
      { count },
      {
        one: part`${{ count: count }} item · ${{ size: size }}`,
        other: part`${{ count: count }} items · ${{ size: size }}`,
      },
    )}`,
  );
}

function sizeLabel(bytes: number): string {
  const kb = Math.round(bytes / 1_000);
  if (kb < 1_000) {
    return m(msg`${{ size: kb }} KB`);
  }
  const mb = bytes / 1_000_000;
  const shownMb = mb >= 10 ? Math.round(mb) : Math.round(mb * 10) / 10;
  if (shownMb < 1_000) {
    return m(msg`${{ size: shownMb }} MB`);
  }
  const gb = bytes / 1_000_000_000;
  const size = gb >= 10 ? Math.round(gb) : Math.round(gb * 10) / 10;
  return m(msg`${{ size }} GB`);
}

/** Whole percent sent, rounded down: 100 shows only once every byte is acknowledged. */
export function sentPercent(sentBytes: number, bytes: number | null): number | null {
  if (bytes === null || bytes <= 0) return null;
  return Math.min(100, Math.max(0, Math.floor((sentBytes / bytes) * 100)));
}

function timeLeftLabel(model: SendFilesModel, nowMs: number): string | null {
  const timing = model.timing;
  if (!timing) return null;
  const item = model.event?.items.find((candidate) => candidate.id === timing.id);
  if (!item || item.state !== "sending" || item.bytes === null) return null;
  const elapsed = nowMs - timing.startedAtMs;
  if (elapsed < 5_000 || item.sentBytes <= 0) return null;
  const remainingBytes = item.bytes - item.sentBytes;
  if (remainingBytes <= 0) return null;
  const milliseconds = remainingBytes / (item.sentBytes / elapsed);
  const minutes = Math.max(1, Math.ceil(milliseconds / 60_000));
  return m(msg`About ${{ minutes }} min left`);
}
