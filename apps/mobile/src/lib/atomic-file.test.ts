import { beforeEach, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => {
  type Method = "create" | "write" | "moveSync" | "delete";
  type Call = { method: Method; file: FakeFile; args: Array<unknown> };

  const files: Array<FakeFile> = [];
  const calls: Array<Call> = [];
  const behavior = {
    createMarksExists: true,
    createError: null as unknown,
    writeError: null as unknown,
    moveError: null as unknown,
    deleteError: null as unknown,
  };

  class FakeFile {
    exists = false;
    readonly parentDirectory: { readonly uri: string } | FakeFile;
    readonly name: string;
    readonly uri: string;

    constructor(parent: { readonly uri: string } | FakeFile, name: string) {
      this.parentDirectory = parent;
      this.name = name;
      this.uri = `${parent.uri}/${name}`;
      files.push(this);
    }

    create(options?: unknown) {
      calls.push({ method: "create", file: this, args: [options] });
      if (behavior.createError !== null) throw behavior.createError;
      if (behavior.createMarksExists) this.exists = true;
    }

    async write(contents: string) {
      calls.push({ method: "write", file: this, args: [contents] });
      if (behavior.writeError !== null) throw behavior.writeError;
    }

    moveSync(destination: FakeFile, options?: unknown) {
      calls.push({ method: "moveSync", file: this, args: [destination, options] });
      if (behavior.moveError !== null) throw behavior.moveError;
      this.exists = false;
    }

    delete() {
      calls.push({ method: "delete", file: this, args: [] });
      if (behavior.deleteError !== null) throw behavior.deleteError;
      this.exists = false;
    }
  }

  const reset = () => {
    files.length = 0;
    calls.length = 0;
    behavior.createMarksExists = true;
    behavior.createError = null;
    behavior.writeError = null;
    behavior.moveError = null;
    behavior.deleteError = null;
  };

  const callsFor = (file: FakeFile) =>
    calls.filter((call) => call.file === file).map(({ method, args }) => ({ method, args }));

  return { FakeFile, behavior, calls, files, reset, callsFor };
});

vi.mock("expo-file-system", () => ({ File: harness.FakeFile }));

import { writeFileAtomically } from "./atomic-file";

type AtomicTarget = Parameters<typeof writeFileAtomically>[0];
type FakeFile = InstanceType<typeof harness.FakeFile>;
const createTarget = () => new harness.FakeFile({ uri: "file:///documents" }, "settings.json");
const asTarget = (file: FakeFile) => file as unknown as AtomicTarget;
const stagingFile = () => harness.files.at(-1)!;
const moveCalls = () => harness.calls.filter((call) => call.method === "moveSync");

beforeEach(() => {
  harness.reset();
});

it("stages a unique temp file, writes it, then moves it over the target", async () => {
  const target = createTarget();

  await writeFileAtomically(asTarget(target), "hello");

  const temp = stagingFile();
  expect(temp.name).toMatch(/^settings\.json\.\d+\.tmp$/);
  expect(harness.callsFor(temp)).toEqual([
    { method: "create", args: [{ intermediates: true, overwrite: true }] },
    { method: "write", args: ["hello"] },
    { method: "moveSync", args: [target, { overwrite: true }] },
  ]);
});

it("uses a different temp name for each write in one process", async () => {
  const target = createTarget();

  await writeFileAtomically(asTarget(target), "one");
  await writeFileAtomically(asTarget(target), "two");

  const [first, second] = harness.files.filter((file) => file !== target);
  expect(first!.name).toMatch(/^settings\.json\.\d+\.tmp$/);
  expect(second!.name).toMatch(/^settings\.json\.\d+\.tmp$/);
  expect(second!.name).not.toBe(first!.name);
  const sequence = (name: string) => Number(name.split(".").at(-2));
  expect(sequence(second!.name)).toBe(sequence(first!.name) + 1);
});

it("deletes the temp file and rethrows the write error", async () => {
  const error = new Error("write failed");
  harness.behavior.writeError = error;
  const target = createTarget();

  await expect(writeFileAtomically(asTarget(target), "hello")).rejects.toBe(error);

  const temp = stagingFile();
  expect(harness.callsFor(temp).map((call) => call.method)).toEqual(["create", "write", "delete"]);
  expect(temp.exists).toBe(false);
  expect(moveCalls()).toEqual([]);
});

it("calls no delete when the temp file does not exist, and still rethrows", async () => {
  const error = new Error("write failed");
  harness.behavior.createMarksExists = false;
  harness.behavior.writeError = error;
  const target = createTarget();

  await expect(writeFileAtomically(asTarget(target), "hello")).rejects.toBe(error);

  const temp = stagingFile();
  expect(harness.callsFor(temp).map((call) => call.method)).toEqual(["create", "write"]);
  expect(moveCalls()).toEqual([]);
});

it("swallows a delete error and rethrows the original write error", async () => {
  const writeError = new Error("write failed");
  const deleteError = new Error("delete failed");
  harness.behavior.writeError = writeError;
  harness.behavior.deleteError = deleteError;
  const target = createTarget();

  await expect(writeFileAtomically(asTarget(target), "hello")).rejects.toBe(writeError);

  const temp = stagingFile();
  expect(harness.callsFor(temp).map((call) => call.method)).toContain("delete");
  expect(moveCalls()).toEqual([]);
});

it("does not move the temp file over the target when the write fails", async () => {
  harness.behavior.writeError = new Error("write failed");
  const target = createTarget();

  await expect(writeFileAtomically(asTarget(target), "hello")).rejects.toThrow("write failed");

  expect(moveCalls()).toEqual([]);
  expect(target.exists).toBe(false);
});
