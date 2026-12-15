import { createRuntimeCommand } from "@t3tools/client-runtime/state/runtime";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import { AsyncResult, Atom, AtomRegistry } from "effect/reactivity";

import * as MobilePreferences from "../persistence/mobile-preferences";
import * as Runtime from "../lib/runtime";

interface OptimisticPreferences {
  readonly values: Partial<MobilePreferences.Preferences>;
  readonly versions: Partial<Record<keyof MobilePreferences.Preferences, number>>;
}

type PreferencesUpdate =
  | Partial<MobilePreferences.Preferences>
  | {
      readonly transform: (
        current: MobilePreferences.Preferences,
      ) => Partial<MobilePreferences.Preferences>;
    };

/** What the initial preference read left behind, for a caller that offers recovery. */
export interface MobilePreferencesLoadState {
  readonly status: "loading" | "idle" | "failed";
  readonly error: MobilePreferences.MobilePreferencesLoadError | null;
  /** A retry would read again: the last read failed and no newer read is in flight. */
  readonly canRetry: boolean;
}

/** What preference writes left behind, for a caller that offers recovery. */
export interface MobilePreferencesSaveState {
  readonly status: "idle" | "saving" | "failed";
  readonly error: MobilePreferences.MobilePreferencesSaveError | null;
  /** A retry would write the failed values: no newer save owns their keys. */
  readonly canRetry: boolean;
}

/** One value a save wanted: the leaf at `path` set, or removed. */
interface LeafIntent {
  readonly path: readonly string[];
  readonly value: unknown;
  readonly removed: boolean;
}

type Transform = (current: MobilePreferences.Preferences) => Partial<MobilePreferences.Preferences>;

interface FailedPreferencesSave {
  readonly updates: readonly Transform[];
  readonly error: MobilePreferences.MobilePreferencesSaveError;
}

const replay = (updates: readonly Transform[], current: MobilePreferences.Preferences) => {
  const snapshot = { ...current };
  for (const update of updates) Object.assign(snapshot, update(snapshot));
  return snapshot;
};

const pathKey = (path: readonly string[]) => JSON.stringify(path);

const isBranch = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** Every leaf under a value; an absent value has none. Arrays stay whole. */
const leavesOf = (
  value: unknown,
  path: readonly string[] = [],
  into = new Map<string, LeafIntent>(),
): Map<string, LeafIntent> => {
  if (value === undefined) return into;
  if (!isBranch(value)) {
    into.set(pathKey(path), { path, value, removed: false });
    return into;
  }
  for (const key of Object.keys(value)) leavesOf(value[key], [...path, key], into);
  return into;
};

/** The leaves that differ between two values, with leaves the intent dropped removed. */
const diffLeaves = (base: unknown, intended: unknown): Map<string, LeafIntent> => {
  const before = leavesOf(base);
  const after = leavesOf(intended);
  const diff = new Map<string, LeafIntent>();
  for (const [key, leaf] of after) {
    const previous = before.get(key);
    if (previous === undefined || !Object.is(previous.value, leaf.value)) diff.set(key, leaf);
  }
  for (const [key, leaf] of before) {
    if (!after.has(key)) diff.set(key, { ...leaf, removed: true });
  }
  return diff;
};

const REMOVED = Symbol("removed");

/** Group leaf intents by their first path segment, with that segment stripped. */
const groupByHead = (leaves: Iterable<LeafIntent>): Map<string, LeafIntent[]> => {
  const groups = new Map<string, LeafIntent[]>();
  for (const leaf of leaves) {
    const head = leaf.path[0];
    if (head === undefined) continue;
    const group = groups.get(head) ?? [];
    group.push({ ...leaf, path: leaf.path.slice(1) });
    groups.set(head, group);
  }
  return groups;
};

/** Apply leaf intents to a value; a branch the intents empty is removed. */
const applyLeaves = (base: unknown, leaves: readonly LeafIntent[]): unknown | typeof REMOVED => {
  const direct = leaves.find((leaf) => leaf.path.length === 0);
  if (direct !== undefined) return direct.removed ? REMOVED : direct.value;
  const groups = groupByHead(leaves);
  const current = isBranch(base) ? base : {};
  const next: Record<string, unknown> = { ...current };
  for (const [key, group] of groups) {
    const value = applyLeaves(current[key], group);
    if (value === REMOVED) delete next[key];
    else next[key] = value;
  }
  return Object.keys(next).length === 0 && Object.keys(current).length > 0 ? REMOVED : next;
};

