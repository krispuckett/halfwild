// Models called with a key, or running on this Mac: the shared suite for each of the three against
// a stand-in for its API, then what only they have to get right. No key, no account, no cost.
//   node --no-warnings --test test/agents/api.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { fixture } from "../helpers.ts";
import { suite, REPLY, type Case } from "./suite.ts";
import { fixturePath, playHTTP, readFixture } from "./play.ts";
import { api, codeFor, findLocal, sources } from "../../agents/api.ts";
import { AgentError, type AgentEvent, type Turn } from "../../agents/agent.ts";
import { saveMedia } from "../../media.ts";
import type { AgentSettings } from "../../config.ts";

const KEY = "sk-proj-only-for-this-test";
const stateless = {
  resume: "it keeps no session: the thread's messages go along each time",
  lost: "it keeps no session",
};
const noFolder = "a model called with a key never runs in a folder";
type Provider = NonNullable<AgentSettings["provider"]>;

/** The agent on a stand-in for its API. What it asked the model is everything sent to `at`. */
async function open(provider: Provider, name: Case, at: string) {
  const server = await playHTTP(fixturePath(provider, name));
  const settings: AgentSettings = { id: "api", provider, baseUrl: server.base, ...(provider === "local" ? { model: "gemma4" } : {}) };
  return {
    agent: api(settings, { key: () => (provider === "local" ? undefined : KEY) }),
    asked: () => server.calls.filter((c) => c.call === at).map((c) => c.body),
    calls: server.calls, close: server.close,
  };
}

const usual = ["auth", "billing", "rate_limit", "busy", "model", "offline", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"] as const;
suite({ name: "openai", codes: [...usual], without: stateless, folder: noFolder, open: (name) => open("openai", name, "POST /v1/responses") });
suite({
  name: "gemini", codes: [...usual], folder: noFolder,
  without: { ...stateless, preamble: "Gemini's search is off, and the tool case has words before its tool" },
  open: (name) => open("gemini", name, "POST /v1beta/interactions"),
});
suite({
  name: "local", codes: ["busy", "model", "offline", "too_long", "too_many_steps", "cut_off", "bad_request"], folder: noFolder,
  without: { ...stateless, preamble: "a model on this Mac has no web search" },
  open: (name) => open("local", name, "POST /v1/responses"),
});

// MARK: One turn, on its own

const turn = (message: Partial<Turn["message"]> = {}, more: Partial<Turn> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "Be brief", history: [],
  message: { text: "hi", notes: [], images: [], files: [], ...message }, tools: [], toolServer: { url: "", token: "" }, signal: new AbortController().signal, ...more,
});
const collect = async (events: AsyncIterable<AgentEvent>) => { const out: AgentEvent[] = []; for await (const e of events) out.push(e); return out; };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

type Asked = { url: string; init: RequestInit & { headers: Record<string, string> }; body?: any };
/** A fetch that answers each call with `answer`, and keeps what it was asked. */
function stub(answer: (asked: Asked) => Response) {
  const calls: Asked[] = [];
  const ask = (async (url: any, init: any) => {
    const asked = { url: String(url), init, body: init.body && JSON.parse(init.body) };
    calls.push(asked);
    return answer(asked);
  }) as typeof fetch;
  return { fetch: ask, calls };
}
const events = (list: any[]) => new Response(list.map((e) => `data: ${JSON.stringify(e)}\n\n`).join(""), { headers: { "content-type": "text/event-stream" } });
/** A fixture's nth answer, as a response. */
const played = (provider: string, name: string, n = 0) => {
  const steps = readFixture(fixturePath(provider, name));
  const starts = steps.flatMap((s, i) => (s.on?.startsWith("POST /v1") ? [i] : []));
  return events(steps.slice(starts[n] + 1, starts[n + 1]).flatMap((s) => (s.say && s.say !== "[DONE]" ? [s.say] : [])));
};

