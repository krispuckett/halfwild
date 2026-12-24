// JSON-RPC with a program over its stdin and stdout, one message a line. Codex (codex app-server)
// and Antigravity (agy acp) both speak it.
//
//   Program   starts it, asks it things, hears what it says, and notices when it goes away
//   Events    turns what it says into the async iterable an agent's run() answers with
//
// What the program writes to stderr goes in the server's log a line at a time, keys taken out.

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createInterface } from "node:readline";
import type { Readable } from "node:stream";
import { AgentError } from "./agent.ts";
import { clip, log, logError } from "../log.ts";

/** An error the program answered with, or sent. */
export class RpcError extends Error {
  readonly code: number;
  readonly data: unknown;
  constructor(code: number, message: string, data?: unknown) { super(message); this.code = code; this.data = data; }
}

export type ProgramOptions = {
  /** What the log calls it: "codex". */
  name: string;
  command: string;
  args: string[];
  cwd: string;
  /** Everything it gets (env.ts childEnv). Nothing is added. */
  env: Record<string, string>;
  /** Codex leaves "jsonrpc" out of its messages; ACP needs it. */
  version?: boolean;
  /** Something it said without asking: a delta, a finished turn. If this throws, the program is ended and its turns fail. */
  onNotice: (method: string, params: any) => void;
  /**
   * Something it asked, like permission to run a command. Answer it, or throw to refuse. Left
   * out, every question is refused, so a turn can't hang on one.
   */
  onAsk?: (method: string, params: any) => unknown;
  /** It went away by itself: the turns waiting on it have failed. */
  onExit?: (why: AgentError) => void;
};

type Waiting = { resolve: (result: any) => void; reject: (err: Error) => void };

/**
 * Each line of a stream, whole. Only a newline ends one: readline in newer Nodes also breaks at
 * U+2028 and U+2029, which JSON may hold as they are, and both halves of such a message are lost.
 */
export function eachLine(stream: Readable, hear: (line: string) => void) {
  let part: Buffer[] = []; // the line that hasn't ended yet, in the chunks it came in
  const line = () => { const whole = Buffer.concat(part).toString("utf8"); part = []; hear(whole.replace(/\r$/, "")); };
  stream.on("data", (chunk: Buffer) => {
    let from = 0;
    for (let end; (end = chunk.indexOf(0x0a, from)) >= 0; from = end + 1) { part.push(chunk.subarray(from, end)); line(); }
    if (from < chunk.length) part.push(chunk.subarray(from));
  });
  // The last line may have no newline.
  stream.on("end", () => { if (part.length) line(); });
}

export class Program {
  private child: ChildProcessWithoutNullStreams;
  private waiting = new Map<number, Waiting>();
  private next = 1;
  private o: ProgramOptions;
  /** False once it has gone, by itself or because of `end`. Start a new one then. */
  running = true;
  /** Settles when the program itself is no more. After `end` that can take it a moment. */
  over: Promise<void>;

  constructor(options: ProgramOptions) {
    this.o = options;
    this.child = spawn(options.command, options.args, { cwd: options.cwd, env: options.env, stdio: ["pipe", "pipe", "pipe"] });
    this.over = new Promise((resolve) => { this.child.once("exit", () => resolve()).once("error", () => { if (!this.child.pid) resolve(); }); });
    this.child.on("error", (err: NodeJS.ErrnoException) =>
      this.gone(new AgentError(err.code === "ENOENT" ? "not_installed" : "unknown", `${options.name}: ${err.message}`)));
    // "close" comes after the last line it wrote has been read.
    this.child.on("close", (code, signal) => this.gone(new AgentError("unknown", `${options.name} stopped (${signal ?? `exit ${code}`})`)));
    // Writing to one that just went away: "close" says so.
    this.child.stdin.on("error", () => {});
    eachLine(this.child.stdout, (line) => this.hear(line));
    createInterface({ input: this.child.stderr }).on("line", (line) => { if (line.trim()) log(`${options.name}:`, line); });
  }

  private gone(why: AgentError) {
    if (!this.running) return;
    this.running = false;
    for (const w of this.waiting.values()) w.reject(why);
    this.waiting.clear();
    try { this.o.onExit?.(why); } catch (err) { logError(`${this.o.name}: what follows its end failed:`, err); }
  }

