// The first half: who answers, and proof that they do. Each step looks at what's already true and
// does only what's missing, so it's the same code the first time, after a closed window, and when
// something broke later.

import { existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { homedir } from "node:os";
import { join } from "node:path";
import { agentSettings, dailyReplies, file, loadConfig, newToken, serverDir, type AgentSettings, type Config } from "../config.ts";
import type { Agent, Check } from "../agents/agent.ts";
import { updateCommand } from "../agents/antigravity.ts";
import { STEERS as CODEX_STEERS } from "../agents/codex.ts";
import { agentKey, makeAgent, settingsProblem } from "../agents/index.ts";
import { claude } from "../agents/claude/claude.ts";
import { findLocal } from "../agents/api.ts";
import { checkFolder } from "../agents/folder.ts";
import { failure } from "../agents/words.ts";
import { findClaude, PLAN_MODEL, serversThatStart, STEERS, theirSettings } from "../agents/claude/plan.ts";
import { mac } from "../mac.ts";
import { hide } from "../log.ts";
import { hostOf, lookIn, nameFrom, pastedFolder, shown, startMark, type Found, type Program } from "./a-folder.ts";
import { choices, keyFor, keyNamed, mark, type Choice, type Key } from "./choices.ts";
import { brand, cleanKey, cleanName, hasConfig, LONGEST_NAME, saveKey, savedKey, schemeFor, setBrand, writeConfig, writePersona } from "./files.ts";
import { Stopped, type Front } from "./front.ts";
import * as jobs from "./jobs.ts";
import * as server from "./our-server.ts";
import { find, firstName, open, version } from "./this-mac.ts";
import { codexUpdate, onChatGPT, onPlan, planLimits, planOf, problemWith, signInWords, withPlan } from "./plan.ts";
import { ANYWHERE, bold, COMMAND, count, good, list, PRODUCT, quiet, typed as atKeys, warn } from "./words.ts";

export type Guide = {
  front: Front;
  /** Keys that were in the shell before anything was read from server/.env. */
  shell: Record<string, string | undefined>;
};

export const settingsNow = () => agentSettings(loadConfig(), {});
/** Everything the server needs is there: it's been through setup once. */
export const isBegun = () => hasConfig() && existsSync(file("persona.md"));
/** The agent's name once it has one, and the product's until then. */
export const agentName = () => (isBegun() ? loadConfig().name : PRODUCT);
const pretty = (path: string) => path.replace(homedir(), "~");
const ending = (key: string) => `Got it, ending ${key.slice(-4)}.`;

/** The server didn't start. Its own last words, and one step for what's known to cause it. */
export function noServer(): Stopped {
  const name = agentName();
  const wrong = settingsProblem(loadConfig());
  if (wrong) return new Stopped("server", [warn(wrong), "", `Fix that in a text editor, then run ${ANYWHERE}`]);
  const said = server.lastError();
  if (/not a database|malformed|disk image/i.test(said)) {
    const db = pretty(file("data.db"));
    return new Stopped("server", [
      warn(`${name}'s server can't read its own file, server/data.db. It holds your threads and which phones are paired.`), "",
      "If you have a backup of it, put that back. If you don't, this sets it aside and starts a new one, with no threads in it:", "", `  mv "${db.replace(/^~/, "$HOME")}" "${db.replace(/^~/, "$HOME")}.damaged"`, "", `Then run ${ANYWHERE}`,
    ]);
  }
  return new Stopped("server", [
    warn(`${name}'s server didn't start.`), ...(said ? [quiet(`What it said: ${said}`)] : []), "",
    `Run ${ANYWHERE} to try once more. If it fails again, open this folder in Claude Code or Codex and say: the server won't start.`, quiet("Its log: server/logs/server.log"),
  ]);
}

// MARK: Which agent

const UNTESTED = "Untested means nobody has tried it on a real account yet.";

export async function choose(g: Guide, folder?: string, before?: AgentSettings): Promise<AgentSettings> {
  if (folder !== undefined) return folderAgent(g, folder, before);
  const local = await findLocal().catch(() => []);
  const all = choices(local.length > 0);
  // A key is the quieter way to an agent that's on the list with a plan: a word to type.
  const menu = all.filter((c) => !c.typed);
  const at = (id: Choice["id"]) => menu.findIndex((c) => c.id === id);
  const kept = menu.findIndex((c) => c.settings && keyFor(c.settings) && savedKey(keyFor(c.settings)!.env));
  // What was picked the last time, when that stopped for a sign-in. Then a key that was saved here, which
  // was a choice already. After that, a program that's here is the likeliest.
  const last = hasConfig() ? -1 : at(jobs.noteText("picked") as Choice["id"]);
  const usual = last >= 0 ? last : kept >= 0 ? kept : findClaude() ? at("claude") : find("codex") ? at("codex") : -1;
  let wrong: string[] = [];
  for (;;) {
    const answer = await g.front.ask({
      at: "agent", flag: "agent", choices: all.map((c) => c.id),
      text: [
        ...wrong, bold("Which AI should answer you?"), "",
        ...menu.map((c, i) => `  ${i + 1}  ${c.words}${c.id === "local" ? `, in ${list(local.map((l) => l.app))}` : ""}${mark(c.way)}`),
        "",
        UNTESTED,
        `${at("gemini") + 1} bills each reply once billing is on for your key.`,
        quiet("No plan? Type key for Claude with an API key, or openai for OpenAI with one. Both are untested, and bill each reply."),
      ],
      prompt: `Type a number${usual >= 0 ? `, or press Return for ${usual + 1}` : " and press Return"}:`,
    });
    const picked = menu[Number(answer) - 1] ?? all.find((c) => c.id === answer.toLowerCase()) ?? (answer === "" ? menu[usual] : undefined);
    if (!picked) {
      // A folder dragged onto the menu says it all.
      if (/^['"]?[/~]/.test(answer)) return folderAgent(g, answer, before);
      wrong = [warn("That wasn't one of the numbers."), ""];
      continue;
    }
    if (!hasConfig()) jobs.note("picked", picked.id);
    if (picked.id === "folder") return folderAgent(g, undefined, before);
    if (picked.id === "local") return localModel(g, local);
    if (picked.id === "codex") return { ...picked.settings!, command: await installed(g, "codex", false) };
    return { ...picked.settings! };
  }
}

async function localModel(g: Guide, apps: Awaited<ReturnType<typeof findLocal>>): Promise<AgentSettings> {
  const all = apps.flatMap((a) => a.models.map((m) => ({ ...m, app: a.app, baseUrl: a.baseUrl })));
  const as = (m: (typeof all)[number]): AgentSettings => ({ id: "api", auth: "none", provider: "local", model: m.id, baseUrl: m.baseUrl });
  if (all.length === 1) return as(all[0]);
  const shown = all.slice(0, 8);
  let wrong: string[] = [];
  for (;;) {
    const answer = await g.front.ask({
      at: "model", flag: "model", choices: shown.map((m) => m.id),
      text: [...wrong, bold("Which model?"), "", ...shown.map((m, i) => `  ${i + 1}  ${m.id} ${quiet(`${m.app}${m.images ? ", sees photos" : ""}${m.tools ? ", keeps your to-dos" : ""}`)}`)],
      prompt: "Type a number, or press Return for 1:",
    });
    const m = answer === "" ? shown[0] : shown[Number(answer) - 1] ?? all.find((o) => o.id === answer);
    if (m) return as(m);
    wrong = [warn("That wasn't one of the numbers."), ""];
  }
}

// MARK: An agent in a folder

const PROGRAMS: Record<Program, { name: string; command?: string; install?: string; page?: string; way: Choice["way"]; keyWay?: Choice["way"] }> = {
  claude: { name: "Claude", way: "claude-plan", keyWay: "claude-folder" },
  codex: { name: "Codex", command: "codex", install: "curl -fsSL https://chatgpt.com/codex/install.sh | sh", page: "https://learn.chatgpt.com/docs/cli", way: "codex-plan", keyWay: "codex" },
  antigravity: { name: "Antigravity", command: "agy", install: "curl -fsSL https://antigravity.google/cli/install.sh | bash", page: "https://antigravity.google/docs/getting-started/?tab=cli", way: "antigravity" },
};

/** macOS asks before a program opens these, once for each program. */
const guarded = (path: string) => ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].some((n) => path.startsWith(join(homedir(), n) + "/"));

/** Why a folder can't be used, for a person. */
function folderProblem(path: string): string | undefined {
  const answer = checkFolder(path);
  if (answer.ok) return undefined;
  if (/holds Halfwild/.test(answer.detail ?? "")) return `${PRODUCT} itself is in there, with its keys. Pick the folder your agent lives in.`;
  if (/home folder/.test(answer.detail ?? "")) return "That holds everything on this Mac. Pick the one folder your agent lives in.";
  return `There's no folder at ${pretty(path)}.`;
}

async function folderAgent(g: Guide, given: string | undefined, before?: AgentSettings): Promise<AgentSettings> {
  // With a coding agent the folder is a flag like any other, so it's asked for below.
  let path = g.front.keyboard ? given && pastedFolder(given) : undefined;
  let wrong = path && folderProblem(path);
  while (!path || wrong) {
    path = pastedFolder(await g.front.ask({
      at: "folder", flag: "folder",
      text: [...(wrong ? [warn(wrong), ""] : []), bold(g.front.keyboard ? "Drag your agent's folder onto this window, then press Return." : "Which folder is your agent in? Pass its full path."), "", quiet("It's the folder you open it in, with its CLAUDE.md, AGENTS.md or GEMINI.md.")],
      prompt: "Folder:",
    }));
    wrong = path ? folderProblem(path) : "That was empty.";
  }
  const folder = realpathSync.native(path);
  const program = await whichProgram(g, folder);
  const how = PROGRAMS[program];
  const command = how.command && (await installed(g, program));
  const found = lookIn(folder, program);
  const same = before?.folder === folder && before.id === program;
  const settings: AgentSettings = { id: program, auth: program === "antigravity" ? "google" : "key", folder, access: "look", ...(command ? { command } : {}) };
  if (program !== "antigravity") Object.assign(settings, await planAccess(g, folder, found, program, command ? await version(command) : "", same ? before : undefined));
  else settings.access = same && before.access === "full" && g.front.keyboard ? "full" : await access(g, folder, found, program, command ? await version(command) : "", undefined);
  if (guarded(folder)) g.front.tell("macOS may ask whether Node can open that folder. Click Allow.");
  const pass = await passKeys(g, onPlan(settings) ? onAPlan(folder, found) : found, settings, same ? before.passEnv ?? [] : []);
  if (pass.length) settings.passEnv = pass;
  return settings;
}

async function whichProgram(g: Guide, folder: string): Promise<Program> {
  let { fits } = lookIn(folder);
  // AGENTS.md alone could be either program's. The one that's on this Mac is the one they use.
  if (fits.length > 1) {
    const usable = fits.filter((p) => !PROGRAMS[p].command || find(PROGRAMS[p].command!));
    if (fits.includes("claude") ? false : usable.length === 1) fits = usable;
  }
  if (fits.length === 1) return fits[0];
  const all = fits.length ? fits : (Object.keys(PROGRAMS) as Program[]);
  let wrong: string[] = [];
  for (;;) {
    const answer = await g.front.ask({
      at: "program", flag: "program", choices: all,
      text: [
        ...wrong,
        ...(fits.length ? [`${pretty(folder)} is set up for ${list(all.map((p) => PROGRAMS[p].name))}.`] : [`${pretty(folder)} has no CLAUDE.md, AGENTS.md or GEMINI.md yet, so any of these can run there.`]),
        "", bold("Which one do you use here?"), "", ...all.map((p, i) => `  ${i + 1}  ${PROGRAMS[p].name}${mark(PROGRAMS[p].way)}`),
      ],
      prompt: "Type a number and press Return:",
    });
    const picked = all[Number(answer) - 1] ?? all.find((p) => p === answer.toLowerCase());
    if (picked) { return picked; }
    wrong = [warn("That wasn't one of the numbers."), ""];
  }
}

/** Its program's full path. The guide never installs it: it opens the maker's page and waits. */
async function installed(g: Guide, program: Program, folder = true): Promise<string> {
  const { name, command, install, page } = PROGRAMS[program];
  const there = find(command!);
  if (there) return there;
  if (jobs.once(`page-${program}`)) await open(page!);
  return g.front.wait({
    at: "install", for: "person", every: 2000,
    text: [folder ? `${bold(`This folder runs on ${name}`)}, and it isn't on this Mac yet.` : `${bold(`${name} isn't on this Mac yet.`)} It's its maker's own program, and you sign in to it yourself.`, "", "I've opened its page. Its own install line, for another Terminal window:", "", `  ${install}`, "", atKeys("I'll go on by myself once it's here.")],
    look: async () => find(command!),
  });
}

/** What the folder holds, in a few words: "AGENTS.md, 4 skills, 2 tool servers". */
const holds = (f: Found) => {
  const servers = f.servers.filter((s) => !s.mine);
  return list([...f.files, ...(f.skills.length ? [count(f.skills.length, "skill")] : []), ...(servers.length ? [count(servers.length, "tool server")] : [])]);
};

/** What begins without being asked, for the one yes that covers it: the folder's, and what the person's own settings bring along. */
function starts(f: Found, program: string, first: string): string[] {
  const names = (mine: boolean) => {
    const hooks = f.hooks.filter((h) => Boolean(h.mine) === mine);
    return list([...f.servers.filter((s) => Boolean(s.mine) === mine).map((s) => `${s.name}${s.at ? ` (${hostOf(s.at)})` : ""}`), ...(hooks.length ? [count(hooks.length, "hook")] : [])]);
  };
  const [folder, own] = [names(false), names(true)];
  if (folder && own) return [`${first} start by themselves when it answers.`, `  From this folder: ${folder}`, `  From your own ${program} settings: ${own}`];
  if (folder) return [`${first} start by themselves when it answers: ${folder}.`];
  return own ? [`${first} start by themselves when it answers, from your own ${program} settings: ${own}.`] : [];
}

const GOOGLE_READS = [
  "People at Google may read what's said through Antigravity.", "To turn that off: open agy, type /config, and switch off Enable Telemetry.", "",
  "Google's terms allow running it from another app. Some people have still reported losing their Antigravity access after they did.",
  `For Gemini without that risk, stop here and pick Gemini with an API key: ${ANYWHERE} agent`,
];

export const FULL = (name: string) => `${name} can change and delete files here and run commands. Treat this as full access to your Mac account.`;

/** What of this folder a plan starts: only the tool servers that the person's own Claude settings have a rule for. */
function onAPlan(folder: string, found: Found): Found {
  const names = serversThatStart(theirSettings(folder));
  return { ...found, servers: found.servers.filter((s) => names.includes(s.name) && !s.plugin) };
}
const stayOff = (all: boolean) => `Its ${all ? "" : "other "}tool servers stay off until you allow them in your own Claude settings.`;

/**
 * What Claude or Codex may do in a folder, which also says whose account answers: a plan is read
 * only, since a command could reach the sign-in, and full access needs an API key.
 */
async function planAccess(g: Guide, folder: string, found: Found, program: "claude" | "codex", version: string, before?: AgentSettings): Promise<Pick<AgentSettings, "auth" | "access">> {
  const auth = program === "claude" ? "plan" : "chatgpt";
  const { plan: planName, key } = planOf({ id: program, auth });
  const { way, keyWay } = PROGRAMS[program];
  // A key that was picked for this folder stays.
  if (before?.auth === "key" && !g.front.keyboard) return { auth: "key", access: await access(g, folder, found, program, version, before?.access, keyWay) };
  // Only Claude holds a folder's tool servers back on a plan.
  const plan = program === "claude" ? onAPlan(folder, found) : found, off = found.servers.length > plan.servers.length, none = !plan.servers.length;
  if (!g.front.keyboard) {
    if (off) g.front.tell(stayOff(none));
    return { auth, access: await access(g, folder, plan, program, version, undefined, way) };
  }
  let wrong: string[] = [];
  for (;;) {
    const answer = (await g.front.ask({
      at: "access",
      text: [
        ...wrong, ...foundHere(folder, found, program, version), "", bold("What may it do there, from your phone?"), "",
        `  1  Read only, with your ${planName}${mark(way)}. ${mayRead(found, off && none)}`, ...[...(off ? [stayOff(none)] : []), ...others(plan)].map((l) => `     ${l}`),
        `  2  Full, with an ${key} API key, billed for each reply${mark(keyWay)}. It can also change files and run commands.`,
        ...startsLines(plan, program, "Either way, these"),
        ...(off ? startsLines({ ...found, hooks: [] }, program, "With an API key, these") : []),
        "", UNTESTED, quiet("For read only with an API key, type key."),
      ],
      prompt: "Type a number, or press Return for 1:",
    })).toLowerCase();
    if (answer === "" || answer === "1") return { auth, access: "look" };
    if (answer === "key") return { auth: "key", access: "look" };
    if (answer === "2") return (await fully(g, folder)) ? { auth: "key", access: "full" } : { auth, access: "look" };
    wrong = [warn("That wasn't one of the numbers."), ""];
  }
}

const callIt = (folder: string) => (existsSync(file("persona.md")) ? agentName() : nameFrom(folder));
const others = (f: Found) => (f.servers.length ? ["Tools you've already allowed can still change things outside this folder."] : []);
const mayRead = (f: Found, off = false) => `It reads the folder${off ? "" : " and uses its tools"}.${f.skills.length ? " Skills that run scripts won't work." : ""}`;
const startsLines = (f: Found, program: Program, first: string) => starts(f, PROGRAMS[program].name, first).flatMap((l, i) => (i ? [l] : ["", l]));
const foundHere = (folder: string, f: Found, program: Program, version: string) => [
  holds(f) ? `Found your agent in ${bold(pretty(folder))}: ${holds(f)}.` : `Your agent will run in ${bold(pretty(folder))}.`,
  `It runs on ${`${PROGRAMS[program].name} ${version}`.trim()}.${program === "antigravity" ? " Nobody has tried that here on a real account yet." : ""}`, ...(program === "antigravity" ? ["", ...GOOGLE_READS] : []),
];
/** Full access takes the word, typed. */
const fully = async (g: Guide, folder: string) => (await g.front.ask({ at: "access", text: [warn(FULL(callIt(folder)))], prompt: "Type full to allow that, or press Return for read only:" })).toLowerCase() === "full";

/** The one question about what it may do. Full takes a typed word, from a person at this Mac. */
export async function access(g: Guide, folder: string, found: Found, program: Program, version: string, now: "look" | "full" | undefined, way?: Choice["way"]): Promise<"look" | "full"> {
  const name = callIt(folder);
  const intro = foundHere(folder, found, program, version);
  if (!g.front.keyboard) {
    const trust = startMark(folder, found);
    const answer = await g.front.ask({
      at: "trust", flag: "trust-folder", choices: [trust],
      text: [...intro, ...(mark(way) ? ["Nobody has tried that here on a real account yet."] : []), `From your phone, ${name} can read this folder and use its tools. It can't change files or run commands.`, ...others(found), ...starts(found, PROGRAMS[program].name, "These"), "Is that all right?"],
      prompt: "", more: { starts: shown(found) },
    });
    if (answer !== trust) throw new Stopped("trust", ["What starts by itself there has changed since you were asked."]);
    return "look";
  }
  let wrong: string[] = [];
  for (;;) {
    const answer = await g.front.ask({
      at: "access",
      text: [
        ...wrong, ...intro, "", bold("What may it do there, from your phone?"), "",
        `  1  Read only. ${mayRead(found)}`,
        ...others(found).map((l) => `     ${l}`),
        "  2  Full. It can also change files and run commands.",
        ...startsLines(found, program, "Either way, these"),
      ],
      prompt: `Type a number, or press Return for ${now === "full" ? 2 : 1}:`,
    });
    const picked = answer === "" ? (now === "full" ? "2" : "1") : answer;
    if (picked === "1") return "look";
    if (picked === "2") return (await fully(g, folder)) ? "full" : "look";
    wrong = [warn("That wasn't one of the numbers."), ""];
  }
}

/**
 * Keys the folder's tools ask the shell for. The phone's server has a shell of its own, so each
 * needs a yes, unless this same folder already has one. A key that's saved here for something else
 * isn't a yes. A provider's key can spend money, so it's asked about by name, and Return means no.
 */
async function passKeys(g: Guide, found: Found, settings: AgentSettings, already: string[]): Promise<string[]> {
  const pass: string[] = [];
  const names = new Map<string, string[]>();
  for (const s of found.servers) for (const need of s.needs) names.set(need, [...(names.get(need) ?? []), s.name]);
  for (const [need, users] of names) {
    const who = list([...new Set(users)]);
    // A plan never passes these on, whatever was allowed while a key answered.
    const kept = (onChatGPT(settings) && CODEX_STEERS.test(need)) || (onPlan(settings) && STEERS.test(need));
    if (already.includes(need) && !kept) { pass.push(need); continue; }
    const flag = `pass-${need.toLowerCase().replace(/_/g, "-")}`;
    const saved = savedKey(need);
    const value = saved ?? (g.shell[need] || process.env[need]);
    const paid = keyNamed(need);
    if (kept && onChatGPT(settings)) { g.front.tell(warn(`${who} asks for ${need}, and on a ChatGPT plan Codex never gets that key, so ${who} won't work from your phone.`)); continue; }
    if (settings.id === "claude" && (paid === keyFor({ id: "claude" }) || kept)) { g.front.tell(warn(`${who} asks for ${need}, and Claude never hands that key on, so ${who} won't work from your phone.`)); continue; }
    if (paid) {
      if (!value) { g.front.tell(warn(`${who} asks for ${need}, your ${paid.provider} key, and it isn't on this Mac. It won't work from your phone.`)); continue; }
      const answer = await g.front.ask({
        at: "tool-key", flag, choices: ["yes", "no"],
        text: [`${bold(who)} asks for ${need}. That's your ${paid.provider} key, ${saved ? "saved here" : "in your shell"}.`, `With it, ${who} can spend from your ${paid.provider} account.`, "", `Let ${who} use it from your phone too?`],
        prompt: "Type y to allow it, or press Return for no:",
      });
      if (!/^y/i.test(answer)) continue;
    } else if (value) {
      const answer = await g.front.ask({
        at: "tool-key", flag, choices: ["yes", "no"],
        text: [`${bold(who)} needs ${need}. ${saved ? "It's saved here already." : "I found it in your shell."}`, "", "Let your agent's tools use it from your phone too?"],
        prompt: "Press Return for yes, or type n:",
      });
      if (/^n/i.test(answer)) continue;
    } else {
      // Its name is allowed either way, so adding the value later is all that's left to do.
      pass.push(need);
      const later = `To add it later: ${ANYWHERE} key ${need}`;
      if (!g.front.keyboard) { g.front.tell(warn(`${who} needs ${need}, and it isn't on this Mac, so it won't work from your phone yet. ${later}`)); continue; }
      const typed = await toolKey(g, need, [`${bold(who)} needs ${need}, and it isn't in this shell.`], `${need}, or press Return to skip:`);
      if (typed) saveKey(need, typed); else g.front.tell(later);
      continue;
    }
    if (!saved) saveKey(need, value!);
    pass.push(need);
  }
  return pass;
}

/** Asks for a value one of the folder's tools needs, hidden like any other key. */
export const toolKey = async (g: Guide, need: string, text: string[], prompt = `${need}:`) => cleanKey(await g.front.ask({
  at: "tool-key", hidden: true, shown: (a) => (cleanKey(a) ? ending(cleanKey(a)) : ""), text: [...text, "", "Paste it here. It stays hidden, and on this Mac."], prompt,
}));

// MARK: The key, and the free check

/** Asks the provider about the key and the model: free, and before anything large is downloaded. */
export async function check(settings: AgentSettings): Promise<{ agent: Agent; answer: Check }> {
  // Claude's own program isn't needed to ask about a key, so it isn't waited for.
  const early = settings.id === "claude" ? claude(settings, { query: async function* () {} }) : makeAgent(settings);
  const where = settings.folder ? checkFolder(settings.folder) : undefined;
  if (where && !where.ok) return { agent: early, answer: where };
  try { return { agent: early, answer: await early.check(AbortSignal.timeout(20_000), where?.folder) }; }
  catch (err: any) { return { agent: early, answer: { ok: false, code: err?.code ?? "unknown", detail: String(err?.message ?? err), variant: err?.variant } }; }
  finally { early.close?.(); }
}

/** The key these settings need, from server/.env, the shell or the person. Answers what's wrong with the last one first. */
async function askKey(g: Guide, settings: AgentSettings, key: Key, wrong?: string): Promise<string> {
  const who = settings.id === "claude" ? "Claude" : settings.id === "codex" ? "Codex" : key.provider;
  const found = !wrong && g.shell[key.env]?.trim();
  if (!g.front.keyboard && !found) await openKeyWindow(settings);
  for (;;) {
    if (!found && g.front.keyboard && jobs.once(`page-${key.env}`, 1)) await open(key.page);
    const typed = cleanKey(await g.front.ask({
      at: "key", hidden: true, shown: (a) => (cleanKey(a) ? ending(cleanKey(a)) : found ? ending(found) : ""),
      ...(g.front.keyboard ? {} : found ? { flag: "key", choices: ["shell"] } : { person: { say: "I've opened the page where you make one, and a Terminal window that asks for it. Paste the key there, and never in this chat. It stays on your Mac.", wait: 30 } }),
      text: [
        ...(wrong ? [warn(wrong), ""] : []),
        `${bold(`${who} needs ${/^[AO]/.test(key.provider) ? "an" : "a"} ${key.provider} key`)}: a private code that lets this Mac use your account.`,
        ...(settings.id === "codex" ? ["Your Codex login stays as it is."] : []),
        ...(found ? ["", `I found one in your shell, ending ${found.slice(-4)}.`, ...(g.front.keyboard ? [] : [`Is that the one to use? For another: ${ANYWHERE} key`])] : [
          "", ...key.help.map((h) => `  ${h}`), "",
          ...(g.front.keyboard ? [
            `I've opened the page: ${key.page.replace("https://", "")}`,
            "Make a key, copy it, and paste it here. It stays hidden, and on this Mac.",
          ] : []),
        ]),
      ],
      prompt: found ? "Press Return to use it, or paste another:" : "Key:",
    }));
    const value = found && (typed === "" || typed === "shell") ? found : typed;
    if (!value) { wrong = "Nothing came through. Copy the key again, then paste it with Command-V."; continue; }
    hide(value);
    if (!key.looks.test(value) || value.length < 20) { wrong = `That doesn't look like ${/^[AO]/.test(key.provider) ? "an" : "a"} ${key.provider} key. Copy the whole thing and paste it again.`; continue; }
    return value;
  }
}

/** With a coding agent, what only the person may do happens in a Terminal window of its own, which this opens. */
async function openWindow(title: string, args: string) {
  mkdirSync(jobs.tools, { recursive: true });
  const script = join(jobs.tools, `${title}.command`);
  writeFileSync(script, `#!/bin/zsh\nclear\nexec '${join(jobs.root, "halfwild").replaceAll("'", "'\\''")}' ${args}\n`, { mode: 0o700 });
  await open("-a", "Terminal", script);
}

/** The window that asks for the key. One that's still open is left to the person. */
export async function openKeyWindow(settings: AgentSettings) {
  const pid = Number(existsSync(join(jobs.tools, "key.pid")) ? readFileSync(join(jobs.tools, "key.pid"), "utf8") : 0);
  if (pid) { try { process.kill(pid, 0); return; } catch { /* that window was closed */ } }
  if (jobs.once("key-window", 1)) await openWindow("Paste your key", `key ${settings.id === "claude" ? "claude" : settings.provider ?? "openai"}`);
}
/** The window that asks what the agent may do. */
export async function openAccessWindow() { if (jobs.once("access-window", 1)) await openWindow("Choose what it may do", "access"); }

/** The phone's words for what's wrong, without the part that sends the person to this Mac: they're here. */
const atMac = (message: string) => message.replace(/ (On your Mac, run|To change it, run) .*$/, "");

/** A folder as it's typed after ./halfwild, which reads "~" itself. */
const atPrompt = (folder: string) => { const at = pretty(folder); return /^[\w~/.-]+$/.test(at) ? at : `'${at.replaceAll("'", "'\\''")}'`; };

/** What to run once something outside this window is done. A switch isn't kept when it stops, so it's begun again, and a folder that isn't saved yet is named again. */
let switching = false;
export const inSwitch = (on: boolean) => { switching = on; };
const thenAgain = ({ folder }: AgentSettings) => [
  "", atKeys(`Once that's done, type ${ANYWHERE}${switching ? " agent" : ""}${folder && (!hasConfig() || settingsNow().folder !== folder) ? ` ${atPrompt(folder)}` : ""} and press Return.`),
  ...(hasConfig() && !switching ? [quiet(`Or pick another agent: ${ANYWHERE} agent`)] : []),
];

/** When the sign-in ends, once `ready` has looked and Claude has said. */
let signInEnds: Date | undefined;
export const signInLine = () => signInEnds && signInWords(signInEnds);

/** Said once, when a plan was just picked and it's good. */
export const planIsHere = (g: Guide, settings: AgentSettings) => { if (withPlan(settings)) g.front.tell(good(`${planOf(settings).program} is on this Mac, and signed in with your plan.`)); };

/** Gets these settings to where the agent could answer. Everything wrong that a person can fix is fixed here. */
export async function ready(g: Guide, settings: AgentSettings, fresh = false): Promise<AgentSettings> {
  const key = keyFor(settings);
  const name = agentName();
  let wrong: string | undefined;
  let value = key && !fresh ? savedKey(key.env) : undefined;
  let retriedNew = false;
  let asked = false;
  for (;;) {
    if (key && !value) { value = await askKey(g, settings, key, wrong); asked = true; }
    if (key) process.env[key.env] = value!;
    const { agent, answer } = await check(settings);
    const provider = agent.who.provider;
    if (answer.ok) {
      signInEnds = answer.signInEnds;
      if (key) { if (savedKey(key.env) !== value) saveKey(key.env, value!); if (asked) g.front.tell(good(`${provider} knows this key.`)); }
      return settings;
    }
    // It may have moved since it was saved, as with a new Node or another installer.
    const program = settings.id === "claude" ? undefined : PROGRAMS[settings.id as Program]?.command;
    const here = program && answer.code === "not_installed" ? find(program) : undefined;
    if (here && here !== settings.command) { settings = { ...settings, command: here }; continue; }
    // A program that answers on a plan is the person's to mend, so this names the step and stops.
    if (withPlan(settings)) {
      const [what, how, command] = problemWith(settings, answer);
      throw new Stopped(settings.id, [warn(what), "", ...(command ? [`${how}:`, "", `  ${command}`] : [how]), ...thenAgain(settings)]);
    }
    const words = atMac(failure(answer.code, { agent, name, mac }, answer.variant).message);
    const again = (at: string, text: string[]) => g.front.ask({ at, text, prompt: "Press Return to try again:", person: { say: "Then run it again.", wait: 60 } });
    switch (answer.code) {
      case "auth":
        // Signing in is between the person and that program. This names the step and stops.
        if (!key) throw new Stopped("sign-in", [warn(`${agent.label} on this Mac is signed out.`), "", "Sign in to it. Type this in Terminal, and press Return:", "", `  ${agent.who.signIn}`, ...thenAgain(settings)]);
        // Google says a new key can take a minute before it works.
        if (key.provider === "Google" && asked && !retriedNew) {
          retriedNew = true;
          const began = Date.now();
          await g.front.wait({
            at: "key", for: "mac", every: 5000, text: ["New Google keys take a minute to start working. Trying it again."],
            look: async () => ((await check(settings)).answer.ok || Date.now() - began > 60_000 ? true : undefined),
          });
          continue;
        }
        wrong = `${provider} didn't accept that key. Copy it again, or make a new one.`;
        value = undefined;
        continue;
      case "billing":
        if (key) { saveKey(key.env, value!); if (jobs.once(`billing-${key.env}`)) await open(key.billing); }
        await again("credit", [warn("The key works, and the account has no credit."), "", `I've opened its billing page${key ? `: ${key.billing.replace("https://", "")}` : ""}. Add a little there.`]);
        continue;
      case "offline":
        await again("offline", [warn(agent.who.local ? words : `This Mac couldn't reach ${provider}.`), "", agent.who.local ? "" : "Check its internet connection."].filter((l, i, a) => l || i < a.length - 1));
        continue;
      case "model":
        if (settings.model && settings.provider !== "local") { g.front.tell(warn(`${provider} doesn't have a model called ${settings.model}, so I'm using the usual one.`)); settings = { ...settings, model: null }; continue; }
        throw new Stopped("model", [warn(words)], `${COMMAND} agent`);
      case "rate_limit": case "busy":
        await again("busy", [warn(words)]);
        continue;
      case "not_installed": {
        const how = settings.id !== "claude" && PROGRAMS[settings.id as Program];
        if (!how) throw new Stopped("not_installed", [warn(words)]);
        const old = answer.variant === "old", update = !old ? how.install : settings.id === "antigravity" ? updateCommand(settings.command ?? how.command!) : settings.id === "codex" ? codexUpdate() : how.install;
        await again("install", [warn(old ? `This Mac's ${how.name} is too old for this.` : words), "", old ? "To update it, in another Terminal window:" : `Its maker's install line, for another Terminal window:`, "", `  ${update}`]);
        settings = { ...settings, command: find(how.command!) ?? settings.command };
        continue;
      }
      default:
        throw new Stopped(answer.code, [warn(answer.code === "unknown" && answer.variant !== "not_built" ? `${provider} gave an answer I don't understand, so I can't tell if ${agent.label} works.` : words), ...(answer.detail && ["unknown", "unsafe"].includes(answer.code) ? ["", quiet(`What it said: ${answer.detail.slice(0, 200)}`)] : [])], `${COMMAND} agent`);
    }
  }
}

// MARK: Saving it

/** Puts the agent in config.json. The first time, everything else the server needs goes there too. */
export async function save(settings: AgentSettings) {
  if (hasConfig()) {
    const { model: _old, ...config } = loadConfig();
    config.macToken ??= newToken();
    writeConfig({ ...config, agent: settings } as Config);
    return;
  }
  const name = brand("BRAND_NAME") || PRODUCT;
  const port = await server.freePort();
  writeConfig({ name, scheme: brand("BRAND_URL_SCHEME") || schemeFor(name), agent: settings, port, host: `localhost:${port}`, macToken: newToken() });
}

/** Its name, and for an agent with no folder of its own, who it's talking to. */
export async function introduce(g: Guide) {
  if (existsSync(file("persona.md"))) return;
  const { folder } = settingsNow();
  const usual = (folder ? cleanName(nameFrom(folder)).slice(0, LONGEST_NAME).trim() : "") || loadConfig().name;
  const called = async (at: string, text: string[], other: string) => {
    let wrong: string[] = [];
    for (;;) {
      const name = cleanName(await g.front.ask({ at, flag: at, usual: other, text: [...wrong, ...text], prompt: `Name, or press Return for ${other}:` })) || other;
      if (name.length <= LONGEST_NAME) return name;
      wrong = [warn(`That's long for a Home Screen. Try something under ${LONGEST_NAME} letters.`), ""];
    }
  };
  const name = await called("name", [bold("What should your agent be called?"), "", quiet("It's the app's name on your phone too.")], usual);
  let you = await firstName();
  let about = "";
  if (!folder) {
    you = await called("you", [bold("And what's your first name?")], you);
    about = (await g.front.ask({
      at: "about", flag: "about", usual: "", text: [bold(`One line ${name} should know about you.`), "", quiet("Like: I teach fourth grade, and I run in the mornings."), atKeys(quiet("Press Return to skip it."))], prompt: "About you:",
    })).replace(/\s+/g, " ").slice(0, 400).trim();
  }
  setBrand({ BRAND_NAME: name, BRAND_URL_SCHEME: schemeFor(name) });
  writeConfig({ ...loadConfig(), name, scheme: schemeFor(name) });
  // Last, since its being there is what says this step is done.
  writePersona(name, you, about);
}

// MARK: Claude's parts, and one real reply

const claudeFolder = join(serverDir, "agents", "claude");
export function claudePartsHere(): boolean {
  const when = (path: string) => (existsSync(join(claudeFolder, path)) ? statSync(join(claudeFolder, path)).mtimeMs : 0);
  return when("node_modules/.package-lock.json") > 0 && when("node_modules/.package-lock.json") >= when("package-lock.json");
}
export function getClaudeParts(settings: AgentSettings) {
  if (usesParts(settings) && !claudePartsHere()) jobs.start("claude-parts", ["npm", "ci", "--no-audit", "--no-fund"], { cwd: claudeFolder });
}

/** The Claude parts are only for an API key. A plan runs the Claude Code that's here already. */
const usesParts = (settings: AgentSettings) => settings.id === "claude" && !onPlan(settings);

/** Waits for a job, with words for when it doesn't work out. Its answer is true once it's done. */
export async function finish(g: Guide, name: string, at: string, text: string[], failed: (log: string) => string[], line?: (log: string) => string, forget = true): Promise<string> {
  const state = await g.front.wait({
    at, for: "mac", text, again: 60, look: async () => { const s = jobs.look(name); return s.state === "running" ? undefined : s; }, line: line && (() => line(jobs.output(name))),
  });
  if (state.state !== "done") {
    const words = failed(state.log);
    throw new Stopped(at, [...words, "", quiet(`Its whole output: ${pretty(jobs.logPath(name))}`)]);
  }
  if (forget) jobs.forget(name);
  return state.log;
}

/** What the last good reply was proof of. A new agent, model or key needs a new one. */
function proofMark(settings: AgentSettings): string {
  const key = keyFor(settings);
  return createHash("sha256").update([agentKey(settings), settings.model ?? "", key ? savedKey(key.env) ?? "" : ""].join("|")).digest("hex");
}
export const isProven = (settings: AgentSettings) => settings.id === "fake" || jobs.noted("proof", proofMark(settings));

/** Claude's parts, waited for. Nothing for any other agent. */
export async function claudeParts(g: Guide, settings: AgentSettings) {
  if (!usesParts(settings) || claudePartsHere()) return;
  getClaudeParts(settings);
  await finish(g, "claude-parts", "claude-parts", ["Getting the Claude parts. About 400 MB, once."], () => [warn("The Claude parts didn't all arrive."), "Check this Mac's internet connection."]);
}

/** Whether a reply costs the person anything, or uses up something of theirs, so the first one waits for a yes. */
export const hasPrice = (settings: AgentSettings) => Boolean(keyFor(settings)) || withPlan(settings) || settings.id === "antigravity";

/** What the short hello is for, and what replies cost, before anyone pays for one. */
function beforeHello(name: string, provider: string, settings: AgentSettings, why: "first" | "key" | "switch" | "practice"): string[] {
  if (withPlan(settings) || settings.id === "antigravity") return [
    why === "first" ? `Next, ${name} says one short hello to this Mac, and one to your phone.`
      : `${name} says one short hello to this Mac${why === "key" ? "." : ` on the new agent. Your phone stays on the old one until that works.${why === "practice" ? ` Then ${name} says one there too.` : ""}`}`,
    ...(withPlan(settings) ? planLimits(settings) : ["Replies use your Google account's Antigravity quota."]), `Replies stop at ${dailyReplies()} a day. To change that: ${ANYWHERE} limit 50`,
  ];
  const billed = `billed to your ${provider} account`;
  if (why === "key") return [`The key is saved. Next, ${name} says one short hello to this Mac, to check it.`, `It's ${billed}, usually a few cents.`];
  const after = `usually a few cents, more ${settings.folder ? "for a long task" : "in a long thread"}`;
  return [
    ...(why === "switch"
      ? [`${name} says one short hello to this Mac on the new agent. Your phone stays on the old one until that works.`, `It's ${billed}, like every reply after it: ${after}.`]
      : [why === "practice"
          ? `${name} says one short hello to this Mac on the new agent. Your phone stays on the old one until that works. Then ${name} says one there too.`
          : `Next, ${name} says one short hello to this Mac, and one to your phone.`,
        `Both are ${billed}, like every reply after them: ${after}.`]),
    settings.id === "claude" && settings.folder
      ? `One reply stops at 2 dollars, and a day at ${count(dailyReplies(), "reply", "replies")}. To change the day's: ${ANYWHERE} limit 50`
      : `There's no dollar limit on one reply, only a limit on how many a day: ${dailyReplies()}. To change that: ${ANYWHERE} limit 50`,
  ];
}

/**
 * One short real reply on this Mac. A paid one waits for a yes. `trying` is an agent that isn't
 * saved yet: it answers on a server of its own, and the phone's is left alone. Answers the settings
 * that worked, which mending may have changed.
 */
export async function prove(g: Guide, trying?: AgentSettings): Promise<AgentSettings> {
  let settings = trying ?? settingsNow();
  getClaudeParts(settings);
  if (isProven(settings) && (trying || (await server.health())) && (!usesParts(settings) || claudePartsHere())) return settings;
  const name = agentName();
  if (!isProven(settings) && hasPrice(settings)) {
    const paired = !trying && (await server.phoneList().catch(() => [])).length > 0;
    await g.front.ask({ at: "hello", flag: "hello", text: beforeHello(name, keyFor(settings)?.provider ?? "", settings, trying ? (await server.owesHello()) ? "practice" : "switch" : paired ? "key" : "first"), prompt: "Press Return when you're ready:" });
  }
  await claudeParts(g, settings);
  for (;;) {
    if (!trying && !(await server.ensure())) throw noServer();
    if (isProven(settings)) return settings;
    let status = "";
    let answer: server.Proof | undefined;
    const job = trying ? "trial" : "hello";
    const hear = (words: string) => { status = words; };
    if (g.front.keyboard) void (trying ? server.tryOut(settings, hear) : server.proof(hear)).then((a) => (answer = a));
    // A coding agent's command may have to hand back first. As a job it's asked, and billed, once.
    else jobs.start(job, [process.execPath, "--no-warnings", join(serverDir, "guide", "main.ts"), job === "trial" ? "trial" : "proof"]);
    const over = () => { const { state, log } = jobs.look(job); return state === "running" ? undefined : proofFrom(log); };
    await g.front.wait({ at: "hello", for: "mac", every: 100, again: 10, text: [`Asking ${name} to say hello.`], line: () => quiet(status), look: async () => (answer ??= g.front.keyboard ? undefined : over()) });
    jobs.forget(job);
    if (answer!.ok) {
      jobs.note("proof", proofMark(settings));
      g.front.tell(good(`${name} answered in ${count(Math.max(1, Math.round(answer!.ms / 1000)), "second")}.`));
      return settings;
    }
    settings = await mend(g, answer!, trying && settings);
  }
}

/** What the job printed: the reply's answer as one line of JSON. */
function proofFrom(log: string): server.Proof {
  try { return JSON.parse(log.trim().split("\n").at(-1)!); } catch { return { ok: false, code: "unknown", message: "That one didn't go through. Try again." }; }
}

/**
 * The agent couldn't answer. Fixes what can be fixed here, so the caller can try once more, and
 * answers the settings to do it with. `trying` ones aren't saved.
 */
export async function mend(g: Guide, { code, message }: { code: string; message: string }, trying?: AgentSettings): Promise<AgentSettings> {
  const settings = trying ?? settingsNow();
  const key = keyFor(settings);
  if (code === "auth" && key) {
    process.env[key.env] = "";
    const again = await ready(g, settings, true);
    if (!trying) { await save(again); await server.restart(); }
    return again;
  }
  if (code === "billing" && key) {
    if (jobs.once(`billing-${key.env}`)) await open(key.billing);
    await g.front.ask({ at: "credit", text: [warn("The key works, and the account has no credit."), "", `I've opened its billing page: ${key.billing.replace("https://", "")}. Add a little there.`], prompt: "Press Return when it's added:", person: { say: "Then run it again.", wait: 60 } });
    return settings;
  }
  if (code === "auth" && withPlan(settings)) {
    await ready(g, settings); // stops with what's wrong and how to mend it, when the program knows
    throw new Stopped(settings.id, [warn(atMac(message)), ...thenAgain(settings)]);
  }
  if (code === "model" && onPlan(settings)) {
    const { model } = makeAgent(settings);
    if (model !== PLAN_MODEL) {
      g.front.tell(warn(`Your Claude plan doesn't include ${model}, so I'm using ${PLAN_MODEL}.`));
      const usual = { ...settings, model: PLAN_MODEL };
      if (!trying) { await save(usual); await server.restart(); }
      return usual;
    }
  }
  if (code === "server") throw new Stopped(code, [warn("The new agent's server didn't start."), ...(message ? [quiet(`What it said: ${message}`)] : [])], `${COMMAND} agent`);
  if (code === "daily_limit" || code === "no_folder" || code === "unsafe" || code === "not_installed" || code === "model") throw new Stopped(code, [warn(atMac(message))], code === "daily_limit" ? `${COMMAND} limit 500` : `${COMMAND} agent`);
  await g.front.ask({ at: "hello", text: [warn(atMac(message))], prompt: "Press Return to try again:", person: { say: "Then run it again.", wait: 60 } });
  return settings;
}