test("the key goes in one header, to its own provider, and a redirect isn't followed", async () => {
  process.env.OPENAI_API_KEY = "sk-proj-openai-only";
  process.env.GEMINI_API_KEY = "AIza-gemini-only";
  delete process.env.LOCAL_API_KEY;
  try {
    for (const [provider, url, header, key] of [
      ["openai", "https://api.openai.com/v1/responses", "authorization", "Bearer sk-proj-openai-only"],
      ["gemini", "https://generativelanguage.googleapis.com/v1beta/interactions", "x-goog-api-key", "AIza-gemini-only"],
      ["local", "http://127.0.0.1:11434/v1/responses", "", ""],
    ] as const) {
      const { fetch, calls } = stub(({ url }) => (/show$/.test(url) ? json({ capabilities: ["completion"] }) : /version$/.test(url) ? json({ version: "1" })
        : /v1\/models$/.test(url) && !/api/.test(url) ? json({ data: [{ id: "m" }] }) : /responses|interactions/.test(url) ? played(provider, "append") : json({}, 404)));
      await collect(api({ id: "api", provider }, { fetch }).run(turn()));
      assert.equal(calls.at(-1)!.url, url);
      for (const { url, init } of calls) {
        const sent = JSON.stringify([url, { ...init, signal: undefined }]);
        assert.equal(init.redirect, "error");
        assert.equal(sent.split("only").length - 1, key ? 1 : 0, "one key at most, once");
        if (header) assert.equal(init.headers[header], key);
      }
    }
  } finally { delete process.env.OPENAI_API_KEY; delete process.env.GEMINI_API_KEY; }
});

test("nothing is stored at the provider, and what one answer may write is capped", async () => {
  for (const provider of ["openai", "gemini"] as const) {
    const { fetch, calls } = stub(() => played(provider, "append"));
    await collect(api({ id: "api", provider }, { fetch, key: () => KEY }).run(turn()));
    assert.equal(calls[0].body.store, false);
    assert.equal(calls[0].body.max_output_tokens ?? calls[0].body.generation_config.max_output_tokens, 32_000);
  }
});

test("an address that isn't safe is refused before the key or a word goes out", async () => {
  const no = async (settings: Partial<AgentSettings>) => {
    const { fetch, calls } = stub(() => json({}));
    const agent = api({ id: "api", ...settings }, { fetch, key: () => KEY });
    const check = await agent.check(new AbortController().signal);
    await assert.rejects(collect(agent.run(turn())), { code: "unsafe" });
    assert.equal(calls.length, 0);
    return (check as any).code;
  };
  assert.equal(await no({ provider: "openai", baseUrl: "http://api.example.com/v1" }), "unsafe", "a key in the clear");
  assert.equal(await no({ provider: "gemini", baseUrl: "http://192.168.1.4/v1beta" }), "unsafe");
  assert.equal(await no({ provider: "openai", baseUrl: "not an address" }), "unsafe");
  assert.equal(await no({ provider: "local", baseUrl: "https://models.example.com/v1" }), "unsafe", "a model somewhere else isn't on this Mac");
  assert.equal(await no({ provider: "local", baseUrl: "http://127.0.0.1.example.com:11434" }), "unsafe");
});

test("no key, and a key with a line break in it, never reach the network or the log", async () => {
  const { fetch, calls } = stub(() => json({}));
  const signal = new AbortController().signal;
  assert.deepEqual(await api({ id: "api", provider: "gemini" }, { fetch, key: () => undefined }).check(signal), { ok: false, code: "auth", detail: "no GEMINI_API_KEY", variant: "no_key" });
  const broken = await api({ id: "api", provider: "openai" }, { fetch, key: () => "sk-proj-half\nand-the-rest" }).check(signal) as any;
  assert.equal(broken.code, "auth");
  assert.doesNotMatch(broken.detail, /half|rest/);
  assert.equal(calls.length, 0);
});