  /** Something it said that the agent's module can't take. Only this program ends, never the server. */
  private notice(method: string, params: any) {
    try { this.o.onNotice(method, params); } catch (err) {
      logError(`${this.o.name} said something Halfwild can't read (${clip(method, 100)}), so it was ended:`, err);
      this.end();
    }
  }

  private write(message: object) {
    if (this.running) this.child.stdin.write(JSON.stringify(this.o.version === false ? message : { jsonrpc: "2.0", ...message }) + "\n");
  }

  private hear(line: string) {
    if (!line.trim()) return;
    let m: any;
    try { m = JSON.parse(line); } catch { log(`${this.o.name} wrote a line that isn't JSON:`, clip(line, 500)); return; }
    if (typeof m?.method === "string") {
      if (m.id === undefined) this.notice(m.method, m.params);
      else void this.asked(m.id, m.method, m.params);
      return;
    }
    const w = this.waiting.get(m?.id);
    if (!w) return;
    this.waiting.delete(m.id);
    if (m.error) w.reject(new RpcError(m.error.code, m.error.message ?? "", m.error.data));
    else w.resolve(m.result);
  }

  private async asked(id: string | number, method: string, params: any) {
    try {
      if (!this.o.onAsk) throw new Error("Halfwild doesn't answer that.");
      this.write({ id, result: (await this.o.onAsk(method, params)) ?? {} });
    } catch (err) {
      this.write({ id, error: { code: -32601, message: (err as Error).message } });
    }
  }

  /** Asks, and waits for the answer. With `ms`, gives up after that long. */
  ask<T = any>(method: string, params: object = {}, ms?: number): Promise<T> {
    if (!this.running) return Promise.reject(new AgentError("unknown", `${this.o.name} isn't running`));
    const id = this.next++;
    return new Promise<T>((resolve, reject) => {
      const timer = ms === undefined ? undefined : setTimeout(() => {
        this.waiting.delete(id);
        reject(new AgentError("unknown", `${this.o.name} didn't answer ${method} in ${ms} ms`));
      }, ms);
      const settle = <A>(then: (a: A) => void) => (a: A) => { clearTimeout(timer); then(a); };
      this.waiting.set(id, { resolve: settle(resolve), reject: settle(reject) });
      this.write({ id, method, params });
    });
  }

  /** Says something that needs no answer. */
  tell(method: string, params: object = {}) { this.write({ method, params }); }

  /** Ends it unless `done` settles first: a program that was asked to stop gets this long to let go. */
  async endUnless(done: Promise<unknown>, ms = 4000) {
    let timer: NodeJS.Timeout | undefined;
    const late = new Promise<"late">((resolve) => { timer = setTimeout(() => resolve("late"), ms); });
    const first = await Promise.race([done.then(() => "done", () => "done"), late]);
    clearTimeout(timer);
    if (first === "late") { log(`${this.o.name} didn't let go in ${ms} ms, so it was ended.`); this.end(); }
  }

  /** Ends it, by force after 2 seconds. */
  end() {
    if (!this.running) return;
    this.gone(new AgentError("unknown", `${this.o.name} was ended`));
    this.child.kill();
    const timer = setTimeout(() => this.child.kill("SIGKILL"), 2000);
    timer.unref();
    this.child.once("close", () => clearTimeout(timer));
  }
}

/** A line of events that one side adds to and the other reads: `for await (const e of events)`. */
export class Events<T> implements AsyncIterable<T> {
  private ready: T[] = [];
  private over?: { error?: unknown };
  private wake?: () => void;

  add(event: T) { if (!this.over) { this.ready.push(event); this.wake?.(); } }
  /** No more events: the reader finishes what's there, then ends, or throws `error`. */
  end(error?: unknown) { if (!this.over) { this.over = { error }; this.wake?.(); } }

  async *[Symbol.asyncIterator](): AsyncGenerator<T> {
    for (;;) {
      if (this.ready.length) { yield this.ready.shift()!; continue; }
      if (this.over) { if (this.over.error !== undefined) throw this.over.error; return; }
      await new Promise<void>((resolve) => { this.wake = resolve; });
      this.wake = undefined;
    }
  }
}
