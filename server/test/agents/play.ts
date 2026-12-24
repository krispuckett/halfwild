// Plays a fixture back in place of a real agent: a program over stdio, a model's HTTP API, or an
// SDK. No key, no account, no cost, and everything between the wire and the phone is real.
//
// A fixture is a .jsonl file in test/fixtures/agents/<agent>/<case>.jsonl. Its first line says
// where it came from:
//   {"made": "from published types", "of": "codex app-server 0.179.0"}
// Every line after it is one step, in order:
//   {"on": "turn/start"}                    wait for this: a JSON-RPC method, "POST /v1/responses", "query"
//   {"answer": {...}}                       answer it (JSON-RPC: the result; HTTP: {"status", "body"}).
//                                           "to": "session/prompt" answers an earlier one instead
//   {"refuse": {"code": -1, "message": ""}} answer it with a JSON-RPC error
//   {"say": {...}}                          a JSON-RPC notification, one SSE event, one SDK message
//   {"ask": {"method": "", "params": {}}}   a program asks Halfwild something, and waits for the answer
//   {"tool": "todo_add", "with": {...}}     call one of Halfwild's tools over MCP, as a real program does
//   {"stderr": "words"}                     a line on stderr
//   {"wait": 50}                            milliseconds
//   {"exit": 1}                             the program dies, the connection drops, the SDK throws
//   {"next": "start"}                       what follows is for the next time the program starts
//
//   standIn(path)   a real program (stand-in.ts) that plays it over stdio
//   playHTTP(path)  a server on this Mac that plays it to whoever calls
//   playSDK(path)   a stand-in for an SDK's query()

import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";
import { onStop } from "../../agents/agent.ts";
import { tempFolder } from "../../temp.ts";
import type { Given } from "./suite.ts";

export type Step = {
  on?: string; answer?: any; refuse?: any; to?: string; say?: any; ask?: { method: string; params?: any };
  tool?: string; with?: object; stderr?: string; wait?: number; exit?: number | string; next?: "start";
};

export const fixturePath = (agent: string, name: string) => join(import.meta.dirname, "..", "fixtures", "agents", agent, `${name}.jsonl`);
export const hasFixture = (agent: string, name: string) => existsSync(fixturePath(agent, name));

export function readFixture(path: string): Step[] {
  const [head, ...steps] = readFileSync(path, "utf8").split("\n").filter((l) => l.trim()).map((l, i) => {
    try { return JSON.parse(l); } catch { throw new Error(`${path}, line ${i + 1}: that isn't JSON.`); }
  });
  if (typeof head?.made !== "string") throw new Error(`${path}: the first line says where it came from, like {"made": "from published types", "of": "..."}.`);
  return steps;
}

/** The steps cut into parts, each starting at a step `starts` picks. Any before the first are left out. */
export function parts(steps: Step[], starts: (s: Step) => boolean): Step[][] {
  const out: Step[][] = [];
  for (const s of steps) if (starts(s)) out.push([s]); else out.at(-1)?.push(s);
  return out;
}

export const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/** Finds Halfwild's tool endpoint in whatever the agent was handed, the way it was handed. */
export function toolAddress(...given: unknown[]): { url: string; token: string } {
  const all = JSON.stringify(given);
  const url = all.match(/http:\/\/127\.0\.0\.1:\d+\/mcp/)?.[0];
  const token = all.match(/halfwild_[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/)?.[0];
  if (!url || !token) throw new Error("The agent was never told where Halfwild's tools are.");
  return { url, token };
}

/** Calls one of Halfwild's tools as an MCP client does: hello, the list, then the call. */
export async function callTool(at: { url: string; token: string }, name: string, args: object = {}): Promise<string> {
  let id = 0;
  const rpc = async (method: string, params?: object) => {
    const res = await fetch(at.url, {
      method: "POST", headers: { authorization: `Bearer ${at.token}`, "content-type": "application/json", accept: "application/json, text/event-stream" },
      body: JSON.stringify({ jsonrpc: "2.0", ...(method.startsWith("notifications/") ? {} : { id: ++id }), method, params }),
    });
    const text = await res.text();
    return text ? JSON.parse(text).result : undefined;
  };
  await rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "stand-in", version: "1" } });
  await rpc("notifications/initialized");
  const { tools } = await rpc("tools/list");
  if (!tools.some((t: any) => t.name === name)) return `No tool called ${name}`;
  return (await rpc("tools/call", { name, arguments: args })).content[0].text;
}

// MARK: A program

export type Started = { args: string[]; env: Record<string, string>; cwd: string };

