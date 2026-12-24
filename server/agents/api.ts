// A model called with a key, and no folder: OpenAI, Gemini, or one running on this Mac.
//
// Two APIs. OpenAI's Responses (POST /v1/responses) is also what Ollama, LM Studio and llama.cpp
// answer, so a model on this Mac is the same code at another address. Gemini's is Interactions
// (POST /v1beta/interactions). Both are asked to store nothing: the thread's own words go along
// each time, and inside one turn the model's steps go back to it exactly as they came.
//
// A key goes to its own provider, in a header, and nowhere else. No SDK is needed.

import { readFileSync } from "node:fs";
import type { AgentSettings } from "../config.ts";
import { AgentError, notBuilt, type Agent, type AgentEvent, type AgentTool, type Can, type Check, type Code, type Turn, type Who } from "./agent.ts";
import { fileWords, photoWords, promptText } from "./prompt.ts";
import { sse } from "./sse.ts";
import { inputSchema, runTool } from "./tool-server.ts";
import { steps } from "./words.ts";
import { clip, log } from "../log.ts";

export type Parts = { fetch?: typeof fetch; key?: () => string | undefined };
type Provider = NonNullable<AgentSettings["provider"]>;

/** How many times one turn may go back to the model with what its tools said. */
const ROUNDS = 12;
/** For the last of them, to a model on this Mac: some of the apps that run one pass over `tool_choice`. */
const ANSWER_NOW = "\n\nYou've used all your steps. Don't use a tool now: answer with what you have, and say what's missing.";
/** The most one answer may write, its thinking included, so one reply can't run up a large bill. */
const MOST_TOKENS = 32_000;
/** With a thread too long for the model, how many of its last messages are tried again. */
const SHORTER = 6;

const PROVIDERS: Record<Provider, { label: string; who: Who; model?: string; base: string; key: string; billing: string; can: Can }> = {
  openai: {
    label: "OpenAI", who: { provider: "OpenAI", creditAt: "platform.openai.com" }, model: "gpt-6.2-sol",
    base: "https://api.openai.com/v1", key: "OPENAI_API_KEY", billing: "each reply bills your OpenAI account",
    can: { images: true, pdfs: true, web: true, tools: true },
  },
  // Google Search stays off: Google wants its own search suggestions shown beside each answer, and the app has no place for them.
  gemini: {
    label: "Gemini", who: { provider: "Google", creditAt: "aistudio.google.com" }, model: "gemini-helium",
    base: "https://generativelanguage.googleapis.com/v1beta", key: "GEMINI_API_KEY", billing: "each reply uses your Gemini key, billed when its project has billing on",
    can: { images: true, pdfs: true, web: false, tools: true },
  },
  // Pictures and tools until its app says what the model can do (look).
  local: {
    label: "The model on this Mac", who: { provider: "The model's app", local: true },
    base: "http://127.0.0.1:11434/v1", key: "LOCAL_API_KEY", billing: "free, it runs on this Mac",
    can: { images: true, pdfs: false, web: false, tools: true },
  },
};

// MARK: Errors

const CODE: Record<string, Code> = {
  // OpenAI
  invalid_api_key: "auth", insufficient_quota: "billing", credit_balance_exhausted: "billing", billing_not_active: "billing",
  organization_spend_limit_exceeded: "billing", project_spend_limit_exceeded: "billing", api_key_spend_limit_exceeded: "billing",
  organization_usage_limit_exceeded: "billing", slow_down: "rate_limit", server_is_overloaded: "busy", server_error: "busy",
  context_length_exceeded: "too_long", misalignment_policy_violation: "refused", bio_policy: "refused", cyber_policy: "refused",
  content_policy_violation: "refused", image_content_policy_violation: "refused",
  // Gemini. A day's quota doesn't come back in a minute, and adding credit is what lifts it.
  authentication: "auth", payment_required: "billing", quota_exceeded: "billing", too_many_requests: "rate_limit",
  api_error: "busy", service_unavailable: "busy", deadline_exceeded: "busy", gateway_timeout: "busy",
  safety: "refused", recitation: "refused", language: "refused", prohibited_content: "refused", spii: "refused", blocklist: "refused", content_blocked: "refused",
  // Both
  model_not_found: "model", not_found: "model", rate_limit_exceeded: "rate_limit",
};

