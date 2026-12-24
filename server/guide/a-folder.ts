// What an agent in this folder would load, read without running anything: whose files are there, how
// many skills and tool servers, what starts by itself, and which keys its tools ask the shell for.
// The person's own servers and hooks count too, since their program brings them to every folder.
//
// Where each program looks (its own docs, December 2026):
//   Claude       .mcp.json, .claude/settings*.json; ~/.claude.json, ~/.claude/settings.json, ~/.claude/plugins
//   Codex        .codex/config.toml and hooks.json; the same two in ~/.codex, and its plugins
//   Antigravity  .agents/mcp_config.json, hooks.json and plugins/; the same three in ~/.gemini/config

import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import type { AgentID } from "../config.ts";
import { redact } from "../log.ts";

export type Program = Extract<AgentID, "claude" | "codex" | "antigravity">;

/** A tool server: the program it starts, or the address it's at. `mine` is from the person's own settings, and `plugin` from one of their plugins. */
export type Server = { name: string; runs?: string; at?: string; needs: string[]; mine?: true; plugin?: true };
/** A command some settings run by themselves. */
export type Hook = { does: string; mine?: true };

export type Found = {
  /** Whose files are here, the surest first. */
  fits: Program[];
  /** What to call them: "AGENTS.md", "4 skills". */
  files: string[];
  skills: string[];
  servers: Server[];
  hooks: Hook[];
};

const read = (path: string) => { try { return statSync(path).size < 20_000_000 ? readFileSync(path, "utf8") : ""; } catch { return ""; } };
const parsed = (path: string): any => { try { return JSON.parse(read(path).replace(/^\uFEFF/, "")); } catch { return undefined; } };
const here = (folder: string, ...names: string[]) => names.filter((n) => existsSync(join(folder, n)));
const inside = (folder: string): string[] => { try { return readdirSync(folder).map((name) => join(folder, name)); } catch { return []; } };
const isObject = (v: unknown): v is Record<string, any> => typeof v === "object" && v !== null && !Array.isArray(v);

const skillsIn = (folder: string) => inside(folder).filter((path) => existsSync(join(path, "SKILL.md"))).map((path) => basename(path));

/** This folder, and the ones above it up to the top of its repository, where all three programs look too. */
function levels(folder: string): string[] {
  const out: string[] = [];
  for (let at = folder; ; at = dirname(at)) {
    out.push(at);
    if (existsSync(join(at, ".git"))) return out;
    if (at === dirname(at)) return [folder];
  }
}

// MARK: Tool servers

/** ${NAME} in a tool server's settings: a name it wants from the shell. */
const wanted = (value: unknown) => [...JSON.stringify(value ?? "").matchAll(/\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-[^}]*)?\}/g)].map((m) => m[1]).filter((n) => !n.startsWith("CLAUDE_"));

/** Servers by name, as Claude and Antigravity write them. */
function serversIn(all: unknown, off: string[] = []): Server[] {
  if (!isObject(all)) return [];
  return Object.entries(all).filter(([name, s]) => isObject(s) && s.disabled !== true && !off.includes(name)).map(([name, s]) => {
    const at = s.url ?? s.serverUrl;
    return {
      name, ...(typeof s.command === "string" ? { runs: [s.command, ...(Array.isArray(s.args) ? s.args : [])].join(" ") } : typeof at === "string" ? { at } : {}), needs: wanted(s),
    };
  });
}

const strings = (s: string) => [...s.matchAll(/"([^"]*)"|'([^']*)'/g)].map((m) => m[1] ?? m[2]);

