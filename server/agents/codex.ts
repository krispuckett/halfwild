// The person's own Codex: `codex app-server` over stdio (rpc.ts). In their folder with their own
// OpenAI key, or on the ChatGPT sign-in they made in it, in a folder or with none.
//
// With a key one Codex runs for every turn and starts again if it goes away. Each of Halfwild's threads
// is a Codex thread, picked up again by its id. Codex reads the folder's AGENTS.md and skills and the
// person's own ~/.codex, as it does at their desk, and Halfwild holds it to what they chose:
//   look  no commands at all, so nothing is changed. It reads the folder with codex-read.ts
//   full  it changes files in the folder and runs commands, inside Codex's own sandbox
// Codex can take its limits from other settings on the Mac. So each thread is checked before
// anything is sent to it, and a turn stops when its limits aren't the ones asked for here.
//
// The key goes in Codex's environment under a name of its own, and Codex is told to leave names
// like it out of every command it runs. A ChatGPT sign-in Codex already has is never read or used.
//
// On a ChatGPT sign-in (auth "chatgpt"):
//   Who pays   No key reaches Codex. It signs itself in, and Halfwild never reads, asks for or passes
//              on that sign-in. Codex says whose account it would use before every message, and says
//              so when that changes. Anything but a plan stops the reply.
//   Where to   Codex's own `openai` provider, at its own address. Settings that point it anywhere
//              else, and that Halfwild can't win over, stop it before a thread is opened.
//   What it    In a folder, look. There's no full access: a command could reach the sign-in. With
//   may do     no folder it has the web and Halfwild's tools, and no files, commands or tool servers.
//
// The protocol is from openai/codex, codex-rs/app-server-protocol, at rust-v0.179.0, and what a plan
// needs was read at rust-v0.180.0. The settings were tried for free on a real Codex 0.166.0
// (test/agents/codex.real.test.ts).

import { lstatSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmdirSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { homedir, tmpdir } from "node:os";
import { isAbsolute, join } from "node:path";
import type { AgentSettings } from "../config.ts";
import { AgentError, notBuilt, onStop, SessionLost, type Agent, type AgentEvent, type Check, type Code, type Turn, type Variant } from "./agent.ts";
import { READ_RULES, READ_TOOLS, readTool } from "./codex-read.ts";
import { childEnv } from "./env.ts";
import { NEVER_READ, halfwildFolders } from "./folder.ts";
import { fileWords, photoWords, promptText } from "./prompt.ts";
import { Events, Program, RpcError } from "./rpc.ts";
import { TOOL_SERVER } from "./tool-server.ts";
import { steps } from "./words.ts";
import { clip, hide, log } from "../log.ts";
import { letGo } from "../temp.ts";

const WHO = { provider: "OpenAI", creditAt: "platform.openai.com" };
const ON_PLAN = { provider: "OpenAI", signIn: "codex login", plan: "ChatGPT" };
const CAN = { images: true, pdfs: false, web: true, tools: true };
const API = "https://api.openai.com/v1";
/** Where Codex takes a ChatGPT sign-in, as it comes. */
const CHATGPT = "https://chatgpt.com/backend-api/";

/** The oldest Codex these settings were tried on. */
export const OLDEST = [0, 166];

/** Where the key is in Codex's environment. Not OPENAI_API_KEY: a ~/.codex/.env would replace that one. */
export const KEY_NAME = "AGENT_OPENAI_API_KEY";

/** The limits' name in Codex. Part of it is random, so no settings file can already hold it and add to it. */
export const PROFILE = `${TOOL_SERVER}-${randomBytes(6).toString("hex")}`;

/** How long Codex has for a question that's free. Some go to OpenAI first, and the whole check has 20 seconds. */
const SOON = 8_000;

const FULL_ON_PLAN = "full access needs an OpenAI key: on a ChatGPT sign-in a command could reach the sign-in itself";

/** For tests: another key, another OpenAI, and what the free check asks with. */
export type Parts = { key?: () => string | undefined; base?: string; fetch?: typeof fetch };

// MARK: What Codex is told

/** A value as Codex's -c takes it: TOML, all on one line. */
function toml(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(toml).join(", ")}]`;
  if (value && typeof value === "object") return `{${Object.entries(value).map(([k, v]) => `${JSON.stringify(k)} = ${toml(v)}`).join(", ")}}`;
  return JSON.stringify(value);
}

/** What holds for the whole program, whoever pays. */
const everywhere = (look: boolean) => ({
  shell_environment_policy: { inherit: "core", ignore_default_excludes: false },
  features: {
    shell_tool: !look,
    // It copies the environment, key and all, into a file that commands load.
    shell_snapshot: false,
    // These would keep working, and billing, with nobody asking. Helpers do it after a reply and after Stop.
    goals: false, memories: false, multi_agent: false, multi_agent_v2: false,
    // The ones that need a ChatGPT sign-in, or this Mac's screen.
    apps: false, computer_use: false, browser_use: false,
    // It costs more for each reply.
    fast_mode: false,
    // Without internet it would try for ever.
    unbounded_connection_retries: false,
  },
  // Helpers again: from 0.179 a model can ask for them itself, and only this one says no to that.
  "agents.enabled": false,
  // How long a quiet thread keeps its tool servers running.
  thread_unload_delay_secs: 600,
});

/** Settings for the whole program. They win over every settings file of the person's. Nothing secret: a command line can be seen by others on the Mac. */
const asArgs = (settings: Record<string, unknown>) => ["app-server", ...Object.entries(settings).flatMap(([k, v]) => ["-c", `${k}=${toml(v)}`])];

export function programArgs(look: boolean, base = API): string[] {
  return asArgs({
    // OpenAI, with Halfwild's key. The sign-in in ~/.codex is neither read nor changed.
    cli_auth_credentials_store: "ephemeral",
    model_provider: TOOL_SERVER,
    [`model_providers.${TOOL_SERVER}`]: {
      name: "OpenAI key", base_url: base, env_key: KEY_NAME, wire_api: "responses", requires_openai_auth: false,
      request_max_retries: 2, stream_max_retries: 2,
    },
    ...everywhere(look),
  });
}

/**
 * Where a plan's replies go: Codex's own provider, at its own address. An empty openai_base_url is
 * Codex as it comes. `elsewhere` checks that these held. The way they sign in is never set here
 * (forced_login_method): Codex signs the person out when it doesn't match.
 */
const TO_CHATGPT = { model_provider: "openai", openai_base_url: "", chatgpt_base_url: CHATGPT };

/** The same for a ChatGPT sign-in. `bare` is with no folder, where nothing of the person's own setup comes along. */
export function planArgs(bare: boolean): string[] {
  const { features, ...rest } = everywhere(true);
  return asArgs({
    ...TO_CHATGPT, ...rest,
    // The phone can't show a picture it makes, and each one uses up the plan.
    features: { ...features, image_generation: false, ...(bare ? { plugins: false, hooks: false } : {}) },
    ...(bare ? {
      // No instructions from a folder or one above it, no skills, and no program to run after a reply.
      project_doc_max_bytes: 0, project_root_markers: [], "skills.include_instructions": false, notify: [],
      // Both tell the model about a folder, and there is none.
      include_environment_context: false, include_permissions_instructions: false,
    } : {}),
  });
}

/** The person's own Codex sign-in and keys, by every path that leads there. */
function saved(): string[] {
  const homes = [join(process.env.HOME || homedir(), ".codex"), process.env.CODEX_HOME].filter((h) => h !== undefined && isAbsolute(h)) as string[];
  const real = (path: string) => { try { return realpathSync.native(path); } catch { return path; } };
  return [...new Set(homes.flatMap((h) => ["auth.json", ".env"].flatMap((f) => [join(h, f), join(real(h), f), real(join(h, f))])))];
}

/** What Codex may read and change. Whatever isn't named here, look can't open. */
export function limits(look: boolean): object {
  const never = Object.fromEntries(NEVER_READ.map((glob) => [glob, "deny"]));
  const halfwild = Object.fromEntries(halfwildFolders().map((path) => [path, "deny"]));
  const theirs = Object.fromEntries(saved().map((path) => [path, "deny"]));
  return look
    ? { filesystem: { ":minimal": "read", ":workspace_roots": { ".": "read", ...never }, ...halfwild }, network: { enabled: false } }
    : { extends: ":workspace", filesystem: { ":workspace_roots": { ".": "write", ...never }, ...halfwild, ...theirs }, network: { enabled: false } };
}

/** Halfwild's own tools, as Codex takes a tool server. */
const ours = ({ url, token }: Turn["toolServer"]) => ({
  url, http_headers: { Authorization: `Bearer ${token}` },
  default_tools_approval_mode: "approve", omit_tools_from: ["deferred", "code_mode"],
});

/** Everything a thread starts or goes on with. `own` is the person's Codex settings, as Codex reads them. */
export function threadSettings(turn: Turn, folder: string, look: boolean, own: any, model?: string | null, provider = TOOL_SERVER): Record<string, any> {
  const { url } = turn.toolServer;
  return {
    ...(model ? { model } : {}),
    modelProvider: provider,
    // `cwd` is left out: it's where Codex was started. Sending it with full would write the folder
    // into ~/.codex as trusted, which is the person's to decide.
    runtimeWorkspaceRoots: [folder],
    permissions: PROFILE,
    // Nothing is ever asked: what would need a yes is refused.
    approvalPolicy: "never",
    approvalsReviewer: "user",
    developerInstructions: [own?.developer_instructions, turn.instructions, look ? READ_RULES : ""].filter(Boolean).join("\n\n"),
    config: {
      permissions: { [PROFILE]: limits(look) },
      // Without it Codex can't say what's on in this thread, unless the person chose a sandbox of their own.
      default_permissions: PROFILE,
      // OpenAI's own copy of the web. A page can't make it open an address of its choosing.
      web_search: own?.web_search === "disabled" ? "disabled" : "cached",
      ...(url ? { [`mcp_servers.${TOOL_SERVER}`]: ours(turn.toolServer) } : {}),
    },
  };
}

/** Codex always hands on the person's own ~/.codex/AGENTS.md, and no setting stops it. */
const NO_FOLDER = "There's no folder here: no files, and no commands. If you're shown an AGENTS.md, it's for their coding work, so leave it aside.";

/** The same with no folder: the voice is Halfwild's alone, and the person's own tool servers stay off. */
export function bareSettings(turn: Turn, own: any, model?: string | null): Record<string, any> {
  const off = Object.fromEntries(Object.keys(own?.mcp_servers ?? {}).map((name) => [name, { enabled: false }]));
  return {
    ...(model ? { model } : {}),
    modelProvider: "openai",
    permissions: PROFILE, approvalPolicy: "never", approvalsReviewer: "user",
    developerInstructions: [turn.instructions, NO_FOLDER].filter(Boolean).join("\n\n"),
    config: {
      permissions: { [PROFILE]: limits(true) },
      default_permissions: PROFILE,
      web_search: "cached",
      // Whole, since a name with a dot in it can't be part of a setting's own name.
      mcp_servers: { ...off, ...(turn.toolServer.url ? { [TOOL_SERVER]: ours(turn.toolServer) } : {}) },
    },
  };
}

/** Codex's word for no files and no commands. A thread that's picked up again needs it with every message. */
const NOWHERE = { environments: [] };

const toRemove = new Set<string>();
process.on("exit", () => { for (const path of toRemove) try { rmdirSync(path); } catch { /* gone already, or something is in it */ } });

/**
 * Where Codex runs when there's no folder: an empty one of its own, outside this repo, so nobody's
 * instructions come along. The path stays the same, or Codex's threads couldn't be picked up again.
 * The folder itself goes when this program ends, and the next message makes it again.
 */
export function emptyFolder(path = join(tmpdir(), "agent-codex-empty")): string {
  const make = () => mkdirSync(path, { recursive: true, mode: 0o700 });
  make();
  const is = lstatSync(path);
  if (!is.isDirectory() || is.uid !== (process.getuid?.() ?? is.uid)) throw new AgentError("unsafe", `${path} should be an empty folder of yours`);
  toRemove.add(path);
  if (readdirSync(path).length) { letGo(path); make(); }
  return realpathSync.native(path);
}

/** Why this thread isn't held to Halfwild's limits, or nothing when it is. */
export function notOurs(thread: any, folder: string, provider = TOOL_SERVER, bare = false): string | undefined {
  const { activePermissionProfile, approvalPolicy, modelProvider, cwd, runtimeWorkspaceRoots } = thread ?? {};
  if (activePermissionProfile?.id !== PROFILE) return `its limits are ${activePermissionProfile?.id ?? "its own"}, not Halfwild's`;
  if (approvalPolicy !== "never") return `it may ask to go further (${clip(JSON.stringify(approvalPolicy) ?? "unknown", 60)})`;
  if (modelProvider !== provider) return `it answers through ${clip(String(modelProvider), 60)}`;
  // With no folder a new thread says it has none, and one that's picked up again names the empty one.
  const roots = bare && runtimeWorkspaceRoots?.length === 0 ? [folder] : runtimeWorkspaceRoots;
  if (cwd !== folder || roots?.length !== 1 || roots[0] !== folder) return "it works in another folder";
  return undefined;
}