/** Which of our codes (agent.ts) an error is: its own code first, since one status covers several things. */
export function codeFor(status: number, code = "", message = ""): Code {
  // OpenAI answers a request that's larger than the account's limit for a minute as a rate limit. Waiting never helps.
  if (/context (size|window|length)|request too large for|input token count/i.test(message) || code === "exceed_context_size_error") return "too_long";
  // Google's older errors say these only in words.
  if (/api key (not valid|expired|not found)|reported as leaked/i.test(message)) return "auth";
  if (status === 403 && /billing|payment|verif|denied access|free tier/i.test(message)) return "billing";
  if (code === "failed_precondition" && /billing|free tier/i.test(message)) return "billing";
  if (code === "invalid_prompt") return /policy|flagged|safety/i.test(message) ? "refused" : "bad_request";
  if (Object.hasOwn(CODE, code)) return CODE[code];
  if (status === 401 || status === 403) return "auth";
  if (status === 402) return "billing";
  if (status === 404) return "model";
  if (status === 429) return "rate_limit";
  if (status >= 500 || status === 408 || status === 409) return "busy";
  return status >= 400 ? "bad_request" : "unknown";
}

/** An error as any of them writes it: {code, message}, words alone, or Google's older {status, message}. */
function failed(error: any, status = 0): AgentError {
  const code = typeof error?.code === "string" ? error.code : typeof error?.type === "string" ? error.type : "";
  const message = typeof error === "string" ? error : String(error?.message ?? "");
  return new AgentError(codeFor(status, code, message), clip([status || "", code, message].filter(Boolean).join(" "), 500));
}

// MARK: Asking

/** One call. A key never goes along to another address, and never over a plain connection that leaves this Mac. */
class Caller {
  readonly base: string;
  private headers: Record<string, string>;
  private fetch: typeof fetch;
  constructor(base: string, headers: Record<string, string>, ask: typeof fetch) {
    this.base = base;
    this.headers = headers;
    this.fetch = ask;
  }

  /** The answer, whatever its status. Throws `offline` when nothing answered. */
  async ask(url: string, signal: AbortSignal, body?: object): Promise<Response> {
    try {
      return await this.fetch(url, {
        method: body ? "POST" : "GET", signal, redirect: "error",
        headers: { ...this.headers, ...(body ? { "content-type": "application/json" } : {}) },
        ...(body ? { body: JSON.stringify(body) } : {}),
      });
    } catch (err: any) {
      if (signal.aborted) throw err;
      throw new AgentError("offline", String(err?.cause?.code ?? err?.cause?.message ?? err?.message ?? err));
    }
  }

  /** The JSON it answered, or undefined when it's an error or something else. */
  async json(url: string, signal: AbortSignal, body?: object): Promise<any> {
    const res = await this.ask(url, signal, body);
    const said = await res.json().catch(() => undefined);
    return res.ok ? said : undefined;
  }

  /** A streamed answer, one event at a time. */
  async *stream(url: string, signal: AbortSignal, body: object): AsyncGenerator<any> {
    const res = await this.ask(url, signal, body);
    if (!res.ok || !res.body) {
      const words = await res.text().catch(() => "");
      let error: any = words;
      try { error = JSON.parse(words).error ?? words; } catch { /* not JSON: the words are all there is */ }
      throw failed(error, res.status);
    }
    yield* sse(res.body);
  }
}

const here = (url: URL) => ["127.0.0.1", "localhost", "[::1]"].includes(url.hostname);

/** The address to call: the usual one, or config.json's, with its version on the end. */
function address(provider: Provider, given: string | null | undefined, version: string): string {
  if (!given) return PROVIDERS[provider].base;
  let url: URL;
  try { url = new URL(given); } catch { throw new AgentError("unsafe", `baseUrl isn't an address: ${clip(given, 100)}`); }
  if (provider === "local" ? !here(url) || !/^https?:$/.test(url.protocol) : url.protocol !== "https:" && !(url.protocol === "http:" && here(url))) {
    throw new AgentError("unsafe", provider === "local" ? `baseUrl isn't on this Mac: ${url.host}` : `baseUrl has to start with https: ${url.host}`);
  }
  const path = url.origin + url.pathname.replace(/\/+$/, "");
  return /\/v\d\w*$/.test(path) ? path : `${path}/${version}`;
}

// MARK: The reply, as it's written

/** What's been said so far. Words that came before a search or a tool were a preamble, so the next ones start the reply again. */
class Reply {
  said = "";
  private cut = false;