// A newer choice wins even when it was a no-op on disk (Auto or removing a Mac).
const remainingFailure = (
  failed: FailedPreferencesSave,
  saved: MobilePreferences.Preferences,
  transform: Transform,
): FailedPreferencesSave | null => {
  const intended = replay(failed.updates, saved);
  const remaining = diffLeaves(saved, { ...intended, ...transform(intended) });
  if (remaining.size === 0) return null;
  const groups = groupByHead(remaining.values());
  const retry: Transform = (current) => {
    const next: Record<string, unknown> = {};
    for (const [key, group] of groups) {
      const value = applyLeaves(current[key as keyof MobilePreferences.Preferences], group);
      next[key] = value === REMOVED ? {} : value;
    }
    return next as Partial<MobilePreferences.Preferences>;
  };
  return { error: failed.error, updates: [retry] };
};

/** Keep optimistic patches separate so hydration cannot overwrite pending writes. */
export function createMobilePreferencesState(
  runtime: Atom.AtomRuntime<MobilePreferences.MobilePreferencesStore>,
) {
  // The failure stays in the atom so a caller can offer a retry; mapping it to an
  // empty success would make a failed read look like "no preferences stored".
  const storedPreferencesAtom = runtime
    .atom(MobilePreferences.MobilePreferencesStore.pipe(Effect.flatMap((store) => store.load)))
    .pipe(Atom.keepAlive, Atom.withLabel("mobile:preferences:stored"));

  const optimisticPatchAtom = Atom.make<OptimisticPreferences>({
    values: {},
    versions: {},
  }).pipe(Atom.keepAlive, Atom.withLabel("mobile:preferences:optimistic-patch"));
  // Null until a save confirms: the first confirmed snapshot is a full read of the stored
  // preferences, so from then on it replaces the hydrated ones instead of layering over them.
  // Layering would resurrect keys a save dropped, e.g. a cleared Mirror Quality map.
  const confirmedPreferencesAtom = Atom.make<MobilePreferences.Preferences | null>(null).pipe(
    Atom.keepAlive,
    Atom.withLabel("mobile:preferences:confirmed"),
  );
  const pendingSavesAtom = Atom.make(0).pipe(
    Atom.keepAlive,
    Atom.withLabel("mobile:preferences:pending-saves"),
  );
  // An unhydrated snapshot cannot tell which remembered entries a removal would clear.
  const failedSaveAtom = Atom.make<FailedPreferencesSave | null>(null).pipe(
    Atom.keepAlive,
    Atom.withLabel("mobile:preferences:failed-save"),
  );
  let nextPatchVersion = 0;
  let lastConfirmedVersion = 0;

  const preferencesAtom = Atom.make((get) => {
    const stored = get(storedPreferencesAtom);
    const confirmed = get(confirmedPreferencesAtom);
    const optimistic = get(optimisticPatchAtom);
    // A confirmed write is a full snapshot read after the failed read: it wins over a
    // stored snapshot that only arrives later, so a retry cannot undo newer writes.
    if (confirmed !== null) {
      return AsyncResult.success(
        { ...confirmed, ...optimistic.values },
        { waiting: stored.waiting },
      );
    }
    return AsyncResult.map(stored, (preferences) => ({
      ...preferences,
      ...optimistic.values,
    }));
  }).pipe(Atom.keepAlive, Atom.withLabel("mobile:preferences"));

  const loadStateAtom = Atom.make((get): MobilePreferencesLoadState => {
    const stored = get(storedPreferencesAtom);
    if (stored.waiting) return { status: "loading", error: null, canRetry: false };
    if (AsyncResult.isFailure(stored)) {
      return {
        status: "failed",
        error: Option.getOrNull(AsyncResult.error(stored)),
        canRetry: true,
      };
    }
    return { status: "idle", error: null, canRetry: false };
  }).pipe(Atom.keepAlive, Atom.withLabel("mobile:preferences:load-state"));

  const saveStateAtom = Atom.make((get): MobilePreferencesSaveState => {
    const pending = get(pendingSavesAtom);
    const failed = get(failedSaveAtom);
    if (pending > 0) return { status: "saving", error: null, canRetry: false };
    if (failed === null) return { status: "idle", error: null, canRetry: false };
    return { status: "failed", error: failed.error, canRetry: true };
  }).pipe(Atom.keepAlive, Atom.withLabel("mobile:preferences:save-state"));

  const settlePatch = (
    registry: AtomRegistry.AtomRegistry,
    patch: Partial<MobilePreferences.Preferences>,
    version: number,
  ) => {
    const optimistic = registry.get(optimisticPatchAtom);
    const values = { ...optimistic.values } as Record<string, unknown>;
    const versions = { ...optimistic.versions } as Record<string, unknown>;
    for (const key of Object.keys(patch) as Array<keyof MobilePreferences.Preferences>) {
      if (optimistic.versions[key] === version) {
        delete values[key];
        delete versions[key];
      }
    }
    registry.set(optimisticPatchAtom, {
      values: values as Partial<MobilePreferences.Preferences>,
      versions: versions as Partial<Record<keyof MobilePreferences.Preferences, number>>,
    });
  };

  // The optimistic patch lands when a save starts, before the store finishes writing.
  const stage = (update: PreferencesUpdate, registry: AtomRegistry.AtomRegistry) => {
    const currentPreferences = registry.get(preferencesAtom);
    const patch =
      "transform" in update
        ? update.transform(
            AsyncResult.isSuccess(currentPreferences) ? currentPreferences.value : {},
          )
        : update;
    const version = ++nextPatchVersion;
    const current = registry.get(optimisticPatchAtom);
    const versions = { ...current.versions };
    for (const key of Object.keys(patch) as Array<keyof MobilePreferences.Preferences>) {
      versions[key] = version;
    }
    registry.set(optimisticPatchAtom, { values: { ...current.values, ...patch }, versions });
    return { patch, version } as const;
  };

  const save = Effect.fn("MobilePreferencesState.save")(function* (
    update: PreferencesUpdate,
    registry: AtomRegistry.AtomRegistry,
    retry = false,
  ) {
    const store = yield* MobilePreferences.MobilePreferencesStore;
    const transform: Transform = "transform" in update ? update.transform : () => update;
    const { patch, version } = yield* Effect.sync(() => {
      const staged = stage(update, registry);
      registry.set(pendingSavesAtom, registry.get(pendingSavesAtom) + 1);
      return staged;
    });
    return yield* store.update(transform).pipe(
      Effect.tap((saved) =>
        Effect.sync(() => {
          if (version < lastConfirmedVersion) return;
          lastConfirmedVersion = version;
          registry.set(confirmedPreferencesAtom, saved);
          const failed = registry.get(failedSaveAtom);
          if (!failed) return;
          if (retry) {
            registry.set(failedSaveAtom, null);
            return;
          }

          registry.set(failedSaveAtom, remainingFailure(failed, saved, transform));
        }),
      ),
      Effect.tapError((error) =>
        Effect.sync(() => {
          const previous = registry.get(failedSaveAtom)?.updates ?? [];
          registry.set(failedSaveAtom, {
            error,
            updates: retry ? previous : [...previous, transform],
          });
        }),
      ),
      Effect.ensuring(
        Effect.sync(() => {
          settlePatch(registry, patch, version);
          registry.set(pendingSavesAtom, registry.get(pendingSavesAtom) - 1);
        }),
      ),
    );
  });

  const retryFailedSaves = Effect.fn("MobilePreferencesState.retryFailedSaves")(function* (
    registry: AtomRegistry.AtomRegistry,
  ) {
    const failed = registry.get(failedSaveAtom);
    if (!failed || registry.get(pendingSavesAtom) > 0) return null;
    // The store loads under its write lock, even when initial hydration failed.
    return yield* save({ transform: (current) => replay(failed.updates, current) }, registry, true);
  });

  const retryLoad = Effect.fn("MobilePreferencesState.retryLoad")(function* (
    registry: AtomRegistry.AtomRegistry,
  ) {
    const stored = registry.get(storedPreferencesAtom);
    // Nothing to retry: the read succeeded, or a retry is already in flight.
    if (!AsyncResult.isFailure(stored) || stored.waiting) return null;
    registry.refresh(storedPreferencesAtom);
    return yield* AtomRegistry.getResult(registry, storedPreferencesAtom, {
      suspendOnWaiting: true,
    });
  });

  // One command gives every caller its own settled result, even when saves overlap.
  const savePreferences = createRuntimeCommand(runtime, {
    label: "mobile:preferences:save",
    execute: save,
  });

  const retryPreferences = createRuntimeCommand(runtime, {
    label: "mobile:preferences:retry",
    execute: (_: void, registry) => retryFailedSaves(registry),
  });

  const retryPreferencesLoad = createRuntimeCommand(runtime, {
    label: "mobile:preferences:retry-load",
    execute: (_: void, registry) => retryLoad(registry),
  });

  return {
    preferencesAtom,
    loadStateAtom,
    saveStateAtom,
    save,
    savePreferences,
    retryPreferences,
    retryPreferencesLoad,
  } as const;
}

const mobilePreferencesRuntime = Atom.runtime(Runtime.layer);
const mobilePreferencesState = createMobilePreferencesState(mobilePreferencesRuntime);

export const mobilePreferencesAtom = mobilePreferencesState.preferencesAtom;
export const mobilePreferencesLoadStateAtom = mobilePreferencesState.loadStateAtom;
export const mobilePreferencesSaveStateAtom = mobilePreferencesState.saveStateAtom;
export const saveMobilePreferences = mobilePreferencesState.savePreferences;
export const retryMobilePreferences = mobilePreferencesState.retryPreferences;
export const retryMobilePreferencesLoad = mobilePreferencesState.retryPreferencesLoad;
export const usageLimitsShowUsedAtom = Atom.make((get): boolean | null => {
  const preferences = get(mobilePreferencesAtom);
  if (!AsyncResult.isSuccess(preferences) || preferences.waiting) return null;
  return preferences.value.usageLimitsShowUsed === true;
});