/** The servers in a Codex config.toml: only the few lines the guide needs, not all of TOML. */
export function tomlServers(text: string): Server[] {
  const out = new Map<string, Server>();
  const off = new Set<string>();
  let at: Server | undefined;
  let headers = false;
  // A list may run over several lines.
  for (const line of text.replace(/=\s*\[[^\]]*\]/g, (m) => m.replace(/\s*\n\s*/g, " ")).split("\n")) {
    const table = line.match(/^\s*\[\s*mcp_servers\.(?:"([^"]+)"|([A-Za-z0-9_-]+))(\.[A-Za-z0-9_.-]+)?\s*\]/);
    if (table) {
      const name = table[1] ?? table[2];
      at = out.get(name) ?? { name, needs: [] };
      out.set(name, at);
      headers = table[3] === ".env_http_headers";
      continue;
    }
    if (/^\s*\[/.test(line)) { at = undefined; continue; }
    const pair = at && line.match(/^\s*([A-Za-z0-9_"-]+)\s*=\s*(.*)$/);
    if (!pair || !at) continue;
    const [, key, value] = pair;
    if (headers) at.needs.push(...strings(value));
    else if (key === "command") at.runs = strings(value)[0] + (at.runs ?? "");
    else if (key === "args") at.runs = (at.runs ?? "") + strings(value).map((a) => ` ${a}`).join("");
    else if (key === "url") at.at = strings(value)[0];
    else if (key === "enabled" && /^false\b/.test(value)) off.add(at.name);
    else if (key === "bearer_token_env_var") at.needs.push(...strings(value));
    else if (key === "env_vars") {
      const objects = [...value.matchAll(/\{[^}]*?name\s*=\s*"([^"]+)"[^}]*\}/g)].map((m) => m[1]);
      at.needs.push(...(objects.length ? [...objects, ...strings(value.replace(/\{[^}]*\}/g, ""))] : strings(value)));
    } else if (key === "env_http_headers") at.needs.push(...[...value.matchAll(/=\s*"([^"]+)"/g)].map((m) => m[1]));
  }
  return [...out.values()].filter((s) => !off.has(s.name));
}

// MARK: Hooks

/** Every command in some hooks, however deep each program keeps them. One that's switched off is left out. */
function commands(hooks: unknown): Hook[] {
  if (Array.isArray(hooks)) return hooks.flatMap(commands);
  if (!isObject(hooks) || hooks.enabled === false) return [];
  if (typeof hooks.command === "string") return [{ does: hooks.command }];
  if (typeof hooks.type === "string") return [{ does: String(hooks.url ?? hooks.tool ?? hooks.type) }];
  return Object.values(hooks).flatMap(commands);
}

/** The hooks in a Codex config.toml. */
export function tomlHooks(text: string): Hook[] {
  const out: Hook[] = [];
  let within = false;
  for (const line of text.split("\n")) {
    if (/^\s*\[/.test(line) && !/^\s*\[\s*\{/.test(line)) within = /^\s*\[\[?\s*hooks\b/.test(line);
    if (!within && !/^\s*hooks\./.test(line)) continue;
    for (const m of line.matchAll(/\bcommand\s*=\s*("(?:[^"\\]|\\.)*"|'[^']*')/g)) out.push({ does: m[1].slice(1, -1) || "a command" });
  }
  return out;
}

// MARK: Plugins

type Starts = { servers: Server[]; hooks: Hook[] };

/** What one plugin brings, from the files each program reads in it. */
function plugin(root: string): Starts {
  const manifest = [".claude-plugin/plugin.json", ".codex-plugin/plugin.json", ".antigravity-plugin/plugin.json", "plugin.json"].map((f) => parsed(join(root, f))).find(isObject) ?? {};
  // A manifest's own field is the thing itself, or paths to files that hold it.
  const given = (field: unknown) => [field].flat().map((v) => (typeof v === "string" ? parsed(join(root, v)) : v));
  const files = [".mcp.json", "mcp.json", "mcp_config.json"].map((f) => parsed(join(root, f)));
  return {
    servers: [...files, ...given(manifest.mcpServers)].flatMap((v) => serversIn(v?.mcpServers ?? v)).filter((s) => s.runs || s.at).map((s) => ({ ...s, plugin: true as const })),
    hooks: [parsed(join(root, "hooks/hooks.json")), parsed(join(root, "hooks.json")), ...given(manifest.hooks)].flatMap((v) => commands(v?.hooks ?? v)),
  };
}

/** Claude's plugins that are on, by their folders. */
function claudePlugins(home: string, settings: any[]): string[] {
  const on = Object.assign({}, ...settings.map((s) => s?.enabledPlugins).filter(isObject));
  const installed = parsed(join(home, ".claude/plugins/installed_plugins.json"))?.plugins;
  return Object.keys(on).filter((id) => on[id]).flatMap((id) => [installed?.[id] ?? []].flat()).map((i: any) => i?.installPath).filter((p) => typeof p === "string");
}

/** Codex's plugins that are on, by their folders. */
function codexPlugins(home: string, text: string): string[] {
  return [...text.matchAll(/^\s*\[plugins\."([^"@]+)@([^"]+)"\]([^[]*)/gm)].filter((m) => !/^\s*enabled\s*=\s*false/m.test(m[3]))
    .flatMap((m) => inside(join(home, ".codex/plugins/cache", m[2], m[1])));
}

// MARK: One folder

/** What starts by itself in this folder when `program` runs there: the folder's own, then the person's. */
function starts(folder: string, program: Program, home: string): Starts {
  const all = levels(folder);
  const mark = (s: Starts): Starts => ({ servers: s.servers.map((o) => ({ ...o, mine: true })), hooks: s.hooks.map((o) => ({ ...o, mine: true })) });
  const both = (parts: Starts[]): Starts => ({ servers: parts.flatMap((p) => p.servers), hooks: parts.flatMap((p) => p.hooks) });

  if (program === "claude") {
    const own = parsed(join(home, ".claude/settings.json"));
    const theirs = all.flatMap((at) => [".claude/settings.json", ".claude/settings.local.json"].map((f) => parsed(join(at, f))));
    const state = parsed(join(home, ".claude.json"));
    const local = all.map((at) => state?.projects?.[at]).filter(isObject);
    const off = local.flatMap((p) => p.disabledMcpServers ?? []);
    const refused = [own, ...theirs].flatMap((s) => (Array.isArray(s?.disabledMcpjsonServers) ? s.disabledMcpjsonServers : []));
    return both([
      { servers: all.flatMap((at) => serversIn(parsed(join(at, ".mcp.json"))?.mcpServers, refused)), hooks: theirs.flatMap((s) => commands(s?.hooks)) },
      mark({ servers: [...local.flatMap((p) => serversIn(p.mcpServers, off)), ...serversIn(state?.mcpServers, off)], hooks: commands(own?.hooks) }),
      mark(both(claudePlugins(home, [own, ...theirs]).map(plugin))),
    ]);
  }
  if (program === "codex") {
    const at = (dir: string): Starts => {
      const text = read(join(dir, "config.toml"));
      return { servers: tomlServers(text), hooks: [...commands(parsed(join(dir, "hooks.json"))), ...tomlHooks(text)] };
    };
    const texts = [home, ...all].map((dir) => read(join(dir, ".codex/config.toml"))).join("\n");
    return both([...all.map((dir) => at(join(dir, ".codex"))), mark(at(join(home, ".codex"))), mark(both(codexPlugins(home, texts).map(plugin)))]);
  }
  const at = (dir: string) => both([{ servers: serversIn(parsed(join(dir, "mcp_config.json"))?.mcpServers), hooks: commands(parsed(join(dir, "hooks.json"))) }, ...inside(join(dir, "plugins")).map(plugin)]);
  return both([...all.map((dir) => at(join(dir, ".agents"))), mark(at(join(home, ".gemini/config")))]);
}

/** What's in this folder. `program` keeps to what that one would load, and adds what it brings along. */
export function lookIn(folder: string, program?: Program, home = homedir()): Found {
  const only = { codex: here(folder, ".codex"), antigravity: here(folder, "GEMINI.md", ".agents/rules", ".agents/mcp_config.json", ".agents/hooks.json") };
  const shared = here(folder, "AGENTS.md");
  const marks: Record<Program, string[]> = { claude: here(folder, "CLAUDE.md", ".claude", ".mcp.json"), codex: [...shared, ...only.codex], antigravity: [...only.antigravity, ...shared] };
  // AGENTS.md is read by both of the others. On its own it says either, and something of their own settles it.
  const settled = Boolean(only.codex.length) !== Boolean(only.antigravity.length);
  const fits = (Object.keys(marks) as Program[]).filter((p) => (p !== "claude" && settled ? only[p].length : marks[p].length));
  const own = program ? [program] : fits;
  const skills = [...new Set([
    ...(own.includes("claude") ? skillsIn(join(folder, ".claude/skills")) : []),
    ...(own.some((p) => p !== "claude") ? skillsIn(join(folder, ".agents/skills")) : []),
  ])];
  const begins = program ? starts(folder, program, home) : { servers: [], hooks: [] };
  const servers = begins.servers.filter((s, i, all) => all.findIndex((o) => o.name === s.name && o.runs === s.runs && o.at === s.at) === i);
  const names = [...new Set(own.flatMap((p) => marks[p]))].filter((n) => n.endsWith(".md"));
  return { fits, files: names, skills, servers, hooks: begins.hooks };
}

/** Where a server is, by its host. The rest of an address can hold a key. */
export function hostOf(at: string): string {
  try { return new URL(at).host || "an address in its settings"; } catch { return "an address in its settings"; }
}

/** What starts by itself, to show someone: with no key that a command or an address holds. */
export function shown(found: Found) {
  const safe = (words: string) => redact(words).replace(/(--?[\w-]*(?:key|token|secret|password|auth)[\w-]*[= ])\S+/gi, "$1[hidden]").slice(0, 300);
  const from = (o: { mine?: true }) => (o.mine ? { yours: true } : {});
  return {
    servers: found.servers.map((s) => ({ name: s.name, ...(s.runs ? { runs: safe(s.runs) } : s.at ? { at: hostOf(s.at) } : {}), ...from(s) })),
    hooks: found.hooks.map((h) => ({ runs: safe(h.does), ...from(h) })),
  };
}

/** A short mark for everything that would start by itself, so a yes is for what was shown and nothing later. */
export function startMark(folder: string, found: Found): string {
  return createHash("sha256").update(JSON.stringify([folder, found.hooks.map((h) => h.does), found.servers.map((s) => [s.name, s.runs, s.at])])).digest("hex").slice(0, 8);
}

/** A folder as Terminal pastes it when it's dragged in: escaped, in quotes, or with ~. */
export function pastedFolder(text: string, home = homedir()): string {
  let path = text.trim();
  const quote = path.match(/^(['"])(.*)\1$/s);
  path = quote ? quote[2] : path.replace(/\\(.)/g, "$1");
  if (path.startsWith("file://")) { try { path = decodeURIComponent(new URL(path).pathname); } catch { /* not one after all */ } }
  path = path.replace(/^~(?=\/|$)/, home);
  return path.length > 1 ? path.replace(/\/+$/, "") : path;
}

/** A folder by what it is on the disk, so a link to it counts as the same one. */
export const realFolder = (path: string) => { try { return realpathSync.native(path); } catch { return path; } };

/** "robin" as a name: "Robin". */
export const nameFrom = (folder: string) => basename(folder).replace(/[-_.]+/g, " ").trim().replace(/^\p{L}/u, (c) => c.toUpperCase());