/** The message, with its pictures inside it: Codex may not open the folder they're saved in. */
export function input(turn: Turn): object[] {
  const { images, files } = turn.message;
  const picture = (type: string, path: string) => ({ type: "image", url: `data:${type};base64,${readFileSync(path).toString("base64")}` });
  const sent = files.filter((f) => f.kind === "image");
  const extra = [
    ...images.map((_, i) => photoWords(turn, i)),
    ...sent.map((f, i) => `Picture ${images.length + i + 1} is the file "${f.name}".`),
    ...fileWords(files, CAN),
  ];
  return [
    { type: "text", text: promptText(turn, { resuming: Boolean(turn.session), extra }) },
    ...images.map((i) => picture(i.mediaType, i.path)),
    ...sent.map((f) => picture(f.mediaType, f.path)),
  ];
}

// MARK: The ChatGPT sign-in

/** A name that would choose the account or the address, or is a key. None of them reaches Codex on a plan, even when the person allowed it for a tool. */
const STEERS = /(^|_)(CODEX|OPENAI|CHATGPT)_/i;

/**
 * The plans with limits of their own, by Codex's names for them. Business, Enterprise, Edu and the
 * usage-based ones may bill the organization for each reply. One that OpenAI adds later isn't here
 * until it's known.
 */
const PLANS = ["free", "go", "plus", "pro", "prolite", "promax", "team", "self_serve_business_prolite"];