/**
 * A program on disk that plays the fixture over stdio, whatever arguments it's started with. Give
 * `command` to the agent as config.json's `agent.command` would.
 */
export function standIn(path: string): { command: string; starts: () => Started[]; heard: () => any[]; given: () => Given; turns: (method: string) => string[] } {
  const folder = tempFolder("halfwild stand-in");
  const command = join(folder, "program");
  const heardFile = join(folder, "heard.jsonl");
  const quote = (s: string) => `'${s.replaceAll("'", `'\\''`)}'`;
  writeFileSync(heardFile, "");
  writeFileSync(command, `#!/bin/sh\nexec ${quote(process.execPath)} --no-warnings ${quote(join(import.meta.dirname, "stand-in.ts"))} ${quote(path)} ${quote(heardFile)} "$@"\n`);
  chmodSync(command, 0o755);
  const all = () => readFileSync(heardFile, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
  return {
    command,
    starts: () => all().flatMap((m) => (m.started ? [m.started] : [])),
    heard: () => all().filter((m) => !m.started),
    /** What it was started with last, and everything it was told, for the suite's folder rules. */
    given() {
      const { args, env, cwd } = all().findLast((m) => m.started)!.started as Started;
      return { where: cwd, env, rest: JSON.stringify([args, all().filter((m) => !m.started)]) };
    },
    /** Everything it was sent, cut after each `method`, so each part is what one turn sent. */
    turns(method) {
      const out: string[] = [];
      let part: any[] = [];
      for (const m of all().filter((x) => !x.started)) {
        part.push(m);
        if (m.method === method) { out.push(JSON.stringify(part)); part = []; }
      }
      return out;
    },
  };
}

// MARK: A model's API

/** Answers each call with the part of the fixture that starts with its `on`. `calls` is what came, headers and all. */
export async function playHTTP(path: string) {
  const waiting = parts(readFixture(path), (s) => s.on !== undefined);
  const calls: { call: string; headers: Record<string, any>; body: string }[] = [];
  const server = createServer(async (req, res) => {
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    const call = `${req.method} ${req.url}`;
    const body = Buffer.concat(chunks).toString("utf8");
    calls.push({ call, headers: req.headers, body });
    const at = waiting.findIndex(([first]) => first.on === call);
    if (at < 0) { res.writeHead(500).end(`The fixture has no more "${call}".`); return; }
    const [, ...steps] = waiting.splice(at, 1)[0];
    for (const s of steps) {
      if (res.destroyed) return;
      if (s.wait) await pause(s.wait);
      if (s.answer) { res.writeHead(s.answer.status ?? 200, { "content-type": "application/json", ...s.answer.headers }); res.end(JSON.stringify(s.answer.body ?? {})); return; }
      if (s.say) {
        if (!res.headersSent) res.writeHead(200, { "content-type": "text/event-stream" });
        res.write(`${s.say.type ? `event: ${s.say.type}\n` : ""}data: ${typeof s.say === "string" ? s.say : JSON.stringify(s.say)}\n\n`);
      }
      if (s.exit !== undefined) { res.destroy(); return; }
    }
    res.end();
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    base: `http://127.0.0.1:${(server.address() as AddressInfo).port}`,
    calls,
    close: () => { server.close(); server.closeAllConnections(); },
  };
}

// MARK: An SDK

/** A query() that plays the fixture's messages, one part for each `{"on": "query"}`. `asked` is what each call was given. */
export function playSDK(path: string) {
  const waiting = parts(readFixture(path), (s) => s.on === "query");
  const asked: { content: any[]; options: Record<string, any> }[] = [];
  async function* query({ prompt, options }: { prompt: AsyncIterable<any>; options: Record<string, any> }): AsyncGenerator<any> {
    const content: any[] = [];
    for await (const m of prompt) content.push(...m.message.content);
    asked.push({ content, options });
    const signal: AbortSignal = options.abortController.signal;
    const stopped = () => { if (signal.aborted) throw Object.assign(new Error("Claude Code process aborted by user"), { name: "AbortError" }); };
    const [, ...steps] = waiting.shift() ?? [];
    for (const s of steps) {
      stopped();
      if (s.wait) await new Promise<void>((resolve) => { const t = setTimeout(resolve, s.wait); onStop(signal, () => { clearTimeout(t); resolve(); }); });
      stopped();
      if (s.tool) await callTool(toolAddress(options.mcpServers), s.tool, s.with);
      if (s.exit !== undefined) throw new Error(typeof s.exit === "string" ? s.exit : `Claude Code process exited with code ${s.exit}`);
      if (s.say) yield s.say;
    }
  }
  return { query, asked };
}
