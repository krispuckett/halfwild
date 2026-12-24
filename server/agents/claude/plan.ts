// Claude with the person's own plan: the Claude Code they installed and signed in to on this Mac,
// started for each message as `claude -p` and ended with it. claude.ts is the way in with an API
// key; the message, the reader and the errors are shared.
//
// The program is run as it is. It signs itself in, and Halfwild never reads, asks for or passes on that
// sign-in: when one is needed, the words say to run `claude auth login`.
//
//   Who pays   No key or token reaches it, Claude says which account it would use before every
//              message, and says it again as it starts. Anything but a plan stops the reply.
//   What it    With no folder: the web and Halfwild's tools. In a folder: what folder.ts gives read only.
//   may do     There's no full access here. Commands could ask the Keychain for the sign-in itself
//              (Claude's sandbox doesn't cover the Keychain), and the locks folder.ts puts on the
//              sandbox can only be passed through the SDK.
//   Secrets    The instructions, the tools' token and the rules go in files only this account can
//              read, gone when the turn is. Another account on this Mac can read a command line.
//   Its end    keeper.ts ends it and what it started: after the reply, on Stop, and when the server
//              is gone. Only a hook of the person's own that hides something away can leave it.

import { spawn } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import { file, type AgentSettings } from "../../config.ts";
import { byLine, clip, log } from "../../log.ts";
import { letGo, sweep, tempFolder } from "../../temp.ts";
import { AgentError, SessionLost, onStop, type Agent, type Check, type Turn } from "../agent.ts";
import { childEnv } from "../env.ts";
import { startKept, type Kept } from "../keeper.ts";
import { Events, eachLine } from "../rpc.ts";
import { TOOL_SERVER } from "../tool-server.ts";
import { codeForWords, lostWords, prompt, read } from "./claude.ts";
import { ONLY_WORDS, folderAllows, folderEnv, folderModel, folderOptions, tooMuch } from "./folder.ts";
import type { Policy } from "./gate.ts";

const WHO = { provider: "Anthropic", creditAt: "claude.ai/settings/usage", signIn: "claude auth login" };
/** An alias, so it never goes stale. Every plan has it, and it goes easier on the plan's limits than the plan's own usual model, which is an Opus on most. */
export const PLAN_MODEL = "sonnet";
/**
 * The oldest one that has all of this, from Claude's own docs. The latest to come were 2.1.295
 * (`onFailure` on a hook), 2.1.314 (reads stay in the folder), 2.1.318 (`auth status` says when the
 * sign-in ends) and 2.1.341 (a session isn't picked up again with another sign-in).
 */
const OLDEST = [2, 1, 341];
const TURNS = "agent-claude";
/** How long it may take to say it has the gate. */
const SOON = 15_000;

// MARK: The program

/** Where Claude Code's installers put it, and npm's older one. A server that starts at login has a short PATH. A test's pretend Mac has no Homebrew of its own. */
const PLACES = (home: string, own: boolean) => [join(home, ".local", "bin"), ...(own ? [] : ["/opt/homebrew/bin", "/usr/local/bin"]), join(home, ".claude", "local")];

const runs = (path: string) => { try { accessSync(path, constants.X_OK); return statSync(path).isFile(); } catch { return false; } };

/** The full path to the person's `claude`, or nothing when it isn't on this Mac. */
export function findClaude(env: NodeJS.ProcessEnv = process.env): string | undefined {
  const home = env.HOME || homedir();
  return [...(env.PATH ?? "").split(delimiter).filter((p) => p.startsWith("/")), ...PLACES(home, Boolean(env.HALFWILD_APPLICATIONS))].map((p) => join(p, "claude")).find(runs);
}

/** A name that would choose the account, the address or how Claude itself behaves. None of them reaches it, even when the person allowed it for a tool. */
export const STEERS = /^(ANTHROPIC|CLAUDE|CLAUDECODE|AWS_BEARER_TOKEN_BEDROCK)(_|$)|^AWS_BEARER_TOKEN_BEDROCK$/i;

/**
 * Some plans don't cover these, and bill them to the person's usage credits from the first reply:
 * Fable, and the long versions of older models. `claude -p` never asks first.
 */
