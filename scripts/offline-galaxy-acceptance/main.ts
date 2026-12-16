#!/usr/bin/env node
// @effect-diagnostics nodeBuiltinImport:off globalConsole:off - An offline one-shot checker; synchronous Node APIs keep it small.
import * as NodeFS from "node:fs";
import NodeProcess from "node:process";

import {
  checkLog,
  DEFAULT_WINDOW_MS,
  renderReport,
  type Phase,
  type PhaseKind,
} from "./checker.ts";
import { parseClock, parseLog } from "./log.ts";

const USAGE = [
  "usage: node scripts/offline-galaxy-acceptance/main.ts <phone.log> [phases] [--json]",
  "  --stop <start>-<end>      deliberate Stop phase, expects control withdrawal USER_ACTION",
  "  --overload <start>-<end>  deliberate sustained-overload phase, expects sync loss FEEDER_BACKLOG",
  "  --window <seconds>        P0 correlation window after a backlog loss (default 5)",
  "  times are HH:MM:SS or HH:MM:SS.mmm on the log's day",
].join("\n");

interface Options {
  readonly file: string | undefined;
  readonly phases: readonly Phase[];
  readonly windowMs: number;
  readonly json: boolean;
}

function parseRange(kind: PhaseKind, value: string): Phase {
  const parts = value.split("-");
  if (parts.length !== 2) throw new Error(`A ${kind} phase needs <start>-<end>, got '${value}'.`);
  return { kind, start: parseClock(parts[0] ?? ""), end: parseClock(parts[1] ?? "") };
}

function parseArgs(argv: readonly string[]): Options {
  const phases: Phase[] = [];
  let file: string | undefined;
  let windowMs = DEFAULT_WINDOW_MS;
  let json = false;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index] ?? "";
    if (arg === "--json") {
      json = true;
    } else if (arg === "--stop" || arg === "--overload") {
      phases.push(parseRange(arg === "--stop" ? "stop" : "overload", argv[index + 1] ?? ""));
      index += 1;
    } else if (arg === "--window") {
      const seconds = Number(argv[index + 1]);
      if (!Number.isFinite(seconds) || seconds <= 0)
        throw new Error("--window needs a positive number of seconds.");
      windowMs = seconds * 1000;
      index += 1;
    } else if (arg.startsWith("--")) {
      throw new Error(`Unknown option '${arg}'.`);
    } else if (file === undefined) {
      file = arg;
    } else {
      throw new Error(`Unexpected extra argument '${arg}'.`);
    }
  }
  return { file, phases, windowMs, json };
}

function run(argv: readonly string[]): number {
  const options = parseArgs(argv);
  if (options.file === undefined) throw new Error("A saved phone log is required.");
  const log = parseLog(NodeFS.readFileSync(options.file, "utf8"));
  const report = checkLog(log, options.phases, options.windowMs);
  console.log(options.json ? JSON.stringify(report, null, 2) : renderReport(report));
  if (report.verdict === "fixed") return 0;
  return report.verdict === "still-broken" ? 1 : 2;
}

try {
  NodeProcess.exitCode = run(NodeProcess.argv.slice(2));
} catch (error) {
  console.error(error instanceof Error ? error.message : "The checker failed.");
  console.error(USAGE);
  NodeProcess.exitCode = 3;
}