test("the check is one free question about the model", async () => {
  const check = async (answer: () => Response, provider: Provider = "openai") => {
    const { fetch, calls } = stub(answer);
    const said: any = await api({ id: "api", provider }, { fetch, key: () => KEY }).check(new AbortController().signal);
    assert.deepEqual(calls.map((c) => c.init.method), ["GET"]);
    return said.ok ? "ok" : said.code;
  };
  assert.equal(await check(() => json({ id: "gpt-6.2-sol" })), "ok");
  assert.equal(await check(() => json({ error: { code: "invalid_api_key" } }, 401)), "auth");
  assert.equal(await check(() => json({ error: { code: "model_not_found" } }, 404)), "model");
  assert.equal(await check(() => json({ error: { message: "You have insufficient permissions for this operation. Missing scopes: api.model.read." } }, 403)), "ok", "a key made for replies only");
  assert.equal(await check(() => json({ error: { code: 400, message: "API key not valid. Please pass a valid API key.", status: "INVALID_ARGUMENT" } }, 400), "gemini"), "auth");
  assert.equal(await check(() => { throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ENOTFOUND" } }); }), "offline");
});

test("an error's own code wins over its status", () => {
  const cases: [number, string, string, string][] = [
    [429, "insufficient_quota", "", "billing"], [429, "project_spend_limit_exceeded", "", "billing"], [429, "rate_limit_exceeded", "Please try again in 11s", "rate_limit"],
    [429, "rate_limit_exceeded", "Request too large for gpt-6.2-sol on tokens per min", "too_long"], [429, "quota_exceeded", "", "billing"],
    [403, "misalignment_policy_violation", "", "refused"], [403, "permission_denied", "Your API key was reported as leaked.", "auth"], [403, "permission_denied", "Your project has been denied access", "billing"],
    [400, "invalid_prompt", "flagged as potentially violating our usage policy", "refused"], [400, "invalid_prompt", "Unknown item", "bad_request"],
    [400, "exceed_context_size_error", "", "too_long"], [413, "", "", "bad_request"], [500, "toString", "", "busy"], [0, "", "", "unknown"],
  ];
  for (const [status, code, message, want] of cases) assert.equal(codeFor(status, code, message), want, `${status} ${code} ${message}`);
});

test("the thread goes as messages, with the new one last, and the model's own steps go back as they came", async () => {
  const history: Turn["history"] = [{ role: "person", text: "Remember the heron" }, { role: "agent", text: "I will" }, { role: "person", text: " " }];
  const ran: any[] = [];
  const tools: Turn["tools"] = [{ name: "todo_add", status: "Adding a to-do", group: "To-dos", description: "Adds", shape: {}, run: (a) => { ran.push(a); return "Added it"; } }];
  for (const provider of ["openai", "gemini"] as const) {
    let n = 0;
    const { fetch, calls } = stub(() => played(provider, "tool", n++));
    await collect(api({ id: "api", provider }, { fetch, key: () => KEY }).run(turn({ notes: ["It's noon"] }, { history, tools })));
    const [first, second] = calls.map((c) => c.body);
    assert.equal(first.instructions ?? first.system_instruction, "Be brief");
    assert.equal(first.input.length, 3, "a blank message isn't sent");
    assert.deepEqual(second.input.slice(0, 3), first.input, "what was sent before isn't changed");
    if (provider === "openai") {
      assert.deepEqual(first.input.slice(0, 2), [{ type: "message", role: "user", content: "Remember the heron" }, { type: "message", role: "assistant", content: "I will" }]);
      assert.deepEqual(first.input[2].content, [{ type: "input_text", text: "hi\n\nIt's noon" }]);
      assert.deepEqual(second.input.slice(3).map((i: any) => [i.type, i.encrypted_content ?? i.output ?? i.name]), [["reasoning", "gAAAAsealed"], ["function_call", "todo_add"], ["function_call_output", "Added it"]]);
    } else {
      assert.deepEqual(first.input.map((i: any) => i.type), ["user_input", "model_output", "user_input"]);
      assert.deepEqual(second.input.slice(3), [
        { type: "thought", signature: "EvEFsealed" },
        { type: "model_output", content: [{ type: "text", text: "I'll add that." }] },
        { type: "function_call", id: "call1", signature: "EuEDcall", name: "todo_add", arguments: { title: "Buy bread" } },
        { type: "function_result", name: "todo_add", call_id: "call1", result: [{ type: "text", text: "Added it" }] },
      ]);
    }
  }
  assert.equal(ran.length, 2);
});

test("arguments that aren't JSON, and a tool that isn't there, are said back to the model", async () => {
  let n = 0;
  const call = (name: string, args: string) => events([{ type: "response.completed", response: { output: [{ type: "function_call", call_id: "c", name, arguments: args }] } }]);
  const { fetch, calls } = stub(() => [call("todo_add", "{oops"), call("rm", "{}"), played("openai", "append")][n++]);
  const out = await collect(api({ id: "api" }, { fetch, key: () => KEY }).run(turn()));
  assert.deepEqual(calls.at(-1)!.body.input.filter((i: any) => i.output).map((i: any) => i.output), ["Those arguments aren't valid JSON.", "That tool isn't available right now."]);
  assert.equal(out.filter((e) => e.type === "text").map((e: any) => e.text).join(""), REPLY);
});

test("on its last step the model keeps its tools in the request and is told not to use them, so it answers", async () => {
  const tool = { name: "todo_list", group: "To-dos", status: "Checking the to-dos", description: "The list.", shape: {}, run: () => "Empty." };
  for (const provider of ["openai", "gemini", "local"] as const) {
    let asked = 0;
    const again = () => (provider === "gemini"
      ? events([{ event_type: "step.start", index: 0, step: { type: "function_call", id: "c", name: "todo_list", arguments: {} } }, { event_type: "interaction.completed", interaction: { status: "requires_action" } }])
      : events([{ type: "response.completed", response: { output: [{ type: "function_call", call_id: "c", name: "todo_list", arguments: "{}" }] } }]));
    const { fetch, calls } = stub(({ url }) => (/show$/.test(url) ? json({ capabilities: ["completion", "tools"] }) : /version$/.test(url) ? json({ version: "1" })
      : /models$/.test(url) ? json({ data: [{ id: "m" }] }) : ++asked < 12 ? again() : played(provider, "append")));
    const out = await collect(api({ id: "api", provider, model: "m" }, { fetch, key: () => KEY }).run(turn({}, { tools: [tool] })));
    assert.equal(out.filter((e) => e.type === "text").map((e: any) => e.text).join(""), REPLY, provider);
    const rounds = calls.filter((c) => /responses$|interactions$/.test(c.url)).map((c) => c.body);
    const choice = (body: any) => (provider === "gemini" ? body.generation_config.tool_choice : body.tool_choice);
    assert.deepEqual(rounds.map(choice), [...Array(11).fill(undefined), "none"], provider);
    assert.ok(rounds.every((body) => body.tools.some((t: any) => t.name === "todo_list")), provider);
    // Ollama passes over tool_choice, so a model on this Mac is told in words too.
    assert.equal(/don't use a tool/i.test(rounds.at(-1).instructions ?? rounds.at(-1).system_instruction), provider === "local");
    assert.equal(rounds[10].instructions ?? rounds[10].system_instruction, "Be brief");
  }
});

test("a searched answer links to where it came from, once, and only to web pages", () => {
  const cite = (url: string, title = "Market [hours]") => ({ type: "output_text", annotations: [{ type: "url_citation", url, title }] });
  assert.equal(sources("Opens at 8.", [cite("https://a.example/hours_(new)"), cite("https://a.example/hours_(new)")]), "\n\nSources: [Market hours](https://a.example/hours_%28new%29)");
  assert.equal(sources("Opens at 8 ([a](https://a.example/hours?utm_source=openai)).", [cite("https://a.example/hours")]), "");
  assert.equal(sources("Opens at 8.", [cite("javascript:alert(1)"), cite("nonsense"), { type: "output_text" }]), "");
});

test("photos, a PDF, a text file and a picture sent as a file go the way each API takes them", async () => {
  const { images, files } = saveMedia({ clientId: "api-parts-0001", images: [fixture("sky.png")], imageText: ["EXIT 12"], files: [
    { name: "market.pdf", data: fixture("market.pdf") },
    { name: "photo.png", data: fixture("sky.png") },
    { name: "archive.zip", data: Buffer.from([0x50, 0x4b, 3, 4, 0, 0]).toString("base64") },
  ] });
  const message = { images: images.map((i) => ({ path: i.path, mediaType: i.mediaType, words: i.text })), files };
  const sent = async (provider: Provider) => {
    const { fetch, calls } = stub(() => played(provider, "append"));
    await collect(api({ id: "api", provider }, { fetch, key: () => KEY }).run(turn(message)));
    return calls[0].body.input[0].content;
  };
  const openai = await sent("openai");
  assert.deepEqual(openai.map((c: any) => c.type), ["input_text", "input_image", "input_text", "input_file", "input_text", "input_image"]);
  assert.match(openai[0].text, /"archive\.zip", a file you can't open here/);
  assert.equal(openai[1].image_url, `data:image/png;base64,${fixture("sky.png")}`);
  assert.deepEqual(openai[3], { type: "input_file", filename: "market.pdf", file_data: `data:application/pdf;base64,${fixture("market.pdf")}` });
  const gemini = await sent("gemini");
  assert.deepEqual(gemini.map((c: any) => c.type), ["text", "image", "text", "document", "text", "image"]);
  assert.deepEqual(gemini[3], { type: "document", mime_type: "application/pdf", data: fixture("market.pdf") });
});

test("a thread too long for the model is tried once more with its last messages", async () => {
  const history = Array.from({ length: 20 }, (_, i) => ({ role: "person" as const, text: `message ${i}` }));
  const tooLong = () => json({ error: { type: "exceed_context_size_error", message: "" } }, 400);
  let n = 0;
  const { fetch, calls } = stub(() => (n++ ? played("openai", "append") : tooLong()));
  await collect(api({ id: "api" }, { fetch, key: () => KEY }).run(turn({}, { history })));
  assert.deepEqual(calls.map((c) => c.body.input.length), [21, 7]);
  assert.equal(calls[1].body.input[0].content, "message 14");
  await assert.rejects(collect(api({ id: "api" }, { fetch: stub(tooLong).fetch, key: () => KEY }).run(turn({}, { history }))), { code: "too_long" });
});

test("a turn stopped before it starts ends quietly", async () => {
  const stopped = new AbortController();
  stopped.abort();
  const { fetch } = stub(({ init }) => { init.signal!.throwIfAborted(); return json({}); });
  assert.deepEqual(await collect(api({ id: "api" }, { fetch, key: () => KEY }).run(turn({}, { signal: stopped.signal }))), []);
});

test("a folder, or a sign-in with a plan, says it isn't built instead of running without it", async () => {
  for (const more of [{ folder: "/tmp" }, { auth: "chatgpt" as const }]) {
    assert.equal(((await api({ id: "api", ...more }, { key: () => KEY }).check(new AbortController().signal)) as any).variant, "not_built");
  }
});

// MARK: On this Mac

/** Stands in for Ollama on 11434 and LM Studio on 1234. */
const mac = (up = ["11434", "1234"]) => stub(({ url, body }) => {
  const { port, pathname } = new URL(url);
  if (!up.includes(port)) throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNREFUSED" } });
  if (port === "11434") {
    if (pathname === "/v1/models") return json({ data: ["cloudy:cloud", "gemma4:latest", "words:latest", "embed:latest"].map((id) => ({ id })) });
    if (pathname === "/api/version") return json({ version: "0.34.0" });
    if (pathname === "/api/show") return json({
      "cloudy:cloud": { capabilities: ["completion", "tools"], remote_host: "https://ollama.com:443" },
      "gemma4:latest": { capabilities: ["completion", "tools", "vision"] }, "words:latest": { capabilities: ["completion"] }, "embed:latest": { capabilities: ["embedding"] },
    }[body.model as string]);
  } else {
    if (pathname === "/v1/models") return json({ data: [{ id: "google/gemma-4" }] });
    if (pathname === "/api/v1/models") return json({ models: [{ type: "embedding", key: "nomic" }, { type: "llm", key: "google/gemma-4", capabilities: { vision: false, trained_for_tool_use: true } }] });
  }
  return pathname.endsWith("/responses") ? played("openai", "append") : json({ error: "not found" }, 404);
});

test("setup finds the apps that are open, and only models that are on this Mac", async () => {
  assert.deepEqual(await findLocal(mac().fetch), [
    { app: "Ollama", baseUrl: "http://127.0.0.1:11434/v1", models: [{ id: "gemma4:latest", images: true, tools: true }, { id: "words:latest", images: false, tools: false }] },
    { app: "LM Studio", baseUrl: "http://127.0.0.1:1234/v1", models: [{ id: "google/gemma-4", images: false, tools: true }] },
  ]);
  assert.deepEqual(await findLocal(mac([]).fetch), []);
});

test("a model on this Mac gets only what its app says it can take", async () => {
  const { fetch, calls } = mac();
  const agent = api({ id: "api", provider: "local", model: "words" }, { fetch });
  assert.deepEqual(await agent.check(new AbortController().signal), { ok: true });
  assert.deepEqual([agent.label, agent.model, agent.who.provider, agent.can], ["Ollama", "words:latest", "Ollama", { images: false, pdfs: false, web: false, tools: false }]);
  const { images } = saveMedia({ clientId: "api-local-0001", images: [fixture("sky.png")], imageText: ["EXIT 12"] });
  const tools: Turn["tools"] = [{ name: "todo_add", status: "", group: "", description: "", shape: {}, run: () => "" }];
  await collect(agent.run(turn({ images: images.map((i) => ({ path: i.path, mediaType: i.mediaType, words: i.text })) }, { tools })));
  const { body } = calls.at(-1)!;
  assert.equal(body.tools, undefined);
  assert.deepEqual(body.input[0].content.map((c: any) => c.type), ["input_text", "input_text", "input_text"]);
  assert.match(JSON.stringify(body), /you can't see pictures.*EXIT 12/);
});

test("a model that runs on Ollama's computers isn't one on this Mac, and one that isn't there says so", async () => {
  const signal = new AbortController().signal;
  for (const model of ["cloudy:cloud", "nothing"]) {
    const { fetch, calls } = mac();
    const agent = api({ id: "api", provider: "local", model }, { fetch });
    assert.equal(((await agent.check(signal)) as any).code, "model");
    await assert.rejects(collect(agent.run(turn())), (err: AgentError) => err.code === "model");
    assert.ok(!calls.some((c) => c.url.endsWith("/responses")), "no words went out");
  }
});

test("with its app closed it says which one to open, and with no model picked it takes the first", async () => {
  const signal = new AbortController().signal;
  const closed = api({ id: "api", provider: "local", baseUrl: "http://localhost:1234" }, { fetch: mac([]).fetch });
  assert.deepEqual([((await closed.check(signal)) as any).code, closed.who], ["offline", { provider: "LM Studio", local: true }]);
  const agent = api({ id: "api", provider: "local", baseUrl: "http://localhost:1234" }, { fetch: mac().fetch });
  await agent.check(signal);
  assert.equal(agent.model, "google/gemma-4");
});