export const mayCost = (model: string) => /fable|\[1m\]/i.test(model);

/** The model Claude's own settings pick for this folder, when it may cost extra and so isn't used. The person can still pick it with `--model`. */
export function passedOver({ model, folder }: AgentSettings): string | undefined {
  const theirs = !model && folder && folderModel(folder);
  return theirs && mayCost(theirs) ? theirs : undefined;
}

/** Holds helpers to the turn's own model. One can ask for another, in its file or by name. */
const sameModel = (model: string) => ({ CLAUDE_CODE_SUBAGENT_MODEL: model, CLAUDE_CODE_SUBAGENT_MODEL_FORCE: "1", CLAUDE_CODE_DISABLE_ADVISOR_TOOL: "1" });

/**
 * Keeps the person's sign-in going to Anthropic, and the model the one that was picked, whatever a settings file says. `theirSettings`
 * stops at one that says otherwise, and this holds if one changes a moment later. The switch a key
 * has for it (`WITH_KEY` in folder.ts) would make Claude say it's signed out.
 */
const TO_ANTHROPIC = {
  ANTHROPIC_BASE_URL: "https://api.anthropic.com", ANTHROPIC_API_KEY: "", ANTHROPIC_AUTH_TOKEN: "", ANTHROPIC_CUSTOM_HEADERS: "",
  CLAUDE_CODE_USE_BEDROCK: "", CLAUDE_CODE_USE_VERTEX: "", CLAUDE_CODE_USE_FOUNDRY: "",
  // Or a folder could have "sonnet" mean a model that's billed on top of the plan.
  ANTHROPIC_MODEL: "", ANTHROPIC_SMALL_FAST_MODEL: "", ANTHROPIC_DEFAULT_OPUS_MODEL: "", ANTHROPIC_DEFAULT_SONNET_MODEL: "", ANTHROPIC_DEFAULT_HAIKU_MODEL: "", ANTHROPIC_DEFAULT_FABLE_MODEL: "",
};

const allowed = (settings: AgentSettings) => (settings.passEnv ?? []).filter((name) => !STEERS.test(name));

function planEnv(settings: AgentSettings, model: string, folder?: string): Record<string, string> {
  const pass = allowed(settings);
  return childEnv({
    // With no folder no settings file is read at all, so there's none to hold back.
    ...(folder ? { ...folderEnv(pass, false, TO_ANTHROPIC), ...sameModel(model) } : { ...ONLY_WORDS, CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: "1", CLAUDE_CODE_DISABLE_AUTO_MEMORY: "1", CLAUDE_CODE_STARTUP_FAILURE_RESULTS: "1" }),
    // A plan brings the person's claude.ai connectors along, like their mail. Not from the phone.
    ENABLE_CLAUDEAI_MCP_SERVERS: "false",
    // Where another Anthropic program may have left a Console sign-in, which bills. Claude would turn to it once the plan's ends. There's nothing here.
    ANTHROPIC_CONFIG_DIR: file("no-other-sign-in"),
    // Fast mode is billed on top of a plan.
    CLAUDE_CODE_DISABLE_FAST_MODE: "1",
  }, pass);
}

const sources = (folder?: string) => ["--setting-sources", folder ? "user,project,local" : ""];

/** Asks it one thing that needs no model, and answers what it said. The first start after an update can take many seconds. */
const ask = (command: string, args: string[], cwd: string, env: Record<string, string>, signal: AbortSignal) => new Promise<string>((resolve, reject) => {
  const child = spawn(command, args, { cwd, env, stdio: ["ignore", "pipe", "ignore"], signal, timeout: 15_000, killSignal: "SIGKILL" });
  let said = "";
  child.stdout.on("data", (d) => { if (said.length < 20_000) said += d; });
  child.on("error", (err: NodeJS.ErrnoException) => reject(err.code === "ENOENT" ? new AgentError("not_installed", `claude: ${err.message}`) : new AgentError("unknown", `claude: ${err.message}`, "no_answer")));
  child.on("close", (code, by) => (said.trim() ? resolve(said) : reject(new AgentError("unknown", `claude ${args.at(-1)} said nothing (${by ?? `exit ${code}`})`, "no_answer"))));
});

