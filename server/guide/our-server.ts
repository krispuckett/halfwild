// The agent's server as the guide sees it: is it up, start it, start it again after a change, and
// the calls only this Mac may make (CONTRACT.md, Connect).

import { spawn } from "node:child_process";
import { chmodSync, closeSync, copyFileSync, existsSync, mkdirSync, openSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { createServer } from "node:net";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { file, httpsPort, isLocalHost, loadConfig, newToken, pairingHost, serverDir, changeConfig, type AgentSettings, type Config } from "../config.ts";
import { clip } from "../log.ts";
import { pace, sleep } from "./front.ts";
import { KEY_NAMES } from "./choices.ts";
import { tools } from "./jobs.ts";
import { halfwild, run } from "./this-mac.ts";

const key = () => loadConfig().macToken ?? loadConfig().token ?? "";
const url = (path: string) => `http://127.0.0.1:${loadConfig().port}/app/v1/${path}`;

/** `code` is the mark of the code it started with (code.ts). A server from before that has none. */
export type Health = { name: string; model: string; code?: string; agent?: { id: string; label: string; state: string; auth?: string; access?: string; problem?: { code: string; message: string } | null } };

/** GET health. Nothing when nobody answers, or when whoever does isn't ours. */
export async function health(host?: string): Promise<Health | undefined> {
  try {
    const res = await fetch(host ? `https://${host}/app/v1/health` : url("health"), { headers: { authorization: `Bearer ${key()}` }, signal: AbortSignal.timeout(host ? 10_000 : 3000) });
    return res.ok ? ((await res.json()) as Health) : undefined;
  } catch { return undefined; }
}

export async function call<T>(method: string, path: string): Promise<T> {
  const res = await fetch(url(path), {
    method, headers: { authorization: `Bearer ${key()}`, "content-type": "application/json" }, body: method === "POST" ? "{}" : undefined, signal: AbortSignal.timeout(10_000),
  });
  if (!res.ok) throw new Error(`${path} answered ${res.status}`);
  return (await res.json()) as T;
}

// MARK: Ports

const isFree = (port: number) => new Promise<boolean>((resolve) => {
  const probe = createServer().once("error", () => resolve(false));
  probe.listen(port, "127.0.0.1", () => probe.close(() => resolve(true)));
});

/** The first port from here up that's free, with the one after it, which the simulator uses. The tests start somewhere of their own with HALFWILD_FIRST_PORT. */
export async function freePort(from = Number(process.env.HALFWILD_FIRST_PORT) || 8787): Promise<number> {
  for (let port = from; port < from + 200; port += 2) if ((await isFree(port)) && (await isFree(port + 1))) return port;
  return from;
}

// MARK: Up and down

/** It runs by itself, and starts when the person logs in. */
export const inBackground = async () => (await run("launchctl", ["print", `gui/${process.getuid?.() ?? 501}/local.halfwild.${loadConfig().scheme}.server`])).code === 0;

let child: number | undefined;
/** What a server started here is given: this shell's names, without a key or a model from it, so server/.env and config.json decide. */
function environment(): NodeJS.ProcessEnv {
  const env = { ...process.env };
  for (const name of [...KEY_NAMES, "HALFWILD_MODEL"]) delete env[name];
  return env;
}

/** Waits for it to answer: up to a minute on a busy Mac, and no longer than it's alive. */
async function up(gone = () => false): Promise<boolean> {
  for (const until = Date.now() + 60_000; Date.now() < until; await sleep(pace(250))) {
    if (await health()) return true;
    if (gone()) return false;
  }
  return false;
}

const portsAreFree = async () => (await isFree(loadConfig().port)) && (await isFree(httpsPort(loadConfig())));

/** Makes sure it's up. Answers false when it wouldn't start; its log says why. */
export async function ensure(): Promise<boolean> {
  if (await health()) return true;
  if (await inBackground()) { await run("launchctl", ["kickstart", `gui/${process.getuid?.() ?? 501}/local.halfwild.${loadConfig().scheme}.server`]); if (await up()) return true; }
  const before = { at: pairingHost(loadConfig()), port: loadConfig().port };
  for (let tries = 0; tries < 3; tries++) {
    // One that's just stopping lets go of the port in a moment. Anything else keeps it, and ours takes another.
    for (let i = 0; i < 20 && !(await portsAreFree()); i++) { await sleep(250); if (await health()) return true; }
    const { port, host } = loadConfig();
    const taken = !(await portsAreFree());
    if (taken) {
      const other = await freePort(port + 2);
      changeConfig((c) => { c.port = other; delete c.httpsPort; if (isLocalHost(host)) c.host = `localhost:${other}`; });
    }
    if (await begin()) { await bringSimulator(before); return true; }
    // It stopped with the port still free, so the port wasn't why. Trying again wouldn't help.
    if (!taken && (await portsAreFree())) return false;
  }
  return false;
}

/** The app on the pretend iPhone keeps the address it was paired with. When that moved, it's told the new one. */
async function bringSimulator(before: { at: string; port: number }) {
  if (!isLocalHost(before.at) || before.at === pairingHost(loadConfig()) || !(await phoneList().catch(() => [])).length) return;
  const [command, ...args] = halfwild("move-sim", before.at, String(before.port));
  await run(command, args, { timeout: 60_000 });
}

/** The address the app on the pretend iPhone talks to, when it isn't this server's. */
export async function simulatorStrayed(): Promise<string | undefined> {
  const [command, ...args] = halfwild("sim-host");
  const at = (await run(command, args)).out.trim();
  return at && at !== pairingHost(loadConfig()) ? at : undefined;
}

async function begin(): Promise<boolean> {
  mkdirSync(file("logs"), { recursive: true });
  chmodSync(file("logs"), 0o700);
  const log = openSync(file("logs", "server.log"), "a", 0o600);
  const started = spawn(process.execPath, ["--no-warnings", "server.ts"], { cwd: serverDir, env: environment(), detached: true, stdio: ["ignore", log, log] });
  closeSync(log);
  let gone = false;
  started.on("exit", () => { gone = true; }).on("error", () => { gone = true; });
  started.unref();
  child = started.pid;
  // Another window stopped it, or started it again as its own.
  started.on("exit", () => { if (child === started.pid) child = undefined; });
  return up(() => gone);
}

/** The programs answering on our port. */
const listeners = async () => (await run("lsof", ["-nP", `-iTCP:${loadConfig().port}`, "-sTCP:LISTEN", "-t"])).out.trim().split("\n").map(Number).filter(Boolean);

/** An open Terminal window has the server, and it ends with that window. With no window, macOS itself (1) is what it runs under. */
export async function inAWindow(): Promise<boolean> {
  const [pid] = await listeners();
  return pid !== undefined && (await run("ps", ["-o", "ppid=", "-p", String(pid)])).out.trim() !== "1";
}

/** Stops ours, whichever way it was started. One that isn't ours is left alone. */
export async function stop() {
  if (!(await health())) return;
  for (const pid of await listeners()) { try { process.kill(pid, "SIGTERM"); } catch { /* it's gone */ } }
  for (let i = 0; i < 40 && !(await isFree(loadConfig().port)); i++) await sleep(100);
  child = undefined;
}

/** Starts it again, so it reads config.json and .env afresh. */
export async function restart(): Promise<boolean> {
  if (await inBackground()) {
    await run("launchctl", ["kickstart", "-k", `gui/${process.getuid?.() ?? 501}/local.halfwild.${loadConfig().scheme}.server`]);
    await sleep(300);
    if (await up()) return true;
  } else await stop();
  return ensure();
}

/** Hands it to macOS, which keeps it running and starts it at login. */
export async function keepRunning(): Promise<boolean> {
  await stop();
  const [command, ...args] = halfwild("background");
  const { code } = await run(command, args, { env: environment(), timeout: 60_000 });
  return code === 0 && (await up());
}

/** The last thing the log says went wrong, for when it won't start. */
export function lastError(path = file("logs", "server.log")): string {
  let text = "";
  try { text = readFileSync(path, "utf8").slice(-20_000); } catch { return ""; }
  const lines = text.split("\n").map((l) => l.trim()).filter((l) => l && !/^(at |[\^~{}]|Node\.js v|errcode|code:|errstr)/.test(l));
  return clip(lines.findLast((l) => /^\w*Error\b.*: |Fix it, then run|already running/.test(l)) ?? lines.at(-1) ?? "", 300);
}

/** For Control-C and a closed window: the server this run started goes too. */
export function endMine() { endTrial(); if (child) { try { process.kill(child, "SIGTERM"); } catch { /* it's gone */ } } child = undefined; }
export const startedHere = () => child !== undefined;
/** The server goes on when this run ends, however it ends. */
export const leaveRunning = () => { child = undefined; };

// MARK: Connecting a phone

export type Progress = { stage: "idle" | "waiting" | "trusted" | "waking" | "left" | "answering" | "ready" | "problem"; phone?: { id: string; name: string }; problem?: { code: string; message: string; stage: string } };
export const progress = () => call<Progress>("GET", "connect");

/** A link with a new one time code: good for 10 minutes and one phone. */
export async function pairingLink(): Promise<string> {
  const { code } = await call<{ code: string }>("POST", "connect/code");
  const config = loadConfig();
  return `${config.scheme}://pair?host=${pairingHost(config)}&code=${code}`;
}

export type PhoneRow = { id: string; name: string; model?: string; system?: string; pairedAt?: string; lastSeenAt?: string; push: boolean };
export const phoneList = async () => (await call<{ phones: PhoneRow[] }>("GET", "phones")).phones;

export type Proof = { ok: true; ms: number } | { ok: false; code: string; message: string };

/** One real reply, with nothing stored. `status` hears what the agent is doing. */
export const proof = (status: (words: string) => void) => proofFrom(loadConfig().port, key(), status);

/**
 * The agent's own hello in the home thread, for a phone that has only heard practice replies. It
 * goes on by itself once it has begun, and reaches the phone the way any reply does. False when it
 * didn't begin.
 */
export function greet(): Promise<boolean> {
  return new Promise((resolve) => {
    let heard = "";
    let begun = false;
    const req = request({ host: "127.0.0.1", port: loadConfig().port, path: "/app/v1/connect", method: "POST", headers: { authorization: `Bearer ${key()}`, "content-type": "application/json", accept: "text/event-stream" } }, (res) => {
      res.setEncoding("utf8");
      // The first of these says it has begun, or that it won't.
      res.on("data", (chunk: string) => {
        const event = (heard += chunk).match(/^event: (status|delta|done|error)$/m)?.[1];
        if (event) { begun = event === "status" || event === "delta"; req.destroy(); }
      });
    });
    req.setTimeout(30_000, () => req.destroy());
    req.on("error", () => {}).on("close", () => resolve(begun));
    req.end("{}");
  });
}

/** Whether the home thread holds nothing but practice, and a phone is there to hear the first real words. */
export async function owesHello(): Promise<boolean> {
  if (!(await phoneList().catch(() => [])).length) return false;
  try {
    const db = new DatabaseSync(file("data.db"), { readOnly: true });
    const real = db.prepare("select 1 from messages where thread_id = 'messages' and practice = 0 limit 1").get();
    db.close();
    return !real;
  } catch { return false; }
}

let trial: number | undefined;
const endTrial = () => { if (trial) { try { process.kill(trial, "SIGTERM"); } catch { /* it's gone */ } } trial = undefined; };

/**
 * One real reply from another agent, on a server of its own with a folder of its own. The one the
 * phone talks to goes on as it was, whatever happens here.
 */
export async function tryOut(agent: AgentSettings, status: (words: string) => void): Promise<Proof> {
  const home = join(tools, "trying");
  const { apns: _push, fakeConnect: _practice, httpsPort: _port, model: _old, token: _phones, ...config } = loadConfig();
  const port = await freePort(config.port + 2);
  const macToken = newToken();
  rmSync(home, { recursive: true, force: true });
  mkdirSync(home, { recursive: true, mode: 0o700 });
  try {
    writeFileSync(join(home, "config.json"), JSON.stringify({ ...config, agent, port, host: `localhost:${port}`, macToken, dailyReplies: 1 } satisfies Config), { mode: 0o600 });
    copyFileSync(file("persona.md"), join(home, "persona.md"));
    for (const name of [".env", "tls"]) if (existsSync(file(name))) symlinkSync(file(name), join(home, name));
    const log = openSync(join(home, "server.log"), "a", 0o600);
    const started = spawn(process.execPath, ["--no-warnings", "server.ts"], { cwd: serverDir, env: { ...environment(), HALFWILD_HOME: home }, stdio: ["ignore", log, log] });
    closeSync(log);
    trial = started.pid;
    let gone = false;
    started.on("exit", () => { gone = true; }).on("error", () => { gone = true; });
    const answers = () => fetch(`http://127.0.0.1:${port}/app/v1/health`, { headers: { authorization: `Bearer ${macToken}` }, signal: AbortSignal.timeout(3000) }).then((r) => r.ok, () => false);
    for (const until = Date.now() + 60_000; !(await answers()); await sleep(pace(250))) {
      if (gone || Date.now() > until) return { ok: false, code: "server", message: lastError(join(home, "server.log")) };
    }
    return await proofFrom(port, macToken, status);
  } finally {
    endTrial();
    rmSync(home, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  }
}

function proofFrom(port: number, token: string, status: (words: string) => void): Promise<Proof> {
  return new Promise((resolve) => {
    let held = "";
    let end: Proof = { ok: false, code: "unknown", message: "That one didn't go through. Try again." };
    const req = request({ host: "127.0.0.1", port, path: "/app/v1/connect/proof", method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "text/event-stream" } }, (res) => {
      res.setEncoding("utf8");
      res.on("data", (chunk: string) => {
        held += chunk;
        for (let at; (at = held.indexOf("\n\n")) >= 0; held = held.slice(at + 2)) {
          const block = held.slice(0, at);
          const event = block.match(/^event: (.*)$/m)?.[1];
          let data: any;
          try { data = JSON.parse(block.match(/^data: (.*)$/m)?.[1] ?? "{}"); } catch { continue; }
          if (event === "status") status(String(data.text ?? ""));
          if (event === "done") end = { ok: true, ms: Number(data.durationMs) || 0 };
          if (event === "error") end = { ok: false, code: String(data.code), message: String(data.message) };
        }
      });
      res.on("close", () => resolve(end));
    });
    req.on("error", () => resolve(end));
    req.end("{}");
  });
}