  /** A search or a tool: what's been said was on the way to it. */
  broke() { this.cut = true; }
  /** The model starts another message, with `gap` between it and the one before. */
  *next(gap = ""): Generator<AgentEvent> {
    if (this.said && this.cut) { this.said = ""; yield { type: "restart" }; }
    else if (this.said) yield* this.add(gap);
    this.cut = false;
  }
  *add(text: string): Generator<AgentEvent> {
    if (!text) return;
    this.said += text;
    yield { type: "text", text };
  }
}

/** Where a searched answer came from, when its words don't link there already. OpenAI asks for these to be links a person can tap. */
export function sources(said: string, content: any[]): string {
  const links = new Map<string, string>();
  for (const a of content.flatMap((part) => part?.annotations ?? [])) {
    if (a?.type !== "url_citation" || !URL.canParse(a.url)) continue;
    const { protocol, hostname, href } = new URL(a.url);
    if (!/^https?:$/.test(protocol) || said.includes(a.url.split("?")[0])) continue;
    // A bracket in either part would end the link early.
    links.set(href.replace(/\(/g, "%28").replace(/\)/g, "%29"), String(a.title || hostname).replace(/[[\]\s]+/g, " ").trim());
  }
  return links.size ? `\n\nSources: ${[...links].map(([url, title]) => `[${title}](${url})`).join(", ")}` : "";
}

const base64 = (path: string) => readFileSync(path).toString("base64");
const schema = (tool: AgentTool) => { const { $schema, ...rest } = inputSchema(tool) as Record<string, unknown>; return rest; };
const past = (turn: Turn) => turn.history.filter((m) => m.text.trim());

/** Everything that came with the message, in order: words as they are, and pictures and PDFs the way this API takes them. */
function content(turn: Turn, can: Can, as: { text: (text: string) => object; image: (type: string, path: string) => object; pdf: (name: string, path: string) => object }): object[] {
  const { images, files } = turn.message;
  const out = [as.text(promptText(turn, { resuming: true, extra: fileWords(files, can) }))];
  images.forEach((img, i) => {
    if (can.images) out.push(as.image(img.mediaType, img.path));
    else if (!i) out.push(as.text(`They sent ${images.length === 1 ? "a photo" : `${images.length} photos`}, and you can't see pictures. Say so.`));
    const words = photoWords(turn, i);
    if (words) out.push(as.text(words));
  });
  for (const f of files) {
    if (f.kind === "image" && can.images) out.push(as.text(`The file "${f.name}" is this picture:`), as.image(f.mediaType, f.path));
    if (f.kind === "pdf" && can.pdfs) out.push(as.pdf(f.name, f.path));
  }
  return out;
}

/** Runs one tool the model asked for. Its arguments come as an object, or as JSON that may not be right. */
function use(turn: Turn, name: string, given: unknown): { event: AgentEvent; text: string; failed: boolean } {
  const own = turn.tools.find((t) => t.name === name);
  const event = own ? steps.halfwild(own) : steps.working();
  try { return { event, ...runTool(turn.tools, name, typeof given === "string" ? JSON.parse(given || "{}") : given) }; }
  catch { return { event, text: "Those arguments aren't valid JSON.", failed: true }; }
}

type Ask = { turn: Turn; model: string; can: Can; call: Caller; reply: Reply };

// MARK: OpenAI's Responses, and the models on this Mac

