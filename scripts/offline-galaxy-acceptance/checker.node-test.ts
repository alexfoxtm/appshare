import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import * as path from "node:path";
import test from "node:test";

import { checkLog, renderReport, type Phase } from "./checker.ts";
import { parseClock, parseLog } from "./log.ts";
import { CONTROL_STOP_LABELS, DECODER_LOSS_LABELS } from "./markers.ts";

function fixturePath(name: string): string {
  return path.join(import.meta.dirname, "fixtures", name);
}

function fixture(name: string): string {
  return readFileSync(fixturePath(name), "utf8");
}

function clock(value: string): number {
  return parseClock(value);
}

function phase(kind: Phase["kind"], start: string, end: string): Phase {
  return { kind, start: clock(start), end: clock(end) };
}

function check(name: string, phases: readonly Phase[] = [], windowMs?: number) {
  return checkLog(parseLog(fixture(name)), phases, windowMs);
}

test("an evidenced Stop and overload with no decoder stop is fixed for this run", () => {
  const report = check("fixed.logcat", [
    phase("stop", "21:17:35", "21:17:45"),
    phase("overload", "21:18:05", "21:18:15"),
  ]);
  assert.equal(report.verdict, "fixed");
  assert.deepEqual(report.reasons, []);
  assert.deepEqual(
    report.phases.map((finding) => finding.evidencedAt !== null),
    [true, true],
  );
});

test("a decoder stop right after a backlog loss is still broken and prints both times", () => {
  const report = check("still-broken.logcat");
  assert.equal(report.verdict, "still-broken");
  assert.equal(report.decoderStops.length, 1);
  assert.equal(report.decoderStops[0]?.gapMs, 3);
  const text = renderReport(report);
  assert.match(text, /21:24:31\.999/);
  assert.match(text, /21:24:32\.002/);
  assert.match(text, /gap 0\.003s/);
});

test("a decoder stop inside a marked overload phase is an expected stop", () => {
  const report = check("overload-stop.logcat", [phase("overload", "21:35:00", "21:35:30")]);
  assert.equal(report.verdict, "fixed");
  assert.equal(report.decoderStops.length, 0);
});

test("an empty log is not tested", () => {
  const report = check("empty.logcat", [phase("stop", "21:00:00", "21:00:10")]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("empty-log"));
});

test("a log with no marker lines is not tested", () => {
  const report = check("no-markers.logcat", [phase("stop", "21:17:25", "21:17:35")]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("no-marker-lines"));
});

test("a log that ends before a marked phase is not tested", () => {
  const report = check("truncated.logcat", [
    phase("stop", "21:17:35", "21:17:45"),
    phase("overload", "21:18:05", "21:18:15"),
  ]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("log-ends-before-a-marked-phase"));
});

test("a marked phase without its marker is not tested", () => {
  const report = check("missing-step.logcat", [phase("stop", "21:19:00", "21:19:10")]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("marked-phase-not-evidenced"));
});

test("a label outside the current vocabulary is not tested and never echoed", () => {
  const report = check("old-build.logcat", [phase("stop", "21:20:00", "21:20:10")]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("unrecognized-marker-label"));
  assert.equal(report.unknownControlStopLabels, 1);
  const text = renderReport(report) + JSON.stringify(report);
  assert.ok(!text.includes("SURFACE_LOSS_SUPERSEDED"));
});

test("extra detail fields after a label are accepted and not required", () => {
  const report = check("feed-detail.logcat", [
    phase("overload", "21:20:55", "21:21:02"),
    phase("stop", "21:21:01", "21:21:05"),
  ]);
  assert.equal(report.verdict, "fixed");
  assert.deepEqual(report.backlogLosses, [clock("21:21:00")]);
});

test("payload-bearing text after a label never reaches the output", () => {
  const report = check("payload-bearing.logcat");
  assert.equal(report.verdict, "still-broken");
  const text = renderReport(report) + JSON.stringify(report);
  assert.ok(!text.includes("Secret"));
  assert.ok(!text.includes("10.0.0.5"));
});