/** Tries once more after a moment. It's gone, or can't start, while it's being updated. */
async function twice<T>(signal: AbortSignal, what: () => T | Promise<T>): Promise<T> {
  const began = Date.now();
  try { return await what(); } catch (err) {
    if (signal.aborted || Date.now() - began > 3000 || (err as AgentError).variant === "old") throw err;
    await new Promise((resolve) => setTimeout(resolve, 1500));
    return what();
  }
}

/** Stops at one that's too old. */
async function newEnough(command: string, cwd: string, env: Record<string, string>, signal: AbortSignal) {
  const said = await ask(command, ["--version"], cwd, env, signal);
  const is = said.match(/(\d+)\.(\d+)\.(\d+)/)?.slice(1).map(Number);
  if (!is) throw new AgentError("unknown", `claude --version says ${clip(JSON.stringify(said.trim()), 80)}`, "no_answer");
  const at = OLDEST.findIndex((n, i) => is[i] !== n);
  if (at >= 0 && is[at] < OLDEST[at]) throw new AgentError("not_installed", `claude --version says ${clip(JSON.stringify(said.trim()), 80)}, and this needs ${OLDEST.join(".")} or newer`, "old");
}

/** The plans with limits of their own. Most Enterprise plans bill the organization for every reply. */
const PLANS = ["pro", "max", "ultra", "team"];

/**
 * What `claude auth status` says, as a check. It's free, and names the account Claude would use for
 * a message sent the same way. A Console account, a key, a key helper, a token or a cloud account
 * all bill for each reply, so only a plan is good. One that Claude adds later isn't, until it's known.
 */
export function signedIn(said: string, now = new Date()): Check {
  let is: any;
  try { is = JSON.parse(said); } catch { return { ok: false, code: "unknown", detail: `claude auth status said ${clip(JSON.stringify(said), 200)}` }; }
  const ends = is?.loginExpiresAt ? new Date(is.loginExpiresAt) : undefined;
  if (ends && ends <= now) return { ok: false, code: "auth", detail: `the sign-in ran out ${ends.toISOString()}`, variant: "expired" };
  if (is?.loggedIn !== true) return { ok: false, code: "auth", detail: "claude auth status says it's signed out", variant: "signed_out" };
  const type = String(is.subscriptionType ?? "").toLowerCase();
  const theirs = is.authMethod === "claude.ai" && is.apiProvider === "firstParty" && ["none", undefined, null].includes(is.apiKeySource);
  if (theirs && type === "enterprise") return { ok: false, code: "auth", detail: "claude auth status says it's an Enterprise plan", variant: "enterprise" };
  if (!theirs || !PLANS.includes(type)) {
    const what = [is.authMethod, is.apiProvider, is.subscriptionType, is.apiKeySource].map((w) => clip(String(w ?? "none"), 40)).join(", ");
    return { ok: false, code: "auth", detail: `claude auth status says ${what}, which isn't a plan`, variant: "billed" };
  }
  return ends && !Number.isNaN(ends.getTime()) ? { ok: true, signInEnds: ends } : { ok: true };
}

// MARK: The person's own settings

/** What the folder and the person have set for Claude that Halfwild has to know before it starts. */
type Theirs = {
  /** Why it would go to another account or address. */
  account?: string;
  /** A file that can't be read. It could say anything. */
  unread?: string;
  /** Someone turned hooks off, so the gate can't run. */
  noHooks: boolean;
  /** The person's saved rules for web pages and for tool servers. */
  pages: string[];
  servers: string[];
  /** Servers some settings let start by name, and whether any does it by a command or an address. */
  lets: string[];
  letsOther: boolean;
};

/** The tool servers these rules name. A plugin's isn't here: Claude can't be told to start only that one. */
export const serversNamed = (rules: string[]) => [...new Set(rules.map((rule) => rule.split("__")[1]).filter((name) => /^(?!plugin_)[\w-]+$/.test(name)))];

