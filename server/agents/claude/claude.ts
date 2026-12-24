// Claude, through Anthropic's Agent SDK, with the person's own API key.
//
// The SDK runs Claude's own program, which is large (about 400 MB), so it has its own package.json
// here and setup installs it only for someone who picks Claude. It's loaded at the first turn.
//
// With no folder, Claude gets the web and Halfwild's tools and nothing on this Mac: no files, no
// commands, none of the person's own Claude settings, tools or memory. folder.ts has what it gets in
// a folder. Either way Halfwild sends the key itself and stops if Claude reports another account, so a
// reply is never billed anywhere else.
//
// The other way in is plan.ts: the Claude Code on this Mac, with the plan it's signed in to. It
// shares the message, the reader and the errors below.

import type { AgentSettings } from "../../config.ts";
import { file } from "../../config.ts";
import { AgentError, SessionLost, notBuilt, onStop, type Agent, type AgentEvent, type Check, type Code, type Turn, type Variant } from "../agent.ts";
import { childEnv } from "../env.ts";
import { ONLY_WORDS, folderAllows, folderEnv, folderHooks, folderModel, folderOptions, tooMuch } from "./folder.ts";
import { claudePlan } from "./plan.ts";
import type { Rule } from "./rules.ts";
import { photoWords, cantOpen, promptText } from "../prompt.ts";
import { TOOL_SERVER } from "../tool-server.ts";
import { steps } from "../words.ts";
import { byLine, log } from "../../log.ts";
import { readFileSync } from "node:fs";

const WHO = { provider: "Anthropic", creditAt: "console.anthropic.com" };
export const DEFAULT_MODEL = "claude-sonnet-5-5";

/** The SDK's query(), or a stand-in that plays its messages back in tests. */
export type Query = (args: { prompt: AsyncIterable<any>; options: Record<string, any> }) => AsyncIterable<any> & { listPermissionRules?: () => Promise<{ state: { rules: Rule[] } }> };
export type Parts = { query?: Query; fetch?: typeof fetch; key?: () => string | undefined };

// MARK: What Claude is told

/** The photos and files as the Messages API takes them; anything else by its name only. */
export function blocks(turn: Turn, can: Agent["can"]): any[] {
  const out: any[] = [];
  const base64 = (path: string) => readFileSync(path).toString("base64");
  const image = (type: string, path: string) => ({ type: "image", source: { type: "base64", media_type: type, data: base64(path) } });
  turn.message.images.forEach((img, i) => {
    out.push(image(img.mediaType, img.path));
    const words = photoWords(turn, i);
    if (words) out.push({ type: "text", text: words });
  });
  for (const f of turn.message.files) {
    if (f.kind === "pdf") out.push({ type: "document", source: { type: "base64", media_type: "application/pdf", data: base64(f.path) }, title: f.name });
    else if (f.kind === "text") out.push({ type: "document", source: { type: "text", media_type: "text/plain", data: readFileSync(f.path, "utf8") }, title: f.name });
    else if (f.kind === "image") out.push({ type: "text", text: `The file "${f.name}" is this picture:` }, image(f.mediaType, f.path));
    else out.push({ type: "text", text: cantOpen(f.name, can) });
  }
  return out;
}

/**
 * The one user message the SDK's streaming input takes: the words, then what came with them.
 * Claude's program runs a message that begins with "/" as one of its commands, and `/config` writes
 * the person's own Claude settings. With a space first it's only words.
 */