test("a log that crosses midnight keeps phases on the right day", () => {
  const report = check("midnight.logcat", [
    phase("stop", "23:59:45", "23:59:55"),
    phase("overload", "00:00:00", "00:00:08"),
  ]);
  assert.equal(report.verdict, "fixed");
});

test("a cut-off last line is not tested", () => {
  const report = check("malformed-tail.logcat", [phase("stop", "21:22:55", "21:23:00")]);
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("malformed-last-line"));
});

test("the -v time format is read", () => {
  const log = parseLog(
    [
      "12-15 21:26:00.000 I/AppShareHevc( 1234): sync loss FEEDER_BACKLOG",
      "12-15 21:26:01.000 I/AppShareMirror( 1234): control withdrawal USER_ACTION",
    ].join("\n"),
  );
  assert.equal(log.markers.length, 2);
  const report = checkLog(log, [
    phase("overload", "21:25:55", "21:26:00"),
    phase("stop", "21:26:00", "21:26:01"),
  ]);
  assert.equal(report.verdict, "fixed");
});

test("markers without phases are not tested", () => {
  const report = check("fixed.logcat");
  assert.equal(report.verdict, "not-tested");
  assert.ok(report.reasons.includes("no-expected-phases-given"));
});

test("the correlation window names the backlog loss, it does not decide the verdict", () => {
  const log = parseLog(
    [
      "12-15 21:30:00.000  1234  5678 I AppShareHevc: sync loss FEEDER_BACKLOG",
      "12-15 21:30:06.000  1234  5678 I AppShareMirror: control withdrawal DECODER_LOSS",
    ].join("\n"),
  );
  const tight = checkLog(log, [], 5_000);
  assert.equal(tight.verdict, "still-broken");
  assert.equal(tight.decoderStops[0]?.backlogAt, null);
  const wide = checkLog(log, [], 10_000);
  assert.equal(wide.decoderStops[0]?.gapMs, 6_000);
});

test("the marker vocabulary matches the Android enums", (context) => {
  const source = path.join(
    import.meta.dirname,
    "../../apps/mobile/modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror",
  );
  const sessionPath = path.join(source, "MirrorSession.kt");
  const decoderPath = path.join(source, "MirrorHevcDecoder.kt");
  if (!existsSync(sessionPath) || !existsSync(decoderPath)) {
    context.skip("Android mirror source is not present");
    return;
  }
  const session = readFileSync(sessionPath, "utf8");
  const decoder = readFileSync(decoderPath, "utf8");
  assert.deepEqual(enumLabels(session, "ControlStopReason"), [...CONTROL_STOP_LABELS]);
  assert.deepEqual(enumLabels(decoder, "DecoderLossReason"), [...DECODER_LOSS_LABELS]);
  assert.ok(session.includes('"control withdrawal $label"'));
  assert.ok(decoder.includes('"sync loss $label"'));
  assert.ok(session.includes('"AppShareMirror"'));
  assert.ok(decoder.includes('"AppShareHevc"'));
});

function enumLabels(source: string, name: string): string[] {
  const body = new RegExp(`enum class ${name}\\([^)]*\\)[^{]*\\{([\\s\\S]*?)\\n\\}`).exec(
    source,
  )?.[1];
  if (body === undefined) return [];
  return [...body.matchAll(/([A-Z][A-Z0-9_]*)\(\s*"/g)].map((match) => match[1] ?? "");
}

test("the command exits 0 fixed, 1 still broken, 2 not tested and 3 for bad arguments", () => {
  const main = path.join(import.meta.dirname, "main.ts");
  const run = (args: readonly string[]): number => {
    try {
      execFileSync(process.execPath, [main, ...args], { encoding: "utf8" });
      return 0;
    } catch (error) {
      return (error as { status?: number }).status ?? -1;
    }
  };
  assert.equal(
    run([
      fixturePath("fixed.logcat"),
      "--stop",
      "21:17:35-21:17:45",
      "--overload",
      "21:18:05-21:18:15",
    ]),
    0,
  );
  assert.equal(run([fixturePath("still-broken.logcat")]), 1);
  assert.equal(run([fixturePath("fixed.logcat")]), 2);
  assert.equal(run([fixturePath("fixed.logcat"), "--bogus"]), 3);
});