/** Who would answer, from the kind of account Codex names and its plan. */
export function signedIn(type: unknown, plan: unknown): Check {
  if (!type) {
    // Codex gets no CODEX_HOME from Halfwild, so a sign-in kept there looks like none.
    const where = process.env.CODEX_HOME ? ". CODEX_HOME is set here, and Halfwild looks only in ~/.codex" : "";
    return { ok: false, code: "auth", detail: `Codex says it's signed out${where}`, variant: "signed_out" };
  }
  if (type !== "chatgpt") return { ok: false, code: "auth", detail: `Codex is signed in with ${clip(String(type), 40)}, which isn't a ChatGPT plan`, variant: "billed" };
  if (!PLANS.includes(String(plan))) return { ok: false, code: "auth", detail: `Codex says the plan is ${clip(String(plan), 60)}, which may bill for each reply`, variant: "enterprise" };
  return { ok: true };
}

/** Why Codex wouldn't send the sign-in to OpenAI's own address, or nothing when it would. Only settings that someone else manages on this Mac can win over Halfwild's. */
export function elsewhere(config: any): string | undefined {
  for (const [name, ours] of Object.entries(TO_CHATGPT)) {
    const is = config?.[name] ?? "";
    // The address alone: the rest of it could hold a password.
    if (is !== ours) return `Codex's settings have ${name} as ${clip(URL.parse(String(is))?.host || String(is).replace(/.*@/, "") || "nothing", 80)}`;
  }
  return undefined;
}