async function* responses({ turn, model, can, call, reply }: Ask, local: boolean): AsyncGenerator<AgentEvent> {
  const data = (type: string, path: string) => `data:${type};base64,${base64(path)}`;
  const input: any[] = [
    ...past(turn).map((m) => ({ type: "message", role: m.role === "person" ? "user" : "assistant", content: m.text })),
    { type: "message", role: "user", content: content(turn, can, {
      text: (text) => ({ type: "input_text", text }),
      image: (type, path) => ({ type: "input_image", image_url: data(type, path), detail: "auto" }),
      pdf: (filename, path) => ({ type: "input_file", filename, file_data: data("application/pdf", path) }),
    }) },
  ];
  const tools: object[] = can.tools ? turn.tools.map((t) => ({ type: "function", name: t.name, description: t.description, parameters: schema(t), strict: false })) : [];
  if (can.web) tools.push({ type: "web_search" });

  for (let round = 0; round < ROUNDS; round++) {
    // The last round has to end in an answer. The tools stay listed, since some services refuse a conversation that used tools and lists none.
    const last = tools.length > 0 && round === ROUNDS - 1;
    const items: any[] = [];
    let output: any[] | undefined;
    let refused = false;
    for await (const ev of call.stream(`${call.base}/responses`, turn.signal, {
      model, instructions: turn.instructions + (last && local ? ANSWER_NOW : ""), input, ...(tools.length ? { tools } : {}), ...(last ? { tool_choice: "none" } : {}), stream: true, store: false,
      ...(local ? {} : { max_output_tokens: MOST_TOKENS, include: ["reasoning.encrypted_content"] }),
    })) {
      switch (ev.type) {
        case "response.output_item.added":
          if (ev.item?.type === "message") yield* reply.next("\n\n");
          if (ev.item?.type === "web_search_call") { reply.broke(); yield steps.search(); }
          break;
        case "response.output_text.delta": yield* reply.add(ev.delta); break;
        case "response.refusal.done": refused = true; break;
        case "response.output_item.done":
          items.push(ev.item);
          // Words on the way to the answer, in a message of their own.
          if (ev.item?.phase === "commentary") reply.broke();
          break;
        case "response.completed": output = ev.response?.output?.length ? ev.response.output : items; break;
        case "response.incomplete": {
          const why = String(ev.response?.incomplete_details?.reason);
          throw new AgentError(why === "content_filter" ? "refused" : why === "context_limit" ? "too_long" : "cut_off", why);
        }
        case "response.failed": throw failed(ev.response?.error);
        default: if (ev.type === "error" || (!ev.type && ev.error)) throw failed(ev.error ?? ev);
      }
    }
    if (!output) throw new AgentError("unknown", "the answer stopped before its end");

    const messages = output.filter((i) => i.type === "message");
    // A server that sends its answer in one go, with no pieces before it.
    if (messages.length && !reply.said) yield* reply.add(messages.at(-1).content?.map((c: any) => c.text ?? "").join("") ?? "");
    const calls = output.filter((i) => i.type === "function_call");
    if (!calls.length) {
      if (!reply.said && (refused || messages.some((m) => m.content?.some((c: any) => c.type === "refusal")))) throw new AgentError("refused", "it answered with a refusal");
      yield* reply.add(sources(reply.said, messages.flatMap((m) => m.content ?? [])));
      return;
    }
    input.push(...output);
    reply.broke();
    for (const c of calls) {
      const { event, text } = use(turn, c.name, c.arguments);
      yield event;
      input.push({ type: "function_call_output", call_id: c.call_id, output: text });
    }
  }
  throw new AgentError("too_many_steps");
}

// MARK: Gemini's Interactions

async function* interactions({ turn, model, can, call, reply }: Ask): AsyncGenerator<AgentEvent> {
  const text = (words: string) => ({ type: "text", text: words });
  const input: any[] = [
    ...past(turn).map((m) => ({ type: m.role === "person" ? "user_input" : "model_output", content: [text(m.text)] })),
    { type: "user_input", content: content(turn, can, {
      text,
      image: (mime_type, path) => ({ type: "image", mime_type, data: base64(path) }),
      pdf: (_name, path) => ({ type: "document", mime_type: "application/pdf", data: base64(path) }),
    }) },
  ];
  const tools = turn.tools.map((t) => ({ type: "function", name: t.name, description: t.description, parameters: schema(t) }));

  for (let round = 0; round < ROUNDS; round++) {
    const last = tools.length > 0 && round === ROUNDS - 1; // it has to answer, as in responses
    const made: any[] = []; // the model's own steps, put back together from their pieces
    const args: string[] = [];
    let status = "";
    for await (const ev of call.stream(`${call.base}/interactions`, turn.signal, {
      model, system_instruction: turn.instructions, input, ...(tools.length ? { tools } : {}), stream: true, store: false,
      generation_config: { max_output_tokens: MOST_TOKENS, ...(last ? { tool_choice: "none" } : {}) },
    })) {
      switch (ev.event_type) {
        case "step.start":
          made[ev.index] = { ...ev.step };
          if (ev.step.type === "model_output") {
            yield* reply.next();
            for (const c of ev.step.content ?? []) if (c.type === "text") yield* reply.add(c.text);
          }
          break;
        case "step.delta": {
          const step = made[ev.index] ??= {};
          const { delta } = ev;
          if (delta.type === "text") {
            const last = step.content?.at(-1);
            if (last?.type === "text") last.text += delta.text; else (step.content ??= []).push(text(delta.text));
            yield* reply.add(delta.text);
          } else if (delta.type === "arguments_delta") args[ev.index] = (args[ev.index] ?? "") + (delta.arguments ?? "");
          else if (delta.type === "thought_signature") step.signature = delta.signature;
          else if (delta.type === "thought_summary") (step.summary ??= []).push(delta.content);
          break;
        }
        case "interaction.status_update": status = ev.status; break;
        case "interaction.completed": status = ev.interaction?.status ?? "completed"; break;
        case "error": throw failed(ev.error);
      }
    }
    if (status === "incomplete" || status === "requires_continuation" || status === "budget_exceeded") throw new AgentError("cut_off", status);
    if (status !== "completed" && status !== "requires_action") throw new AgentError("unknown", `the answer stopped before its end (${status || "no status"})`);

    const back: any[] = [];
    for (const [i, step] of made.entries()) {
      if (step?.type !== "function_call") continue;
      const given = args[i] ?? step.arguments;
      const { event, text: said, failed: is_error } = use(turn, step.name, given);
      yield event;
      try { if (typeof given === "string") step.arguments = JSON.parse(given || "{}"); } catch { step.arguments = {}; }
      back.push({ type: "function_result", name: step.name, call_id: step.id, result: [text(said)], ...(is_error ? { is_error } : {}) });
    }
    if (!back.length) return;
    input.push(...made.filter(Boolean), ...back);
    reply.broke();
  }
  throw new AgentError("too_many_steps");
}

