import { useCallback, useEffect, useRef } from "react";
import { AppState } from "react-native";

/** A hold repeats after this long, then about twelve times a second. */
const KEY_HOLD_DELAY_MS = 400;
const KEY_REPEAT_INTERVAL_MS = 83;

export type KeyHoldOutcome = "continue" | "stop" | void;

export type KeyHoldRepeat = {
  /** Aborted the moment the hold ends; a send in flight can drop its answer. */
  readonly signal: AbortSignal;
  /** Ends the hold now; a pending interval wait resumes so nothing leaks. */
  stop(): void;
};

/**
 * One finger's hold on a key: after the hold delay it repeats on the interval,
 * each repeat waiting for the last to settle, until stopped or refused.
 */
export function startKeyHoldRepeat(options: {
  readonly onRepeat: (signal: AbortSignal) => KeyHoldOutcome | Promise<KeyHoldOutcome>;
  /** Checked between repeats; false ends the hold like a release. */
  readonly isStillWanted?: () => boolean;
  /** The loop ended on its own (a refusal): the owner stops its hold state too. */
  readonly onEnd?: () => void;
  readonly delayMs?: number;
  readonly intervalMs?: number;
}): KeyHoldRepeat {
  const controller = new AbortController();
  const { signal } = controller;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let wake: (() => void) | null = null;
  let stopped = false;

  const stop = () => {
    if (stopped) return;
    stopped = true;
    controller.abort();
    if (timer !== null) clearTimeout(timer);
    timer = null;
    const resume = wake;
    wake = null;
    resume?.();
  };

  const loop = async () => {
    while (!signal.aborted && (options.isStillWanted?.() ?? true)) {
      let outcome: KeyHoldOutcome;
      try {
        outcome = await options.onRepeat(signal);
      } catch {
        outcome = "stop";
      }
      if (outcome === "stop" || signal.aborted) break;
      // The next repeat starts only after this one settled and its pause
      // elapsed: a slow send stretches the cadence instead of queueing.
      await new Promise<void>((resolve) => {
        wake = resolve;
        timer = setTimeout(resolve, options.intervalMs ?? KEY_REPEAT_INTERVAL_MS);
      });
      wake = null;
      timer = null;
    }
    if (!stopped) {
      stop();
      options.onEnd?.();
    }
  };

  timer = setTimeout(() => void loop(), options.delayMs ?? KEY_HOLD_DELAY_MS);
  return { signal, stop };
}

/**
 * A key row's hold: it repeats until the finger lifts, the row scrolls, the app
 * leaves the foreground or the component unmounts, and it stays one press
 * under a screen reader.
 */
export function useKeyHoldRepeat(options: { readonly enabled: boolean }): {
  /** Starts a hold that repeats `onRepeat`; a second hold ends the first. */
  start(onRepeat: (signal: AbortSignal) => void): void;
  /** Ends the hold; safe when none runs. */
  stop(): void;
  /** True once a hold repeated: its release is not also a tap. Resets. */
  consumeRepeated(): boolean;
} {
  const enabledRef = useRef(options.enabled);
  const repeatRef = useRef<KeyHoldRepeat | null>(null);
  const repeatedRef = useRef(false);

  const stop = useCallback(() => {
    const repeat = repeatRef.current;
    repeatRef.current = null;
    repeat?.stop();
  }, []);

  const start = useCallback(
    (onRepeat: (signal: AbortSignal) => void) => {
      // A new touch retires the last hold's suppression, even under a reader,
      // so a cancelled hold can't swallow the next tap.
      repeatedRef.current = false;
      if (!enabledRef.current) return;
      stop();
      repeatRef.current = startKeyHoldRepeat({
        onRepeat: (signal) => {
          repeatedRef.current = true;
          onRepeat(signal);
        },
        onEnd: () => {
          repeatRef.current = null;
        },
      });
    },
    [stop],
  );

  const consumeRepeated = useCallback(() => {
    const repeated = repeatedRef.current;
    repeatedRef.current = false;
    return repeated;
  }, []);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the running hold reads this ref; turning the reader on must stop it now, not next render
  useEffect(() => {
    enabledRef.current = options.enabled;
    if (!options.enabled) stop();
  }, [options.enabled, stop]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- AppState is outside React; leaving the foreground must cancel the hold
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state !== "active") stop();
    });
    return () => subscription.remove();
  }, [stop]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the hold's timer outlives React unless the row's unmount clears it
  useEffect(() => () => stop(), [stop]);

  return { start, stop, consumeRepeated };
}