/** What OpenAI or Codex said, with nobody's email in it. */
const noEmail = (words: string) => clip(words.replace(/[^\s"'<>()=:,]+@[^\s"'<>(),]+/g, "[hidden]"), 500);

const signInCode = (words: string): Variant => (/expired|run out/i.test(words) ? "expired" : "signed_out");

/** What it means when Codex can't say whose account it is, or OpenAI doesn't take it. */
function noAccount(err: unknown): unknown {
  // Codex itself is quick, so it's waiting for OpenAI.
  if (err instanceof AgentError && / didn't answer account\//.test(err.message)) return new AgentError("offline", err.message);
  if (!(err instanceof RpcError)) return err;
  const words = noEmail(err.message);
  if (/conflicts with workspace routing/i.test(words)) return new AgentError("unsafe", words, "account");
  if (/\b401\b|unauthorized|refresh token|sign in again|authentication required/i.test(words)) return new AgentError("auth", words, signInCode(words));
  if (/discovery (failed|timed out)/i.test(words) || codeForWords(words) === "offline") return new AgentError("offline", words);
  return new AgentError("unknown", `Codex refused: ${words}`);
}

/**
 * When a limit that's used up starts over, from account/rateLimits/read. A plan has a short window and a
 * long one: it's the later of those that are full. Nothing when Codex doesn't say.
 */
export function limitEnds(answer: any, now = new Date()): Date | undefined {
  const ends = (limit: any) => [limit?.primary, limit?.secondary]
    .filter((w) => w?.usedPercent >= 100 && w.resetsAt * 1000 > now.getTime()).map((w) => w.resetsAt * 1000);
  const main = ends(answer?.rateLimits);
  const all = main.length ? main : Object.values(answer?.rateLimitsByLimitId ?? {}).flatMap(ends);
  return all.length ? new Date(Math.max(...all)) : undefined;
}

// MARK: Errors

const CODES: Record<string, Code> = {
  unauthorized: "auth", usageLimitExceeded: "billing", apiKeySpendLimitExceeded: "billing", projectSpendLimitExceeded: "billing",
  organizationSpendLimitExceeded: "billing", gatewaySpendLimitExceeded: "billing", rateLimitExceeded: "rate_limit",
  serverOverloaded: "busy", internalServerError: "busy", flexUnavailable: "busy", policyCapacityUnavailable: "busy",
  modelNotFound: "model", contextWindowExceeded: "too_long", badRequest: "bad_request",
  cyberPolicy: "refused", bioPolicy: "refused", misalignmentPolicyViolation: "refused", inferenceHookDenied: "refused",
};

function codeForStatus(status: number): Code {
  if (status === 401 || status === 403) return "auth";
  if (status === 402) return "billing";
  if (status === 404) return "model";
  if (status === 429) return "rate_limit";
  return status >= 500 ? "busy" : status >= 400 ? "bad_request" : "unknown";
}

/** Codex says "other" for these, so its words are all there is. */
function codeForWords(words: string): Code {
  if (/reason: max_output_tokens/i.test(words)) return "cut_off";
  if (/reason: content_filter|content policy|invalid_prompt|flagged|safety/i.test(words)) return "refused";
  if (/error sending request|dns error|connection (refused|reset|failed)|timed out/i.test(words)) return "offline";
  if (/stream disconnected|high demand|at capacity/i.test(words)) return "busy";
  if (/invalid_request_error|image poisoning/i.test(words)) return "bad_request";
  return "unknown";
}

/** The code for a turn's error, as turn/completed and `error` carry it. */
export function codeFor(error: { message?: string; codexErrorInfo?: any } | null | undefined): Code {
  const info = error?.codexErrorInfo;
  if (typeof info === "string" && CODES[info]) return CODES[info];
  const http = info && typeof info === "object" ? (Object.values(info)[0] as any) : undefined;
  if (http?.httpStatusCode !== undefined) return http.httpStatusCode ? codeForStatus(http.httpStatusCode) : "offline";
  return codeForWords(error?.message ?? "");
}

/** The same on a ChatGPT plan, where the limit is the plan's and there's no key to be wrong. */
export function codeOnPlan(error: Parameters<typeof codeFor>[0]): { code: Code; variant?: Variant } {
  const words = error?.message ?? "";
  if (/not supported when using Codex with a ChatGPT|to use Codex with your ChatGPT plan/i.test(words)) return { code: "model", variant: "plan" };
  if (error?.codexErrorInfo === "usageLimitExceeded") return { code: "rate_limit", variant: "plan" };
  const code = codeFor(error);
  return code === "auth" ? { code, variant: signInCode(words) } : { code };
}

const asError = (err: unknown) => (err instanceof RpcError
  ? new AgentError(err.code === -32001 ? "busy" : "unknown", `Codex refused: ${err.message}`) : err);

// MARK: One turn

const SKILL = /([^/]+)\/SKILL\.md$/;
const LOOKING = new Set(["read", "listFiles", "search"]);

/** The status line for something Codex starts doing, or nothing for what isn't worth one. */
export function stepFor(item: any, tools: Turn["tools"]): AgentEvent | undefined {
  switch (item.type) {
    case "webSearch": return /^(openPage|findInPage)$/.test(item.action?.type) ? steps.page() : steps.search();
    case "commandExecution": {
      const actions: any[] = item.commandActions ?? [];
      const skill = actions.map((a) => (a.type === "read" ? String(a.path).match(SKILL)?.[1] : undefined)).find(Boolean);
      if (skill) return steps.skill(skill);
      return actions.length && actions.every((a) => LOOKING.has(a.type)) ? steps.files() : steps.command();
    }
    case "dynamicToolCall": {
      const skill = String(item.arguments?.path ?? "").match(SKILL)?.[1];
      return skill ? steps.skill(skill) : steps.files();
    }
    case "imageView": return steps.files();
    case "fileChange": return steps.edit();
    case "mcpToolCall": {
      const own = item.server === TOOL_SERVER && tools.find((t) => t.name === item.tool);
      return own ? steps.halfwild(own) : item.server === TOOL_SERVER ? steps.working() : steps.server(String(item.server));
    }
    case "collabAgentToolCall": return item.tool === "spawnAgent" ? steps.helper() : undefined;
    case "subAgentActivity": return item.kind === "started" ? steps.helper() : undefined;
    case "contextCompaction": case "imageGeneration": return steps.working();
    default: return undefined;
  }
}

/** Whether Codex started a helper. They're turned off, so then a setting didn't hold. */
export const helping = (method: string, item: any) => method === "item/started"
  && ((item?.type === "collabAgentToolCall" && item.tool === "spawnAgent") || (item?.type === "subAgentActivity" && item.kind === "started"));

/** What Codex says about one turn, as Halfwild's events. */
export class Hearing {
  readonly events = new Events<AgentEvent>();
  /** Settles when Codex has ended the turn. */
  readonly over: Promise<void>;
  turnId?: string;
  private ended!: () => void;
  private tools: Turn["tools"];
  private kept = "";  // finished parts of the reply
  private now?: { id: string; phase?: string; text: string }; // the message being written
  private last?: any; // the last error it mentioned
  private plan: boolean;

  constructor(tools: Turn["tools"], plan = false) {
    this.tools = tools;
    this.plan = plan;
    this.over = new Promise((resolve) => { this.ended = resolve; });
  }

  /** Ends the turn, with why when it failed. */
  end(why?: unknown) { this.events.end(why); this.ended(); }

  hear(method: string, params: any) {
    const id = params.turnId ?? params.turn?.id;
    if (method === "turn/started") this.turnId ??= id;
    if (this.turnId && id && id !== this.turnId) return; // an earlier turn's last words
    switch (method) {
      case "item/agentMessage/delta":
        this.begin(params.itemId);
        this.now!.text += params.delta;
        return this.events.add({ type: "text", text: params.delta });
      case "item/started": {
        if (params.item.type === "agentMessage") return this.begin(params.item.id, params.item.phase);
        const step = stepFor(params.item, this.tools);
        if (step) this.events.add(step);
        return;
      }
      case "item/completed": return this.finished(params.item);
      case "error":
        if (params.willRetry) this.events.add(steps.retry());
        else this.last = params.error;
        return;
      case "turn/completed": {
        const { status, error } = params.turn;
        if (status === "completed") return this.end();
        const why = error ?? this.last;
        const words = `the turn was ${status}: ${why?.message ?? "no reason given"}`;
        if (this.plan && status === "failed") {
          const { code, variant } = codeOnPlan(why);
          return this.end(new AgentError(code, noEmail(words), variant));
        }
        return this.end(new AgentError(status === "failed" ? codeFor(why) : "unknown", words));
      }
    }
  }

  /** A new message. The one before was a preamble, unless Codex called it part of the answer. */
  private begin(id: string, phase?: string | null) {
    if (this.now?.id === id) { this.now.phase ??= phase ?? undefined; return; }
    const before = this.now;
    this.now = { id, phase: phase ?? undefined, text: "" };
    if (!before) return;
    if (before.phase === "partial_answer" || before.phase === "final_answer") {
      this.kept += before.text + "\n\n";
      this.events.add({ type: "text", text: "\n\n" });
    } else if (this.kept) this.events.add({ type: "say", text: this.kept }); // back to what's already the answer
    else this.events.add({ type: "restart" });
  }

  private finished(item: any) {
    if (item.type === "webSearch" && item.action?.type === "openPage") return this.events.add(steps.page());
    if (item.type !== "agentMessage") return;
    this.begin(item.id, item.phase);
    this.now!.phase = item.phase ?? this.now!.phase;
    // The whole message, when it didn't come in pieces or came out different.
    if (item.text === this.now!.text) return;
    this.now!.text = item.text;
    this.events.add({ type: "say", text: this.kept + item.text });
  }
}

/** The answer to anything Codex asks for. Always no: with "never" it shouldn't ask at all. */
export function refuse(method: string): object {
  if (/^item\/(commandExecution|fileChange)\/requestApproval$/.test(method)) return { decision: "decline" };
  if (method === "item/permissions/requestApproval") return { permissions: {}, scope: "turn" };
  if (method === "mcpServer/elicitation/request") return { action: "decline", content: null, _meta: null };
  if (method === "item/tool/requestUserInput") return { answers: {} };
  throw new Error("Halfwild doesn't answer that.");
}

export function codex(settings: AgentSettings, parts: Parts = {}): Agent {
  if (settings.auth && settings.auth !== "key" && settings.auth !== "chatgpt") return notBuilt(settings, "Codex", WHO);
  const plan = settings.auth === "chatgpt";
  const look = settings.access !== "full";
  const bare = plan && !settings.folder;
  const provider = plan ? "openai" : TOOL_SERVER;
  const base = parts.base ?? API;
  const key = parts.key ?? (() => process.env.OPENAI_API_KEY?.trim() || undefined);
  const turns = new Map<string, { program: Program; folder: string; hearing: Hearing }>(); // Codex's thread id -> the turn there now
  /** The Codex that's running. `uses` counts who needs it now, and `wrong` is why it may not answer any more. */
  type Running = { program: Program; folder: string; ready: Promise<void>; uses: number; wrong?: AgentError };
  let current: Running | undefined;
  let model = settings.model || undefined;

  /**
   * Codex reads these marks in a path as "anything here", so a rule for it would miss. With look
   * that doesn't matter: only what's named can be opened at all.
   */
  const marked = (folder: string) => (look ? undefined : [folder, ...halfwildFolders(), ...saved()].find((path) => /[*?[\]]/.test(path)));

  /** Says hello to a Codex that just started. */
  async function greet(program: Program) {
    try {
      const hello = await program.ask("initialize", {
        clientInfo: { name: TOOL_SERVER, title: null, version: "1.0.0" },
        capabilities: { experimentalApi: true }, // `permissions` and its check need it
      }, 15_000);
      const [, major, minor] = String(hello?.userAgent).match(/^[^/]+\/(\d+)\.(\d+)\./) ?? [];
      if (major === undefined || Number(major) < OLDEST[0] || (Number(major) === OLDEST[0] && Number(minor) < OLDEST[1])) {
        throw new AgentError("not_installed", `Codex is ${clip(String(hello?.userAgent), 60)}, and this needs ${OLDEST.join(".")} or newer`, "old");
      }
      program.tell("initialized");
    } catch (err) { program.end(); throw asError(err); }
  }

  /**
   * The one Codex, started when there's none or the folder has moved. Take one off `uses` when done.
   *
   * On a plan each message gets one that has just started, unless another message is being answered
   * in it. Codex keeps the sign-in it started with, even after the person signs out or changes account.
   */
  async function running(folder: string, k?: string): Promise<Running> {
    const odd = marked(folder);
    if (odd) throw new AgentError("unsafe", `${odd} has one of * ? [ ] in its name, so Codex can't be kept to its limits there`);
    if (!current?.program.running || current.folder !== folder || (plan && !current.uses)) {
      current?.program.end();
      const program: Program = new Program({
        name: "codex", command: settings.command || "codex", args: plan ? planArgs(bare) : programArgs(look, base), cwd: folder, version: false,
        env: plan ? childEnv({}, settings.passEnv?.filter((name) => !STEERS.test(name))) : childEnv({ [KEY_NAME]: k! }, settings.passEnv),
        onNotice: (method, params) => {
          if (plan && method === "account/updated") return changed(mine, params);
          const hearing = params?.threadId && turns.get(params.threadId)?.hearing;
          // With no folder the person's own tool servers are off, so then a setting didn't hold.
          if (bare && method === "item/started" && params?.item?.type === "mcpToolCall" && params.item.server !== TOOL_SERVER) {
            hearing?.end(new AgentError("unsafe", `Codex used ${clip(String(params.item.server), 60)}, which Halfwild turns off`));
            return program.end();
          }
          // Nothing else stops a helper: it isn't part of the turn, and it bills until it's done.
          if (helping(method, params?.item)) { hearing?.end(new AgentError("unsafe", "Codex started a helper, which Halfwild turns off")); program.end(); } else hearing?.hear(method, params);
        },
        onAsk: async (method, params) => {
          const turn = turns.get(params?.threadId);
          if (method !== "item/tool/call") { log(`codex asked for more than it may do (${clip(method, 100)}), and the answer was no.`); return refuse(method); }
          if (!turn || !look) throw new Error("That tool isn't available right now.");
          const { text, success } = await readTool(turn.folder, params.tool, params.arguments);
          return { contentItems: [{ type: "inputText", text }], success };
        },
        onExit: (why) => { for (const t of turns.values()) if (t.program === program) t.hearing.end(why); },
      });
      const mine: Running = { program, folder, ready: greet(program), uses: 0 };
      current = mine;
    }
    const mine = current;
    mine.uses++;
    try { await mine.ready; } catch (err) { mine.uses--; throw err; }
    return mine;
  }

  /** Codex says the sign-in changed. Anything but a plan ends what's being answered, before more is sent. */
  function changed(mine: Running, { authMode, planType }: any = {}) {
    if (authMode === "chatgpt" && !planType) return; // the plan isn't known yet, or it's the same
    const now = signedIn(authMode, planType);
    if (now.ok) return;
    mine.wrong = new AgentError(now.code, now.detail, now.variant);
    for (const t of turns.values()) if (t.program === mine.program) t.hearing.end(mine.wrong);
    mine.program.end();
  }

  /** Stops unless a ChatGPT plan would answer, at OpenAI's own address. Both are Codex's own words, and free. Answers the person's settings. */
  async function onPlan({ program }: Running, folder: string): Promise<any> {
    const config = await program.ask("config/read", { includeLayers: false, cwd: folder }, SOON).then((r) => r?.config, (err) => {
      throw err instanceof RpcError ? new AgentError("unsafe", `Codex can't read its settings: ${noEmail(err.message)}`, "unreadable") : err;
    });
    const wrong = elsewhere(config);
    if (wrong) throw new AgentError("unsafe", wrong, "account");
    const ask = () => program.ask("account/read", {}, SOON); // never with refreshToken: it could sign out the Codex at their desk
    const answer = await ask()
      // 0.180 says so when its settings changed while it looked.
      .catch((err) => { if (err instanceof RpcError && /retry account\/read/i.test(err.message)) return ask(); throw err; })
      .catch((err) => { throw noAccount(err); });
    const { type, email, planType } = answer?.account ?? {};
    if (typeof email === "string") hide(email);
    const is = signedIn(type, planType);
    if (!is.ok) throw new AgentError(is.code, is.detail, is.variant);
    return config;
  }

  /** The person's Codex settings, as Codex reads them here. With a key, one that can't say goes on without. */
  const theirs = (program: Program, folder: string) => program.ask("config/read", { includeLayers: false, cwd: folder }).then((r) => r?.config, () => undefined);

  /** The Codex thread for this turn, once it's sure that it's held to Halfwild's limits. */
  async function open(program: Program, turn: Turn, folder: string, own: any): Promise<string> {
    const asked = bare ? bareSettings(turn, own, settings.model) : threadSettings(turn, folder, look, own, settings.model, provider);
    let answer: any;
    if (turn.session) {
      answer = await program.ask("thread/resume", { threadId: turn.session, excludeTurns: true, ...asked })
        .catch((err) => { throw err instanceof RpcError ? new SessionLost(err.message) : err; });
    } else {
      answer = await program.ask("thread/start", { ...asked, ...(bare ? NOWHERE : look ? { dynamicTools: READ_TOOLS } : {}) }).catch((err) => { throw asError(err); });
    }
    const id = answer?.thread?.id;
    let wrong = typeof id === "string" ? notOurs(answer, folder, provider, bare) : "it gave no thread";
    if (!wrong && look) {
      const { data } = await program.ask("experimentalFeature/list", { threadId: id }).catch(() => ({ data: undefined }));
      if (data?.find?.((f: any) => f.name === "shell_tool")?.enabled !== false) wrong = "it can't be sure that commands are off";
    }
    if (wrong) {
      if (typeof id === "string") leave(program, id);
      // An old thread may have been changed since. A new one that's wrong means the settings are.
      if (turn.session) { log(`codex: a thread wasn't picked up again, because ${wrong}.`); throw new SessionLost(wrong); }
      throw new AgentError("unsafe", `Codex didn't take Halfwild's limits: ${wrong}`);
    }
    model = answer.model ?? model;
    return id;
  }

  /** Lets Codex put a thread away. It can still be picked up again by its id. */
  const leave = (program: Program, threadId: string) => { program.ask("thread/unsubscribe", { threadId }).catch(() => {}); };

  /** Where Codex runs for this turn, or why it can't. */
  function place(folder?: string): string {
    if (plan && !look) throw new AgentError("unsafe", FULL_ON_PLAN);
    if (folder) return folder;
    if (bare) return emptyFolder();
    throw new AgentError("no_folder", "config.json names no folder for Codex");
  }

  /** The free check on a plan: the settings, the account, and that OpenAI takes the sign-in. */
  async function checkPlan(folder?: string): Promise<Check> {
    try {
      const at = place(folder);
      const mine = await running(at);
      try {
        await onPlan(mine, at);
        // An older Codex answers the rest without asking OpenAI. This one always goes there.
        await mine.program.ask("account/rateLimits/read", { excludeResetCreditDetails: true }, SOON).catch((err) => {
          const why = noAccount(err);
          if (!(err instanceof RpcError) || (why as AgentError).code !== "unknown") throw why;
        }); // Any other trouble there says nothing about a reply. The first one tells.
        return { ok: true };
      } finally { mine.uses--; }
    } catch (err) {
      if (err instanceof AgentError) return { ok: false, code: err.code, detail: err.message, variant: err.variant };
      throw err;
    }
  }

  /** A plan's limit that's used up, with when it comes back. */
  async function withEnd(program: Program, err: unknown): Promise<unknown> {
    if (!(err instanceof AgentError) || err.code !== "rate_limit" || err.variant !== "plan") return err;
    const answer = await program.ask("account/rateLimits/read", { excludeResetCreditDetails: true }, 5000).catch(() => undefined);
    return new AgentError(err.code, err.message, err.variant, limitEnds(answer));
  }

  return {
    id: "codex",
    label: "Codex",
    get model() { return model ?? "the one Codex is set to"; },
    billing: plan ? "uses your ChatGPT plan's limits" : "each reply bills your OpenAI key",
    auth: plan ? "chatgpt" : "key",
    who: plan ? ON_PLAN : WHO,
    can: CAN,
    ...(settings.folder ? { folder: settings.folder, access: look ? "look" : "full" } : {}),

    /** Starts Codex and asks OpenAI about the key and the model. That's free: no reply is made. */
    async check(signal, folder = settings.folder ?? undefined): Promise<Check> {
      if (plan) return checkPlan(folder);
      if (!folder) return { ok: false, code: "no_folder", detail: "config.json names no folder for Codex" };
      const k = key();
      if (!k) return { ok: false, code: "auth", detail: "no OPENAI_API_KEY", variant: "no_key" };
      (await running(folder, k)).uses--;
      try {
        const res = await (parts.fetch ?? fetch)(`${base}/models${settings.model ? `/${encodeURIComponent(settings.model)}` : ""}`, { headers: { authorization: `Bearer ${k}` }, signal });
        if (res.ok) { await res.body?.cancel(); return { ok: true }; }
        const said = clip(await res.text(), 300);
        // A key may be allowed to answer and not to list models. The first reply tells.
        if (/missing scopes/i.test(said)) return { ok: true };
        return { ok: false, code: codeForStatus(res.status), detail: `GET models answered ${res.status}: ${said}` };
      } catch (err: any) { return { ok: false, code: "offline", detail: String(err?.cause?.code ?? err) }; }
    },

    async *run(turn) {
      const { signal } = turn;
      const folder = place(turn.folder);
      const k = plan ? undefined : key();
      if (!plan && !k) throw new AgentError("auth", "no OPENAI_API_KEY", "no_key");
      if (signal.aborted) return;

      const codex = await running(folder, k);
      const { program } = codex;
      try {
        const opening = (plan ? onPlan(codex, folder) : theirs(program, folder)).then((own) => open(program, turn, folder, own));
        const threadId = await Promise.race([opening, new Promise<undefined>((resolve) => { onStop(signal, () => resolve(undefined)); })]);
        if (threadId === undefined || signal.aborted) { // stopped before anything was sent
          opening.then((id) => leave(program, id), () => {});
          return;
        }
        yield { type: "session", id: threadId };
        if (codex.wrong) throw codex.wrong;

        const hearing = new Hearing(turn.tools, plan);
        const mine = { program, folder, hearing };
        turns.set(threadId, mine);
        const started = program.ask("turn/start", { threadId, input: input(turn), ...(bare ? NOWHERE : {}) });
        started.then((answer) => { hearing.turnId ??= answer?.turn?.id; }, (err) => hearing.end(asError(err)));
        const over = onStop(signal, () => {
          void program.endUnless(hearing.over);
          started.then(() => program.ask("turn/interrupt", { threadId, turnId: hearing.turnId })).catch(() => {});
        });
        try { yield* hearing.events; } catch (err) {
          if (!signal.aborted) throw await withEnd(program, err);
        } finally {
          over();
          if (turns.get(threadId) === mine) turns.delete(threadId);
          // A command it left running in the background isn't part of the turn, and has to end with it.
          const quiet = look ? Promise.resolve() : hearing.over.then(() => program.ask("thread/backgroundTerminals/clean", { threadId }));
          quiet.catch(() => {}).then(() => leave(program, threadId));
        }
      } catch (err) {
        // Codex went away because the sign-in changed: that's the reason, not that it was ended.
        throw codex.wrong ?? err;
      } finally { codex.uses--; }
    },

    close: () => current?.program.end(),
  };
}
