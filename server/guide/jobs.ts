// Long jobs: downloads, installs and builds. Each runs by itself with its output in a file, so a
// person sees its progress, a coding agent can hand back after a minute and look again, and a
// window that closed can find the job where it is. Nothing else is remembered between runs.

import { spawn, spawnSync } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { serverDir } from "../config.ts";

export const root = join(serverDir, "..");
/** This Mac's own copies of tools, and the jobs under way. Git leaves it out. */
export const tools = join(root, ".tools");
const folder = join(tools, "jobs");
const path = (name: string, kind: string) => join(folder, `${name}.${kind}`);
const mine = new Set<string>();
/** The big ones. Nobody should have to start 8 GB again, so these go on when the guide is stopped. */
const DOWNLOADS = ["ios", "metal", "claude-parts"];

export type State = { state: "none" | "running" | "done" | "failed"; log: string; code?: number };

/**
 * Still this job's own process. After a restart its number may be anyone's, so its command line has to name the job.
 * Two answers say nothing yet, so the job counts as going and is asked about again: none at all, when Control-C or a
 * closed window ended ps too, and "(sh)", when a busy Mac is still starting the job and ps can't read its command line.
 */
const alive = (pid: number, name: string) => {
  const { status, stdout } = spawnSync("ps", ["-ww", "-o", "command=", "-p", String(pid)], { encoding: "utf8" });
  return status === null || /^\(.+\)\s*$/.test(stdout) || stdout.includes(path(name, "exit"));
};
const text = (file: string) => { try { return readFileSync(file, "utf8"); } catch { return ""; } };

/** The end of a job's output, with the lines a progress bar wrote over kept apart. */
export const output = (name: string) => text(path(name, "log")).slice(-20_000).replace(/\r/g, "\n");
export const logPath = (name: string) => path(name, "log");

export function look(name: string): State {
  const pid = Number(text(path(name, "pid")));
  // Whether it's going is asked first: it may end between the two looks, and its answer is written before it goes.
  const going = Boolean(pid) && !text(path(name, "exit")) && alive(pid, name);
  const exit = text(path(name, "exit")).trim();
  const log = output(name);
  if (exit) return { state: exit === "0" ? "done" : "failed", log, code: Number(exit) };
  // Started and gone with no answer: the Mac was restarted, or it was ended.
  return { state: going ? "running" : "none", log };
}

/** How long a finished job still counts, for whoever comes back to it. So does a note that's only for the next few commands. */
const FRESH = 30 * 60_000;
const isFresh = (name: string, kind = "exit") => Date.now() - statSync(path(name, kind)).mtimeMs < FRESH;

/** Starts it, unless it's running or has just been done. Answers whether it did. */
export function start(name: string, command: string[], options: { cwd?: string; env?: NodeJS.ProcessEnv } = {}): boolean {
  const { state } = look(name);
  if (state === "running" || (state === "done" && isFresh(name))) return false;
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  forget(name);
  const log = openSync(path(name, "log"), "w", 0o600);
  // sh writes the answer down, so it's there even when nobody was waiting for it.
  const child = spawn("/bin/sh", ["-c", '"$@"; code=$?; echo $code > "$0.part" && mv "$0.part" "$0"', path(name, "exit"), ...command], {
    cwd: options.cwd ?? root, env: options.env ?? process.env, detached: true, stdio: ["ignore", log, log],
  });
  closeSync(log);
  writeFileSync(path(name, "pid"), String(child.pid));
  if (!DOWNLOADS.includes(name)) mine.add(name);
  child.unref();
  return true;
}

/** It failed since a coding agent's last command, which hasn't heard why. For a person it starts over. */
export const justFailed = (name: string) => !perRun && look(name).state === "failed" && isFresh(name);

/** A big download is under way, and stays that way when this run ends. */
export const downloading = () => DOWNLOADS.some((name) => look(name).state === "running");

export function forget(name: string) { for (const kind of ["exit", "pid", "log"]) rmSync(path(name, kind), { force: true }); mine.delete(name); }

/** Ends the jobs this run started, and what they started, apart from big downloads. For Control-C and a closed window. */
export function endMine() {
  for (const name of mine) {
    const pid = Number(text(path(name, "pid")));
    if (pid && look(name).state === "running") { try { process.kill(-pid, "SIGTERM"); } catch { /* it's gone */ } }
  }
  mine.clear();
}

/** Notes that something is done, as long as `what` stays the same. */
export function note(name: string, what: string) { mkdirSync(folder, { recursive: true, mode: 0o700 }); writeFileSync(path(name, "note"), what); }
export const noted = (name: string, what: string) => text(path(name, "note")) === what;
/** The same, for something that was done just now. */
export const justNoted = (name: string, what: string) => noted(name, what) && isFresh(name, "note");
/** The same, for a note that has more in front of `what`. */
export const noteEnds = (name: string, what: string) => text(path(name, "note")).endsWith(what);
/** What a note says, or "". */
export const noteText = (name: string) => text(path(name, "note"));
export const hasNote = (name: string) => existsSync(path(name, "note"));
export const forgetNote = (name: string) => rmSync(path(name, "note"), { force: true });

/** When this wait began. A coding agent comes back to the same one again and again, so it's kept for an hour. */
export function since(name: string): number {
  const at = Number(text(path(name, "note")));
  if (at && Date.now() - at < 60 * 60_000) return at;
  note(name, String(Date.now()));
  return Date.now();
}

const opened = new Set<string>();
let perRun = false;
/** A person's own run opens things afresh. A coding agent's many short runs share what's open. */
export function forPerson() { perRun = true; }

/** True the first time: in this run for a person, or in a while for a coding agent that keeps looking. */
export function once(name: string, minutes = 15): boolean {
  if (perRun) return !opened.has(name) && Boolean(opened.add(name));
  const mark = path(name, "once");
  if (existsSync(mark) && Date.now() - statSync(mark).mtimeMs < minutes * 60_000) return false;
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  writeFileSync(mark, "");
  return true;
}