export async function* prompt(turn: Turn, can: Agent["can"]) {
  const words = promptText(turn, { resuming: Boolean(turn.session) }).replace(/^\//, " /");
  const content = [{ type: "text", text: words }, ...blocks(turn, can)];
  yield { type: "user", message: { role: "user", content }, parent_tool_use_id: null };
}

export function options(turn: Turn, settings: AgentSettings, model: string, key: string, abort: AbortController, stderr: (text: string) => void): Record<string, any> {
  const { url, token } = turn.toolServer;
  const own = turn.tools.map((t) => `mcp__${TOOL_SERVER}__${t.name}`);
  const env = { ANTHROPIC_API_KEY: key, CLAUDE_AGENT_SDK_CLIENT_APP: "halfwild" };
  const every = {
    model,
    permissionPrompts: "none",
    mcpServers: url ? { [TOOL_SERVER]: { type: "http", url, headers: { Authorization: `Bearer ${token}` }, alwaysLoad: true } } : {},
    includePartialMessages: true,
    abortController: abort,
    stderr,
  };
  if (turn.folder) {
    const { access, passEnv = [] } = settings;
    return {
      ...every,
      ...folderOptions({ folder: turn.folder, full: access === "full", instructions: turn.instructions, session: turn.session, passEnv }),
      allowedTools: [...folderAllows(turn.folder, access === "full"), ...own],
      env: childEnv({ ...env, ...folderEnv(passEnv, access === "full") }, passEnv),
    };
  }
  return {
    ...every,
    systemPrompt: turn.instructions,
    tools: ["WebSearch", "WebFetch"],
    disallowedTools: ["AskUserQuestion"],
    allowedTools: ["WebSearch", "WebFetch", ...own],
    strictMcpConfig: true,
    settingSources: [],
    persistSession: false,
    maxTurns: 6,
    cwd: file("workspace"),
    env: childEnv({
      ...env,
      ...ONLY_WORDS,
      // Settings files can't change the account, the address or the key.
      CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST: "1",
      // Anything Claude's program starts doesn't get the key.
      CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: "1",
      CLAUDE_CODE_DISABLE_AUTO_MEMORY: "1",
    }, settings.passEnv),
  };
}

// MARK: Errors

const CODE: Record<string, Code> = {
  authentication_failed: "auth", oauth_org_not_allowed: "auth", cloud_credential_error: "auth",
  billing_error: "billing", account_on_hold: "auth", verification_required: "billing",
  rate_limit: "rate_limit", overloaded: "busy", server_error: "busy", model_not_found: "model",
  invalid_request: "bad_request", max_output_tokens: "cut_off",
  error_max_turns: "too_many_steps", error_max_budget_usd: "budget",
};

/** Neither is mended by signing in again. */
const STANDING: Record<string, Variant> = { account_on_hold: "on_hold", oauth_org_not_allowed: "org_off" };

/** The code for an HTTP status the API answered with. */
function codeForStatus(status: number | null | undefined): Code | undefined {
  if (!status) return undefined;
  if (status === 401 || status === 403) return "auth";
  if (status === 402) return "billing";
  if (status === 404) return "model";
  if (status === 429) return "rate_limit";
  if (status === 400 || status === 413) return "bad_request";
  return status >= 500 ? "busy" : undefined;
}

/** The code hidden in an error's words, when that's all there is. */
export function codeForWords(words: string): Code | undefined {
  if (/prompt is too long|context (window|length)/i.test(words)) return "too_long";
  if (/credit balance|billing|\b402\b/i.test(words)) return "billing";
  if (/api key|x-api-key|authentication|not logged in|\/login|\b401\b/i.test(words)) return "auth";
  if (/overloaded|\b529\b/i.test(words)) return "busy";
  if (/rate limit|\b429\b/i.test(words)) return "rate_limit";
  if (/model.*(not found|exist)|\b404\b/i.test(words)) return "model";
  if (/ENOTFOUND|ECONNREFUSED|ECONNRESET|EAI_AGAIN|ETIMEDOUT|connection error|unable to connect|fetch failed/i.test(words)) return "offline";
  return undefined;
}

// MARK: One turn

async function loadQuery(): Promise<Query> {
  try { return (await import("@anthropic-ai/claude-agent-sdk")).query as unknown as Query; }
  catch (err: any) {
    throw new AgentError(err?.code === "ERR_MODULE_NOT_FOUND" ? "not_installed" : "unknown", String(err?.message ?? err));
  }
}

/** The status line for one of Claude's tools. */
export function stepFor(name: string, input: any, tools: Turn["tools"]): AgentEvent {
  const [mcp, server] = name.split("__");
  if (mcp === "mcp" && server) {
    const own = tools.find((t) => name === `mcp__${TOOL_SERVER}__${t.name}`);
    // A plugin's server is plugin_<plugin>_<server>, and one from claude.ai is claude_ai_<server>.
    return own ? steps.halfwild(own) : steps.server(server.replace(/^claude_ai_|^plugin_[^_]+_/, "").replace(/_+/g, " "));
  }
  switch (name) {
    case "WebSearch": return steps.search();
    case "WebFetch": return steps.page();
    case "Read": case "Grep": case "Glob": return steps.files();
    case "Edit": case "Write": case "NotebookEdit": return steps.edit();
    case "Bash": return steps.command();
    case "Skill": return steps.skill(typeof input?.skill === "string" ? input.skill : "");
    case "Agent": case "Task": return steps.helper();
    default: return steps.working();
  }
}

/** Why a session can't be picked up: it's gone, it's open in Claude on this Mac, or it began with another sign-in. */
export const lostWords = (words: string) => /No conversation found with session ID|This session was started with|can't continue on your current sign-in/i.test(words);
const lost = (msg: any) => ["resume_target_not_found", "session_held_by_background"].includes(msg.startup_failure_reason) || lostWords((msg.errors ?? []).join(" "));

/** What Claude has to say about itself as it starts: whose account it uses ("ANTHROPIC_API_KEY", or "none" for a plan), and nothing it wasn't given. */
export type Expected = { account: string; more?: (init: any) => string[] };

/** Claude's messages as Halfwild's events. It stops when Claude isn't what was expected. */
export async function* read(messages: AsyncIterable<any>, turn: Pick<Turn, "tools" | "session" | "folder">, { account, more }: Expected): AsyncGenerator<AgentEvent> {
  let code: Code | undefined;
  let variant: Variant | undefined;
  let detail = "";
  let said = false;      // something of the reply is on the phone
  let streamed = false;  // this message came in pieces
  let whole = { id: "", text: "" }; // this message came in one go
  try {
    for await (const msg of messages) {
      if (msg.parent_tool_use_id) continue; // a helper's own words
      if (msg.type === "system" && msg.subtype === "init") {
        if (msg.apiKeySource !== account) throw new AgentError("unsafe", `Claude signed in with "${msg.apiKeySource}"`, "account");
        const extra = more?.(msg) ?? [];
        if (extra.length) throw new AgentError("unsafe", `Claude has more than ${turn.folder ? "read only" : "it was given"}: ${extra.join(", ")}`);
        if (turn.folder) yield { type: "session", id: msg.session_id };
        const down = (msg.mcp_servers ?? []).filter((s: any) => ["failed", "needs-auth"].includes(s.status)).map((s: any) => `${s.name} (${s.status})`);
        if (down.length) log(`claude: tools it can't reach: ${down.join(", ")}. Open Claude in the folder and run /mcp to see why.`);
      } else if (msg.type === "stream_event") {
        const ev = msg.event;
        if (ev.type === "message_start") {
          if (said) yield { type: "restart" };
          said = streamed = false;
        } else if (ev.type === "content_block_delta" && ev.delta?.type === "text_delta") {
          said = streamed = true;
          yield { type: "text", text: ev.delta.text };
        }
      } else if (msg.type === "assistant") {
        const content: any[] = msg.message?.content ?? [];
        if (msg.error) {
          code = CODE[msg.error] ?? "unknown";
          variant = STANDING[msg.error];
          detail = content.map((b) => b.text ?? "").join(" ");
          continue;
        }
        const text = content.filter((b) => b.type === "text").map((b) => b.text).join("");
        if (text && !streamed) {
          const id = msg.message.id ?? "";
          if (said && id !== whole.id) yield { type: "restart" };
          whole = { id, text: id === whole.id ? whole.text + text : text };
          said = true;
          yield { type: "say", text: whole.text };
        }
        for (const b of content) if (b.type === "tool_use") yield stepFor(b.name, b.input, turn.tools);
      } else if (msg.type === "system" && msg.subtype === "api_retry") {
        yield steps.retry();
      } else if (msg.type === "result") {
        if (turn.session && lost(msg)) throw new SessionLost();
        if (msg.is_error || msg.subtype !== "success") {
          const words = String(msg.result ?? (msg.errors ?? []).join(" "));
          const known = code && code !== "unknown" ? code : undefined;
          // "Prompt is too long" comes as a plain invalid request.
          code = (known === "bad_request" ? codeForWords(words) : known) ?? CODE[msg.subtype] ?? codeForStatus(msg.api_error_status) ?? codeForWords(words) ?? known ?? "unknown";
          detail = words || detail;
        } else if (msg.stop_reason === "refusal") code = "refused";
      }
    }
  } catch (err) {
    // After an error result the SDK throws as well. What the result said is the better answer.
    if (!code || err instanceof AgentError || err instanceof SessionLost) throw err;
  }
  if (code) throw new AgentError(code, detail, variant);
}

export function claude(settings: AgentSettings, parts: Parts = {}): Agent {
  if (settings.auth === "plan") return claudePlan(settings);
  if (settings.auth && settings.auth !== "key") return notBuilt(settings, "Claude", WHO);
  const { folder } = settings;
  const access = settings.access === "full" ? "full" : "look";
  // Read each time: a folder keeps its own choice, and can change it.
  const modelNow = (where = folder) => settings.model || (where && folderModel(where)) || DEFAULT_MODEL;
  const key = parts.key ?? (() => process.env.ANTHROPIC_API_KEY?.trim() || undefined);
  const can = { images: true, pdfs: true, web: true, tools: true };
  // Another address only when the person allowed it by name, like a proxy at work.
  const base = () => (settings.passEnv?.includes("ANTHROPIC_BASE_URL") && process.env.ANTHROPIC_BASE_URL) || "https://api.anthropic.com";

  return {
    id: "claude",
    label: "Claude",
    auth: "key",
    get model() { return modelNow(); },
    billing: "each reply bills your Anthropic key",
    who: WHO,
    can,
    ...(folder ? { folder, access } : {}),

    /** Asks Anthropic about the key and the model. That's free: no reply is made. */
    async check(signal, where): Promise<Check> {
      const k = key();
      if (!k) return { ok: false, code: "auth", detail: "no ANTHROPIC_API_KEY", variant: "no_key" };
      if (!parts.query) await loadQuery();
      let status: number;
      try {
        // A folder may say "opus" or "sonnet[1m]", which only Claude's program knows. Then it's just the key.
        const id = modelNow(where).replace(/\[1m\]$/i, "");
        const res = await (parts.fetch ?? fetch)(`${base()}/v1/models${id.startsWith("claude-") ? `/${encodeURIComponent(id)}` : "?limit=1"}`, {
          headers: { "x-api-key": k, "anthropic-version": "2023-06-01" }, signal,
        });
        status = res.status;
        await res.body?.cancel();
      } catch (err: any) { return { ok: false, code: "offline", detail: String(err?.cause?.code ?? err) }; }
      return status === 200 ? { ok: true } : { ok: false, code: codeForStatus(status) ?? "unknown", detail: `GET models answered ${status}` };
    },

    async *run(turn) {
      const k = key();
      if (!k) throw new AgentError("auth", "no ANTHROPIC_API_KEY", "no_key");
      if (folder && !turn.folder) throw new AgentError("no_folder", "the turn has no folder");
      const query = parts.query ?? (await loadQuery());
      const abort = new AbortController();
      if (turn.signal.aborted) return;
      const over = onStop(turn.signal, () => abort.abort());
      const errors = byLine((line) => log("claude:", line));
      try {
        const asked = options(turn, settings, modelNow(turn.folder), k, abort, errors.add);
        if (turn.folder) asked.hooks = folderHooks(async () => (await running.listPermissionRules?.())?.state.rules);
        const running = query({ prompt: prompt(turn, can), options: asked });
        yield* read(running, turn, { account: "ANTHROPIC_API_KEY", ...(folder && access === "look" ? { more: tooMuch } : {}) });
      } catch (err) {
        if (turn.signal.aborted) return;
        if (err instanceof AgentError || err instanceof SessionLost) throw err;
        const words = String((err as any)?.stack ?? err);
        throw new AgentError(codeForWords(String((err as any)?.message ?? err)) ?? "unknown", words);
      } finally {
        over();
        errors.end();
      }
    },
  };
}
