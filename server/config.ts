// Where the server keeps its files, and the settings from config.json.
// CONTRACT.md sections: `token` and `host` are what How it works, Pairing, uses; `macToken` and
// `dailyReplies` are under Connect.
//
// Everything the server writes (config.json, data.db, persona.md, tls/, workspace/, .env) lives in
// this folder. HALFWILD_HOME points it at another folder, which the tests use.

import { readFileSync, existsSync, writeFileSync, renameSync, statSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { join, resolve } from "node:path";
import type { ApnsConfig } from "./apns.ts";
import { clip, hide, logError } from "./log.ts";

export const serverDir = import.meta.dirname;
export const home = process.env.HALFWILD_HOME ? resolve(process.env.HALFWILD_HOME) : serverDir;

/** A path inside the server's folder. */
export const file = (...parts: string[]) => join(home, ...parts);

// The API key lives in .env. A key already set in the shell wins.
if (existsSync(file(".env"))) process.loadEnvFile(file(".env"));
// Every key and token this process was given stays out of the log.
for (const [name, value] of Object.entries(process.env)) if (/KEY|TOKEN|SECRET|PASSWORD/i.test(name)) hide(value);

/** Every agent there is. agents/index.ts has each one's module. */
export const AGENTS = ["claude", "codex", "antigravity", "api", "fake"] as const;
export type AgentID = (typeof AGENTS)[number];
export type Access = "look" | "full";

/** config.json's "agent": which agent answers, and what it may do. Only what each agent needs is there. */
export type AgentSettings = {
  id: AgentID;
  /**
   * How it signs in: an API key, a program's own sign-in, a cloud account, or nothing (a local
   * model). "plan" is Claude through the Claude Code on this Mac, with the plan it's signed in to.
   */
  auth?: "key" | "plan" | "chatgpt" | "google" | "cloud" | "none";
  /** Null or left out: the agent's own default. */
  model?: string | null;
  /** The folder it runs in, as a full path. Left out for a model called with a key. */
  folder?: string | null;
  /** What it may do in its folder. Anything but "full" is "look". Chosen on the Mac only. */
  access?: Access;
  /** The full path to its program (codex, agy, claude). */
  command?: string | null;
  /** Names of the environment variables its tools may see. */
  passEnv?: string[];
  /** For "api": who answers, and where when it isn't the usual address. */
  provider?: "openai" | "gemini" | "local";
  baseUrl?: string | null;
};

export type Config = {
  name: string;
  scheme?: string;
  /** From before "agent": "fake", or a Claude model. Read when there's no "agent". */
  model?: string;
  agent?: AgentSettings;
  port: number;
  /** The simulator's HTTPS port; one after `port` when left out. */
  httpsPort?: number;
  /** The key `./halfwild` on this Mac uses. Never in a link, never on a phone. */
  macToken?: string;
  /** From before one time codes: the one token every phone shared. It still works until it's removed. */
  token?: string;
  host?: string;
  apns?: ApnsConfig;
  /** How many replies a day, 200 when left out. */
  dailyReplies?: number;
  /** Practice replies only: makes connecting go wrong on purpose (agents/fake.ts). */
  fakeConnect?: string;
};

export function loadConfig(): Config {
  const config = JSON.parse(readFileSync(file("config.json"), "utf8")) as Config;
  hide(config.token);
  hide(config.macToken);
  hidePassed(config);
  return config;
}

/** Keeps the value of every name in passEnv out of the log. A name like LINEAR_ACCESS doesn't say it's a key. */
export function hidePassed({ agent }: Pick<Config, "agent">) {
  if (Array.isArray(agent?.passEnv)) for (const name of agent.passEnv) hide(process.env[name]);
}

let seen: { mark: string; config: Config } | undefined;

/** config.json as it is now, read again only when the file changed. One that can't be read keeps the last good one. */
export function currentConfig(): Config {
  try {
    const { mtimeMs, size, ino } = statSync(file("config.json"));
    const mark = [mtimeMs, size, ino].join();
    if (seen?.mark !== mark) {
      seen = { mark, config: loadConfig() };
      const { limit, wrong } = replyLimit(seen.config.dailyReplies);
      if (wrong) logError(`"dailyReplies" in server/config.json is ${clip(JSON.stringify(seen.config.dailyReplies), 60)}, which isn't a whole number, so the limit is ${limit} replies a day.`);
    }
  } catch (err) { if (!seen) throw err; }
  return seen!.config;
}

/** Changes config.json: read fresh, changed, and put back whole, readable by its owner alone. */
export function changeConfig(change: (config: Config) => void): Config {
  const config = loadConfig();
  change(config);
  const part = file(`.config.json.${randomBytes(4).toString("hex")}`);
  writeFileSync(part, JSON.stringify(config, null, 2) + "\n", { mode: 0o600 });
  renameSync(part, file("config.json"));
  hide(config.macToken);
  return config;
}

/** A new key for `./halfwild` on this Mac: 32 random bytes. */
export const newToken = () => randomBytes(32).toString("hex");

export const DEFAULT_REPLIES = 200;

/** The limit "dailyReplies" asks for, and whether it's something that can't be read. "5" in quotes is 5. */
export function replyLimit(given: unknown): { limit: number; wrong: boolean } {
  if (given === undefined) return { limit: DEFAULT_REPLIES, wrong: false };
  const n = typeof given === "string" && /^\s*\d+\s*$/.test(given) ? Number(given) : given;
  return typeof n === "number" && Number.isSafeInteger(n) && n >= 0 ? { limit: n, wrong: false } : { limit: DEFAULT_REPLIES, wrong: true };
}

/** How many replies a day config.json allows now. A change needs no restart. */
export const dailyReplies = (): number => replyLimit(currentConfig().dailyReplies).limit;

/**
 * Which agent config.json asks for. A file from before "agent" reads as the fake model or Claude
 * with a key and no folder, which is all there was. HALFWILD_MODEL wins: "fake" is the free
 * scripted agent, anything else a model's name.
 */
export function agentSettings(config: Pick<Config, "agent" | "model">, env: { HALFWILD_MODEL?: string } = process.env): AgentSettings {
  const saved: AgentSettings = config.agent
    ? { ...config.agent, access: config.agent.access === "full" ? "full" : "look" }
    : config.model === "fake" ? { id: "fake" } : { id: "claude", auth: "key", model: config.model };
  const asked = env.HALFWILD_MODEL;
  if (asked === "fake") return { id: "fake" };
  if (asked) return saved.id === "fake" ? { id: "claude", auth: "key", model: asked } : { ...saved, model: asked };
  return saved;
}

/** The port the simulator uses, over HTTPS with the local certificate. */
export const httpsPort = (config: Pick<Config, "port" | "httpsPort">) => config.httpsPort ?? config.port + 1;

/**
 * The address the phone uses, as a bare host with an optional port: a pasted
 * "https://name.example.com/" becomes "name.example.com".
 */
export function cleanHost(input: string): string {
  return input.trim().replace(/^[a-z][a-z0-9+.-]*:\/\//i, "").replace(/[/?#].*$/, "").trim();
}

/** True when the address is this computer, for testing on the simulator. */
export const isLocalHost = (host: string | undefined) => /^(localhost|127\.0\.0\.1)(:|$)/.test(host ?? "localhost");

/** The host a pairing link carries: the phone's address, or this Mac's HTTPS port for the simulator. */
export const pairingHost = (config: Config) => (isLocalHost(config.host) ? `localhost:${httpsPort(config)}` : config.host!);