// MARK: What's running on this Mac

/** One model on this Mac, and what its app says it can do. */
export type LocalModel = { id: string; images: boolean; tools: boolean };
export type LocalApp = { app: string; baseUrl: string; models: LocalModel[] };

/** Asks the app at this address what it is and what its models can do. Every call here is free and starts no model. */
async function lookAt(call: Caller, signal: AbortSignal, only?: string): Promise<LocalApp> {
  const root = call.base.replace(/\/v\d\w*$/, "");
  const res = await call.ask(`${call.base}/models`, signal);
  const list: any = await res.json().catch(() => undefined);
  if (!res.ok) throw failed(list?.error ?? "", res.status);
  const all: any[] = Array.isArray(list?.data) ? list.data.filter((m: any) => typeof m?.id === "string") : [];

  const studio = await call.json(`${root}/api/v1/models`, signal);
  if (Array.isArray(studio?.models)) {
    const models = studio.models.filter((m: any) => m.type === "llm").map((m: any) => ({
      id: m.key, images: m.capabilities?.vision === true, tools: m.capabilities?.trained_for_tool_use === true,
    }));
    return { app: "LM Studio", baseUrl: call.base, models };
  }
  if (typeof (await call.json(`${root}/api/version`, signal))?.version === "string") {
    const models: LocalModel[] = [];
    for (const { id } of all) {
      if (only && id !== only && id !== `${only}:latest`) continue;
      const shown = await call.json(`${root}/api/show`, signal, { model: id });
      const can: string[] = shown?.capabilities ?? [];
      // Ollama also lists models that run on its own computers. Those aren't on this Mac.
      if (can.includes("completion") && !shown.remote_host && !shown.remote_model) models.push({ id, images: can.includes("vision"), tools: can.includes("tools") });
    }
    return { app: "Ollama", baseUrl: call.base, models };
  }
  // llama.cpp names what a model reads in its list, and works out the tools itself. Any other app gets words only.
  const llama = all.some((m) => m.owned_by === "llamacpp");
  return {
    app: llama ? "llama.cpp" : PROVIDERS.local.who.provider, baseUrl: call.base,
    models: all.map((m) => ({ id: m.id, images: m.architecture?.input_modalities?.includes("image") === true, tools: llama })),
  };
}

/** The apps with models that are open on this Mac now, for setup. */
export async function findLocal(ask: typeof fetch = fetch, signal: AbortSignal = AbortSignal.timeout(5000)): Promise<LocalApp[]> {
  const found = await Promise.allSettled([11434, 1234, 8080].map((port) => lookAt(new Caller(`http://127.0.0.1:${port}/v1`, {}, ask), signal)));
  return found.flatMap((f) => (f.status === "fulfilled" && f.value.models.length ? [f.value] : []));
}

// MARK: The agent

