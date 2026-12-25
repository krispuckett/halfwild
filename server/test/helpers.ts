// Shared by the tests: a throwaway server folder, a server on the fake model, and an SSE reader.
import { writeFileSync, copyFileSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { spawn, type ChildProcess } from "node:child_process";
import { createServer } from "node:net";
import { randomBytes } from "node:crypto";
import { tempFolder } from "../temp.ts";

export const serverDir = join(import.meta.dirname, "..");

/** A new empty folder, gone when the test file ends, whether its tests passed or not. */
export const temp = (name: string) => tempFolder(name);

// Server code a test imports reads and writes in HALFWILD_HOME, fixed when config.ts first loads.
// Every test file imports this first, so that folder is a throwaway one with its own persona.md, and the
// tests pass in a fresh clone (no persona.md yet) and never touch the real server/ folder.
if (!process.env.HALFWILD_HOME) {
  process.env.HALFWILD_HOME = temp("halfwild tests");
  copyFileSync(join(serverDir, "persona.example.md"), join(process.env.HALFWILD_HOME, "persona.md"));
}

// The tests pick their own models, so one set in the shell stays out of them. So does the folder
// ./halfwild verify was run from, which changes how the server names its commands.
delete process.env.HALFWILD_MODEL;
delete process.env.HALFWILD_HERE;

/** Holds a port on this computer, any free one with 0. Undefined when it's taken. */
function hold(port: number): Promise<{ port: number; free: () => Promise<void> } | undefined> {
  return new Promise((resolve) => {
    const probe = createServer().once("error", () => resolve(undefined)).unref();
    probe.listen(port, "127.0.0.1", () => resolve({
      port: (probe.address() as { port: number }).port,
      free: () => new Promise((done) => probe.close(() => done())),
    }));
  });
}

/** A free port with the one after it free too: the server listens on both. Any the computer hands out with 0. */
export async function freePair(from = 0): Promise<number | undefined> {
  const one = await hold(from);
  const two = one && await hold(one.port + 1);
  await Promise.all([one?.free(), two?.free()]);
  return two && one.port;
}

/**
 * Ten ports for one server, that no other test has, in this run or another. They're its own for as
 * long as the last one is held, which is until `free` or the end of the test file. The computer
 * itself never hands out ports this low.
 */
export async function somePorts(): Promise<{ first: number; free: () => Promise<void> }> {
  for (;;) {
    const first = 20_000 + 10 * Math.floor(Math.random() * 900);
    const last = await hold(first + 9);
    if (last && await freePair(first)) return { first, free: last.free };
    await last?.free();
  }
}

/**
 * A new empty server folder (HALFWILD_HOME) with a config.json and persona.md, set to `host`.
 * `token` is the Mac's own key, which every call takes.
 */
export async function makeHome(extra: { port?: unknown; [more: string]: unknown } = {}): Promise<{ home: string; port: number; token: string }> {
  const home = temp("halfwild test");
  const port = Number(extra.port) || (await somePorts()).first;
  const token = randomBytes(32).toString("hex");
  writeFileSync(join(home, "config.json"), JSON.stringify({ name: "Halfwild", scheme: "halfwild", model: "fake", port, host: `tunnel.example.com`, macToken: token, ...extra }));
  copyFileSync(join(serverDir, "persona.example.md"), join(home, "persona.md"));
  return { home, port, token };
}

export type Running = { base: string; home: string; token: string; child: ChildProcess; log: () => string; stop: () => Promise<void> };

/** Starts server.ts on the fake model in its own folder, and waits until it listens. `extra` goes into config.json. */
export const startServer = async (extra: Parameters<typeof makeHome>[0] = {}): Promise<Running> => startIn(await makeHome(extra));

/** Starts server.ts in a folder that's already there, like one that ran before. `env` goes on top of its environment, and `under` is a command that runs it. */
export async function startIn({ home, port, token }: { home: string; port: number; token: string }, env: NodeJS.ProcessEnv = {}, under: string[] = []): Promise<Running> {
  const [command, ...args] = [...under, process.execPath, "--no-warnings", "server.ts"];
  const child = spawn(command, args, {
    cwd: serverDir,
    env: { ...process.env, HALFWILD_HOME: home, HALFWILD_MODEL: "fake", HALFWILD_PACE: "25", ANTHROPIC_API_KEY: "", ...env },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let out = "";
  child.stdout!.on("data", (c) => (out += c));
  child.stderr!.on("data", (c) => (out += c));
  await new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("The server didn't start:\n" + out)), 10_000);
    const check = () => { if (out.includes("is listening")) { clearTimeout(timer); resolve(); } };
    child.stdout!.on("data", check);
    child.on("exit", () => reject(new Error("The server stopped:\n" + out)));
  });
  return {
    base: `http://127.0.0.1:${port}/app/v1/`,
    home,
    token,
    child,
    log: () => out,
    stop: () => new Promise((resolve) => { child.removeAllListeners("exit"); child.once("exit", () => resolve()); child.kill(); }),
  };
}

export type Event = { event: string; data: any };

/** Calls a JSON route. */
export async function call(s: Running, method: string, path: string, body?: object, token = s.token) {
  const res = await fetch(s.base + path, {
    method,
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text ? JSON.parse(text) : null };
}

/** Sends a message and reads its whole event stream. `onEvent` sees each event as it comes. */
export const send = (s: Running, threadId: string, body: object, onEvent?: (e: Event) => void, token = s.token) =>
  stream(s, `threads/${threadId}/messages`, body, onEvent, token);

/** Any call that answers with a stream. With "" for the token, no Authorization header goes. */
export async function stream(s: Running, path: string, body: object, onEvent?: (e: Event) => void, token = s.token): Promise<Event[]> {
  const res = await fetch(s.base + path, {
    method: "POST",
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json", accept: "text/event-stream" },
    body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`${path} answered ${res.status}: ${await res.text()}`);
  const events: Event[] = [];
  let buffer = "";
  const decoder = new TextDecoder();
  for await (const chunk of res.body as any) {
    buffer += decoder.decode(chunk, { stream: true });
    let end;
    while ((end = buffer.indexOf("\n\n")) >= 0) {
      const block = buffer.slice(0, end);
      buffer = buffer.slice(end + 2);
      const event = block.match(/^event: (.*)$/m)?.[1];
      const data = block.match(/^data: (.*)$/m)?.[1];
      if (event && data) {
        const e = { event, data: JSON.parse(data) };
        events.push(e);
        onEvent?.(e);
      }
    }
  }
  return events;
}

export const names = (events: Event[]) => events.map((e) => e.event).filter((n, i, all) => n !== "delta" || all[i - 1] !== "delta");
export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** A file from test/fixtures, as base64 (or its bytes with `raw`). */
export function fixture(name: string): string;
export function fixture(name: string, raw: true): Buffer;
export function fixture(name: string, raw?: true): string | Buffer {
  const bytes = readFileSync(join(import.meta.dirname, "fixtures", name));
  return raw ? bytes : bytes.toString("base64");
}
