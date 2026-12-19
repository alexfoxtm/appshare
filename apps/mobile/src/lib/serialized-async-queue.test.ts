import { expect, it } from "vite-plus/test";

import { SerializedAsyncQueue } from "./serialized-async-queue";

function deferred<T>() {
  let resolve!: (value: T | PromiseLike<T>) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

it("runs operations one at a time in call order", async () => {
  const queue = new SerializedAsyncQueue();
  const log: string[] = [];
  const first = deferred<void>();
  const second = deferred<void>();

  const firstRun = queue.run(async () => {
    log.push("start 1");
    await first.promise;
    log.push("end 1");
    return "first";
  });
  const secondRun = queue.run(async () => {
    log.push("start 2");
    await second.promise;
    log.push("end 2");
    return "second";
  });

  expect(log).toEqual([]);

  await Promise.resolve();
  expect(log).toEqual(["start 1"]);

  first.resolve();
  await firstRun;
  await Promise.resolve();
  expect(log).toEqual(["start 1", "end 1", "start 2"]);

  second.resolve();
  await secondRun;
  expect(log).toEqual(["start 1", "end 1", "start 2", "end 2"]);
});

it("resolves each run with its own operation's value", async () => {
  const queue = new SerializedAsyncQueue();
  const first = deferred<number>();

  const firstRun = queue.run(() => first.promise);
  const secondRun = queue.run(async () => "second");

  first.resolve(1);

  await expect(firstRun).resolves.toBe(1);
  await expect(secondRun).resolves.toBe("second");
});

it("runs the next operation after one rejects", async () => {
  const queue = new SerializedAsyncQueue();
  const first = deferred<void>();
  const failure = new Error("save failed");

  const firstRun = queue.run(() => first.promise);
  const secondRun = queue.run(async () => "second");

  first.reject(failure);

  await expect(firstRun).rejects.toBe(failure);
  await expect(secondRun).resolves.toBe("second");
});

it("runs a third operation after a rejected one", async () => {
  const queue = new SerializedAsyncQueue();
  const first = deferred<void>();
  const failure = new Error("save failed");

  const firstRun = queue.run(() => first.promise);
  first.reject(failure);
  await expect(firstRun).rejects.toBe(failure);

  await expect(queue.run(async () => "second")).resolves.toBe("second");
  await expect(queue.run(async () => "third")).resolves.toBe("third");
});

it("rejects the caller on a synchronous throw and still runs the next operation", async () => {
  const queue = new SerializedAsyncQueue();
  const failure = new Error("throws before await");

  const firstRun = queue.run(() => {
    throw failure;
  });
  const secondRun = queue.run(async () => "second");

  await expect(firstRun).rejects.toBe(failure);
  await expect(secondRun).resolves.toBe("second");
});

it("holds a later caller behind an earlier pending one that rejects", async () => {
  const queue = new SerializedAsyncQueue();
  const log: string[] = [];
  const first = deferred<void>();
  const failure = new Error("save failed");

  const firstRun = queue.run(async () => {
    log.push("start 1");
    await first.promise;
  });
  let secondStarted = false;
  const secondRun = queue.run(async () => {
    secondStarted = true;
    log.push("start 2");
    return "second";
  });

  expect(secondStarted).toBe(false);

  first.reject(failure);

  await expect(firstRun).rejects.toBe(failure);
  await expect(secondRun).resolves.toBe("second");
  expect(log).toEqual(["start 1", "start 2"]);
});
