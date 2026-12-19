import { beforeEach, describe, expect, it } from "vite-plus/test";

import { appAtomRegistry } from "./atom-registry";
import {
  clearThreadComposerError,
  clearThreadComposerErrorsForEnvironment,
  setThreadComposerError,
  threadComposerErrorsAtom,
} from "./thread-composer-error";

interface StoredError {
  readonly message: string;
  readonly messageId: string | null;
}

type StoredErrors = Readonly<Record<string, StoredError>>;

interface Row {
  readonly name: string;
  readonly initial: StoredErrors;
  readonly run: () => void;
  readonly expected: StoredErrors;
  readonly writes: number;
}

const read = (): StoredErrors => appAtomRegistry.get(threadComposerErrorsAtom);

// The atom is the observable: a listener hears every write, so a no-op guard is
// proven not to write at all, not merely to write the same contents back.
function writesWhile(run: () => void): number {
  let writes = 0;
  const unsubscribe = appAtomRegistry.subscribe(threadComposerErrorsAtom, () => {
    writes += 1;
  });
  try {
    run();
  } finally {
    unsubscribe();
  }
  return writes;
}

function check({ initial, run, expected, writes }: Row): void {
  appAtomRegistry.set(threadComposerErrorsAtom, initial);
  expect(writesWhile(run)).toBe(writes);
  expect(read()).toEqual(expected);
}

beforeEach(() => {
  appAtomRegistry.set(threadComposerErrorsAtom, {});
});

describe("setThreadComposerError", () => {
  it.each<Row>([
    {
      name: "stores the message with a null id under its key",
      initial: {},
      run: () => setThreadComposerError("env1:thread-a", "boom"),
      expected: { "env1:thread-a": { message: "boom", messageId: null } },
      writes: 1,
    },
    {
      name: "a second set replaces the message and drops the old id",
      initial: { "env1:thread-a": { message: "old", messageId: "m1" } },
      run: () => setThreadComposerError("env1:thread-a", "new"),
      expected: { "env1:thread-a": { message: "new", messageId: null } },
      writes: 1,
    },
    {
      name: "a second set with an id replaces both",
      initial: { "env1:thread-a": { message: "old", messageId: null } },
      run: () => setThreadComposerError("env1:thread-a", "new", "m2"),
      expected: { "env1:thread-a": { message: "new", messageId: "m2" } },
      writes: 1,
    },
    {
      name: "other keys are untouched",
      initial: { "env1:thread-b": { message: "keep", messageId: "m1" } },
      run: () => setThreadComposerError("env1:thread-a", "boom"),
      expected: {
        "env1:thread-a": { message: "boom", messageId: null },
        "env1:thread-b": { message: "keep", messageId: "m1" },
      },
      writes: 1,
    },
  ])("$name", check);
});

describe("clearThreadComposerError", () => {
  it.each<Row>([
    {
      name: "no id removes the key",
      initial: { "env1:thread-a": { message: "boom", messageId: "m1" } },
      run: () => clearThreadComposerError("env1:thread-a"),
      expected: {},
      writes: 1,
    },
    {
      name: "no id removes a key stored without an id",
      initial: { "env1:thread-a": { message: "boom", messageId: null } },
      run: () => clearThreadComposerError("env1:thread-a"),
      expected: {},
      writes: 1,
    },
    {
      name: "another id keeps the stored error",
      initial: { "env1:thread-a": { message: "boom", messageId: "m1" } },
      run: () => clearThreadComposerError("env1:thread-a", "m2"),
      expected: { "env1:thread-a": { message: "boom", messageId: "m1" } },
      writes: 0,
    },
    {
      name: "an id cannot clear an error stored without one",
      initial: { "env1:thread-a": { message: "boom", messageId: null } },
      run: () => clearThreadComposerError("env1:thread-a", "m1"),
      expected: { "env1:thread-a": { message: "boom", messageId: null } },
      writes: 0,
    },
    {
      name: "the matching id removes the key",
      initial: { "env1:thread-a": { message: "boom", messageId: "m1" } },
      run: () => clearThreadComposerError("env1:thread-a", "m1"),
      expected: {},
      writes: 1,
    },
    {
      name: "an unknown key is a no-op",
      initial: { "env1:thread-b": { message: "keep", messageId: "m1" } },
      run: () => clearThreadComposerError("env1:thread-a"),
      expected: { "env1:thread-b": { message: "keep", messageId: "m1" } },
      writes: 0,
    },
    {
      name: "an unknown key with an id is a no-op",
      initial: { "env1:thread-b": { message: "keep", messageId: "m1" } },
      run: () => clearThreadComposerError("env1:thread-a", "m1"),
      expected: { "env1:thread-b": { message: "keep", messageId: "m1" } },
      writes: 0,
    },
  ])("$name", check);
});

describe("clearThreadComposerErrorsForEnvironment", () => {
  it.each<Row>([
    {
      name: "removes every key of the environment and keeps longer and other prefixes",
      initial: {
        "env1:thread-a": { message: "a", messageId: null },
        "env1:thread-b": { message: "b", messageId: "m1" },
        "env10:thread-c": { message: "c", messageId: null },
        "other:thread-d": { message: "d", messageId: null },
      },
      run: () => clearThreadComposerErrorsForEnvironment("env1"),
      expected: {
        "env10:thread-c": { message: "c", messageId: null },
        "other:thread-d": { message: "d", messageId: null },
      },
      writes: 1,
    },
    {
      name: "no matching key does not write the atom",
      initial: { "env10:thread-c": { message: "c", messageId: null } },
      run: () => clearThreadComposerErrorsForEnvironment("env1"),
      expected: { "env10:thread-c": { message: "c", messageId: null } },
      writes: 0,
    },
    {
      name: "an empty store does not write the atom",
      initial: {},
      run: () => clearThreadComposerErrorsForEnvironment("env1"),
      expected: {},
      writes: 0,
    },
  ])("$name", check);
});