export function api(settings: AgentSettings, parts: Parts = {}): Agent {
  const provider: Provider = Object.hasOwn(PROVIDERS, settings.provider ?? "") ? settings.provider! : "openai";
  const usual = PROVIDERS[provider];
  const local = provider === "local";
  // A folder needs a program that keeps to it, and a sign-in with a plan isn't written yet.
  if (settings.folder || (settings.auth && settings.auth !== "key" && !(local && settings.auth === "none"))) return notBuilt(settings, usual.label, usual.who);

  const key = parts.key ?? (() => process.env[usual.key]?.trim() || undefined);
  const can = { ...usual.can };
  let model = settings.model || usual.model;
  // What answers at the local address: by its usual port, until it's been asked.
  let app = local ? { ":11434": "Ollama", ":1234": "LM Studio" }[(settings.baseUrl || usual.base).match(/:\d+(?=\/|$)/)?.[0] ?? ""] : undefined;
  let looked = false;
  const label = () => app ?? usual.label;

  /** Who to call, with this provider's key and no other. */
  function caller(): Caller {
    const base = address(provider, settings.baseUrl, provider === "gemini" ? "v1beta" : "v1");
    const k = key();
    if (!k && !local) throw new AgentError("auth", `no ${usual.key}`, "no_key");
    // A key with a space or a line break in it can't be sent, and the error would repeat it.
    if (k && !/^[\x21-\x7e]+$/.test(k)) throw new AgentError("auth", `${usual.key} has characters no key has`);
    const headers: Record<string, string> = !k ? {} : provider === "gemini" ? { "x-goog-api-key": k } : { authorization: `Bearer ${k}` };
    return new Caller(base, headers, parts.fetch ?? fetch);
  }

  /** Learns which app has the model, and what the model can do. */
  async function look(call: Caller, signal: AbortSignal) {
    const wanted = settings.model || undefined;
    const found = await lookAt(call, signal, wanted);
    app = found.app;
    // llama.cpp has one model and answers with it whatever it's asked for.
    const it = wanted && app !== "llama.cpp" ? found.models.find((m) => m.id === wanted || m.id === `${wanted}:latest`) : found.models[0];
    if (!it) throw new AgentError("model", `${app} has ${found.models.map((m) => m.id).join(", ") || "no models"}`);
    model = it.id;
    can.images = it.images;
    can.tools = it.tools;
    looked = true;
  }

  return {
    id: "api",
    get label() { return label(); },
    get model() { return model ?? "the first one it has"; },
    billing: usual.billing,
    get who() { return app ? { ...usual.who, provider: app } : usual.who; },
    can,

    /** Asks about the key and the model. That's free: no reply is made. */
    async check(signal): Promise<Check> {
      try {
        const call = caller();
        if (local) { await look(call, signal); return { ok: true }; }
        const res = await call.ask(`${call.base}/models/${encodeURIComponent(model!)}`, signal);
        const said: any = await res.json().catch(() => undefined);
        if (res.ok) return { ok: true };
        // An OpenAI key can be made without the right to look up models. It may still answer.
        if (res.status === 403 && /missing scopes/i.test(said?.error?.message ?? "")) {
          log(`${usual.label}: this key can't look up models, so it's tried at the first reply.`);
          return { ok: true };
        }
        throw failed(said?.error, res.status);
      } catch (err) {
        if (err instanceof AgentError) return { ok: false, code: err.code, detail: err.message, ...(err.variant ? { variant: err.variant } : {}) };
        throw err;
      }
    },

    async *run(turn) {
      const reply = new Reply();
      try {
        const call = caller();
        if (local && !looked) await look(call, turn.signal);
        const talk = (t: Turn) => {
          const ask: Ask = { turn: t, model: model!, can, call, reply };
          return provider === "gemini" ? interactions(ask) : responses(ask, local);
        };
        let began = false;
        try { for await (const event of talk(turn)) { began = true; yield event; } } catch (err) {
          // A small model may not hold the thread. The last few messages often fit.
          if (began || !(err instanceof AgentError) || err.code !== "too_long" || turn.history.length <= SHORTER) throw err;
          log(`${label()}: the thread is too long for ${model}, so only its last ${SHORTER} messages went.`);
          yield* talk({ ...turn, history: turn.history.slice(-SHORTER) });
        }
      } catch (err: any) {
        if (turn.signal.aborted) return;
        if (err instanceof AgentError) throw err;
        throw new AgentError("unknown", String(err?.cause?.code ?? err?.stack ?? err));
      }
    },
  };
}