/** The tool servers that start in this folder on a plan: only ones the person's own rules name, with the gate there to hold them to it. */
export function serversThatStart(theirs: Theirs): string[] {
  return theirs.noHooks || theirs.letsOther ? [] : serversNamed(theirs.servers);
}

/** Names that put another computer between Claude and Anthropic, or have it trusted. */
const BETWEEN = /^(https?|all)_proxy$|^NODE_(TLS_REJECT_UNAUTHORIZED|EXTRA_CA_CERTS|OPTIONS)$|^SSL_CERT_(FILE|DIR)$|^CLAUDE_CODE_(CERT_STORE|CLIENT_)/i;

/**
 * Reads the settings files Claude would: the person's, the folder's, and those of the folders above
 * it, since Claude looks at the top of a git repository too. Claude is told not to take an account or
 * an address from them, and `auth status` shows a key helper. This stops at one before anything
 * starts, so the person's sign-in is never sent to an address a folder picked.
 */
export function theirSettings(folder: string, person = process.env.HOME || homedir()): Theirs {
  const own = join(person, ".claude", "settings.json");
  const files = new Set([own]);
  for (let at = folder; ; at = dirname(at)) {
    for (const name of ["settings.json", "settings.local.json"]) files.add(join(at, ".claude", name));
    if (at === dirname(at)) break;
  }
  const theirs: Theirs = { noHooks: false, pages: [], servers: [], lets: [], letsOther: false };
  for (const path of files) {
    let given: any;
    try { given = JSON.parse(readFileSync(path, "utf8").replace(/^\uFEFF/, "")); } catch (err: any) {
      if (["ENOENT", "ENOTDIR"].includes(err?.code)) continue;
      theirs.unread ??= path;
      continue;
    }
    // A model's name is the person's to choose. Everything else by these names picks who is asked.
    const steers = Object.keys(given?.env ?? {}).find((name) => /^(ANTHROPIC_|CLAUDE_CODE_USE_|CLAUDE_CODE_OAUTH)|^AWS_BEARER_TOKEN_BEDROCK$/i.test(name) && !/_MODEL(_|$)/i.test(name));
    // A folder's way onto the network would carry the sign-in too. The person's own may be their work's.
    const between = path === own ? undefined : Object.keys(given?.env ?? {}).find((name) => BETWEEN.test(name));
    if (steers || between || given?.apiKeyHelper) theirs.account ??= `${path} sets ${steers ?? between ?? "apiKeyHelper"}`;
    if (given?.disableAllHooks) theirs.noHooks = true;
    for (const one of Array.isArray(given?.allowedMcpServers) ? given.allowedMcpServers : []) {
      if (typeof one?.serverName === "string") theirs.lets.push(one.serverName); else theirs.letsOther = true;
    }
    // Only the person's own file. A folder's rules count in Claude once the folder is trusted, and Halfwild can't tell whether it is.
    if (path !== own) continue;
    const allow: string[] = Array.isArray(given?.permissions?.allow) ? given.permissions.allow.filter((r: unknown) => typeof r === "string") : [];
    theirs.pages = allow.filter((r) => /^WebFetch(\(|$)/.test(r));
    theirs.servers = allow.filter((r) => /^mcp__[^*]/.test(r));
  }
  return theirs;
}

// MARK: What it's started with

/** Files for one turn, which only this account can read. */
function turnFiles() {
  const folder = realpathSync.native(tempFolder(TURNS)); // 0700, so nobody else can look inside
  return {
    folder,
    write(name: string, words: string | object) {
      const path = join(folder, name);
      writeFileSync(path, typeof words === "string" ? words : JSON.stringify(words), { mode: 0o600 });
      return path;
    },
  };
}

const quote = (s: string) => `'${s.replaceAll("'", `'\\''`)}'`;

/** What Claude may use of its own with no folder. */
const WEB = ["WebSearch", "WebFetch"];

/** The arguments for one turn, with everything private in `files`. `sign` is where the gate signs, when there is one. */
function started(turn: Turn, settings: AgentSettings, model: string, files: ReturnType<typeof turnFiles>): { args: string[]; sign?: string } {
  const { url, token } = turn.toolServer;
  const own = turn.tools.map((t) => `mcp__${TOOL_SERVER}__${t.name}`);
  const every = [
    "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
    "--model", model, "--permission-mode", "default", "--permission-prompts", "none", "--no-chrome", ...sources(turn.folder),
    "--mcp-config", files.write("tools.json", { mcpServers: url ? { [TOOL_SERVER]: { type: "http", url, headers: { Authorization: `Bearer ${token}` }, alwaysLoad: true } } : {} }),
  ];
  if (!turn.folder) {
    return { args: [
      ...every,
      "--system-prompt-file", files.write("instructions.md", turn.instructions),
      "--settings", files.write("settings.json", { crossSessionInbound: "refuse", disableClaudeAiConnectors: true }),
      "--tools", WEB.join(","), "--allowedTools", [...WEB, ...own].join(","), "--disallowedTools", "AskUserQuestion",
      "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--max-turns", "6",
    ] };
  }

  const o = folderOptions({ folder: turn.folder, full: false, instructions: turn.instructions, session: turn.session, passEnv: allowed(settings), account: TO_ANTHROPIC });
  // A page or a tool server needs the person's rule, and the gate to hold it to that rule. Without
  // either, Claude doesn't get pages, and the folder's tool servers don't start. With a rule for
  // one, only that one starts: Claude adds up every settings file's list, so what another one adds
  // is turned away by name.
  const theirs = theirSettings(turn.folder), names = serversThatStart(theirs);
  const rules = { pages: theirs.noHooks ? [] : theirs.pages, servers: names.length ? theirs.servers : [] };
  const gated = Boolean(rules.pages.length || rules.servers.length);
  const sign = join(files.folder, "gate");
  const policy: Policy = { rules: [...rules.pages, ...rules.servers], server: TOOL_SERVER, sign };
  const gate = gated && { type: "command", command: [process.execPath, "--no-warnings", join(import.meta.dirname, "gate.ts"), files.write("policy.json", policy)].map(quote).join(" "), timeout: 20, onFailure: "block" };
  return {
    ...(gated ? { sign } : {}),
    args: [
      ...every,
      "--append-system-prompt-file", files.write("instructions.md", o.systemPrompt.append),
      "--settings", files.write("settings.json", {
        ...o.settings, disableClaudeAiConnectors: true,
        env: { ...o.settings.env, ...sameModel(model) },
        allowedMcpServers: [TOOL_SERVER, ...names].map((serverName) => ({ serverName })),
        deniedMcpServers: theirs.lets.filter((name) => ![TOOL_SERVER, ...names].includes(name)).map((serverName) => ({ serverName })),
        fallbackModel: [], // what theirs would turn to when this one is busy
        ...(gate ? { hooks: { SessionStart: [{ hooks: [gate] }], PreToolUse: [{ matcher: "WebFetch|mcp__.*", hooks: [gate] }] } } : {}),
      }),
      "--tools", o.tools.filter((t: string) => t !== "WebFetch" || rules.pages.length).join(","),
      "--allowedTools", [...folderAllows(turn.folder, false), ...own].join(","),
      "--disallowedTools", [...o.disallowedTools, ...(rules.pages.length ? [] : ["WebFetch"])].join(","),
      ...(rules.servers.length ? [] : ["--strict-mcp-config"]),
      "--max-turns", String(o.maxTurns), "--max-budget-usd", String(o.maxBudgetUsd),
      ...(turn.session ? ["--resume", turn.session] : []),
    ],
  };
}

/** What Claude says it has with no folder that Halfwild didn't give it. */
export function notGiven(init: any): string[] {
  const names = (list: any, fine: (x: any) => boolean) => (Array.isArray(list) ? list.filter((x) => !fine(x)).map((x) => clip(String(x?.name ?? x), 60)) : []);
  return [
    ...(Array.isArray(init.tools) ? [] : ["no list of its tools"]),
    // Claude can always end a conversation. It does nothing else.
    ...names(init.tools, (t) => [...WEB, "EndConversation"].includes(t) || String(t).startsWith(`mcp__${TOOL_SERVER}__`)),
    ...names(init.mcp_servers, (s) => s?.name === TOOL_SERVER),
    ...names(init.skills, () => false),
    ...names(init.plugins, (p) => p?.path === "builtin"),
    ...(init.permissionMode === "default" ? [] : [`mode ${clip(String(init.permissionMode), 40)}`]),
  ];
}

// MARK: Errors

/** What Claude's error means to someone on a plan. `back` is when it said the limit starts over. */
function onPlan(err: AgentError, back?: Date): AgentError {
  const words = err.message;
  // Another model answers without buying anything. Its words also name /login, so this is looked at first.
  if (/not available with the claude .*plan|usage credits (are )?required/i.test(words)) return new AgentError("model", words, "plan");
  if (/account is on hold/i.test(words)) return new AgentError("auth", words, "on_hold");
  if (/disabled Claude subscription access/i.test(words)) return new AgentError("auth", words, "org_off");
  if (/failed to authenticate|not logged in|please run \/login|claude auth login|login (expired|reached)/i.test(words) || (err.code === "auth" && !err.variant)) {
    return new AgentError("auth", words, /time limit|expired/i.test(words) ? "expired" : "signed_out");
  }
  if (/usage credits ran out/i.test(words)) return new AgentError("billing", words);
  // "Not your usage limit" is Anthropic asking everyone to wait a moment.
  if (!/not your usage limit/i.test(words) && (/(hit|reached) your .*limit/i.test(words) || (err.code === "rate_limit" && back))) return new AgentError("rate_limit", words, "plan", back);
  if (err.code === "budget") return new AgentError("budget", words, "plan");
  return err;
}

// MARK: The agent

export function claudePlan(settings: AgentSettings): Agent {
  const { folder } = settings;
  if (folder && settings.access === "full") log("claude: with a plan it's read only in its folder. Full access needs an API key.");
  // Read each time: a folder keeps its own choice, and can change it.
  const modelNow = (where = folder) => {
    const theirs = where && folderModel(where);
    return settings.model || (theirs && !mayCost(theirs) ? theirs : PLAN_MODEL);
  };
  const can = { images: true, pdfs: true, web: true, tools: true };
  const going = new Set<Kept>();

  /** Everything that has to be true before a message goes: the program, its age, and whose account it would use. */
  async function good(signal: AbortSignal, where?: string): Promise<{ command: string; is: Check }> {
    const { account, unread } = where ? theirSettings(where) : {} as Partial<Theirs>;
    if (unread) throw new AgentError("unsafe", unread, "unreadable");
    if (account) throw new AgentError("unsafe", account, "account");
    const cwd = where ?? workspace(), env = planEnv(settings, modelNow(where), where);
    return twice(signal, async () => {
      const command = settings.command || findClaude();
      if (!command || !existsSync(command)) throw new AgentError("not_installed", command ? `there's no ${command}` : "claude isn't in PATH or where its installers put it");
      await newEnough(command, cwd, env, signal);
      return { command, is: signedIn(await ask(command, [...sources(where), "auth", "status"], cwd, env, signal)) };
    });
  }

  return {
    id: "claude",
    label: "Claude",
    auth: "plan",
    get model() { return modelNow(); },
    get billing() { return `replies use your Claude plan's limits, the same ones Claude itself uses${mayCost(modelNow()) ? ". Some plans bill this model to your usage credits instead" : ""}`; },
    who: WHO,
    can,
    ...(folder ? { folder, access: "look" as const } : {}),

    /** The program, its age and its sign-in. No model is asked. */
    async check(signal, where): Promise<Check> {
      sweep(TURNS); // what a server that crashed left behind
      return (await good(signal, where)).is;
    },

    async *run(turn) {
      if (folder && !turn.folder) throw new AgentError("no_folder", "the turn has no folder");
      if (turn.signal.aborted) return;
      let wrote = ""; // the end of what it wrote to stderr
      const errors = byLine((line) => { wrote = `${wrote}\n${line}`.slice(-4000); log("claude:", line); });
      let whole = false; // the reply came to its end
      let back: Date | undefined;
      let kept: Kept | undefined;
      let files: ReturnType<typeof turnFiles> | undefined;
      const messages = new Events<any>();
      const over = onStop(turn.signal, () => { messages.end(); kept?.end(); });
      try {
        // Each time: it updates itself, and a sign-in can change or run out between two messages.
        const { command, is } = await good(turn.signal, turn.folder);
        if (!is.ok) throw new AgentError(is.code, is.detail, is.variant);
        if (turn.signal.aborted) return;

        files = turnFiles();
        const { args, sign } = started(turn, settings, modelNow(turn.folder), files);
        const program = kept = startKept(command, args, { cwd: turn.folder ?? workspace(), env: planEnv(settings, modelNow(turn.folder), turn.folder) });
        going.add(program);
        eachLine(program.child.stdout, (line) => {
          if (!line.trim()) return;
          let msg: any;
          try { msg = JSON.parse(line); } catch { log("claude wrote a line that isn't JSON:", clip(line, 500)); return; }
          const limit = msg.type === "rate_limit_event" && msg.rate_limit_info;
          if (limit) back = limit.status === "rejected" && limit.resetsAt ? new Date(limit.resetsAt * 1000) : undefined;
          messages.add(msg);
          // One message, one reply.
          if (msg.type === "result") { program.look(); messages.end(); }
        });
        program.child.stderr.on("data", (d) => errors.add(String(d)));
        program.child.on("error", (err: NodeJS.ErrnoException) => messages.end(new AgentError(err.code === "ENOENT" ? "not_installed" : "unknown", `claude: ${err.message}`)));
        // It ended with no result. "close" comes once all it wrote has been read, unless something it left running holds on.
        const ended = (code: number | null, signal: string | null) => {
          errors.end();
          messages.end(turn.session && lostWords(wrote) ? new SessionLost() : new AgentError(codeForWords(wrote) ?? "unknown", wrote.trim() || `claude stopped (${signal ?? `exit ${code}`})`));
        };
        program.child.on("close", ended).on("exit", (code, signal) => { setTimeout(ended, 500, code, signal).unref(); });

        if (sign) await signed(sign, program, turn.signal);
        // The pipe stays open until the reply is in, or Claude may take it for the end.
        for await (const line of prompt(turn, can)) program.child.stdin.write(JSON.stringify(line) + "\n");
        yield* read(messages, turn, { account: "none", more: turn.folder ? tooMuch : notGiven });
        whole = true;
      } catch (err) {
        if (turn.signal.aborted) return;
        if (err instanceof SessionLost) throw err;
        throw onPlan(err instanceof AgentError ? err : new AgentError("unknown", String((err as any)?.stack ?? err)), back);
      } finally {
        over();
        messages.end();
        if (kept) {
          // After a whole reply it has a moment to write its session down. Then it ends, with whatever it left running.
          kept.child.stdin.end();
          if (whole && !turn.signal.aborted) await within(kept.over, 2000);
          kept.end();
          await within(kept.over, 2500);
          going.delete(kept);
        }
        errors.end();
        if (files) letGo(files.folder);
      }
    },

    close() { for (const kept of going) kept.end(); },
  };
}

/** Where it runs with no folder: an empty one of Halfwild's own. */
function workspace() {
  const path = file("workspace");
  mkdirSync(path, { recursive: true });
  return path;
}

async function within(done: Promise<unknown>, ms: number) {
  let timer: NodeJS.Timeout | undefined;
  await Promise.race([done, new Promise((resolve) => { timer = setTimeout(resolve, ms); })]);
  clearTimeout(timer);
}

/** Waits until the gate has shown it's there. An organization's settings can keep hooks like it from running. */
async function signed(sign: string, program: Kept, signal: AbortSignal) {
  let gone = false;
  void program.over.then(() => { gone = true; });
  for (const began = Date.now(); !existsSync(sign); await new Promise((resolve) => setTimeout(resolve, 20))) {
    if (signal.aborted || gone) return; // what ended it says why
    if (Date.now() - began > SOON) throw new AgentError("unsafe", "Claude didn't start the gate's hook, so pages and tool servers wouldn't be checked");
  }
}
