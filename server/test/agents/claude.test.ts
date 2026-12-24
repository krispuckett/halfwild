// Claude with a key and no folder: the shared suite on the SDK's messages played back, then what
// only Claude has to get right. No key and no SDK needed.
//   node --no-warnings --test test/agents/claude.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { fixture } from "../helpers.ts";
import { suite } from "./suite.ts";
import { fixturePath, playSDK } from "./play.ts";
import { blocks, claude, codeForWords, prompt } from "../../agents/claude/claude.ts";
import { saveMedia } from "../../media.ts";
import type { Agent, Turn } from "../../agents/agent.ts";

const KEY = "sk-ant-api03-only-for-this-test";
const answering = (status: number) => (async () => new Response("{}", { status })) as unknown as typeof fetch;

suite({
  name: "claude",
  codes: ["auth", "billing", "rate_limit", "busy", "model", "offline", "unsafe", "budget", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"],
  without: {
    resume: "with no folder Claude keeps no session: the thread's messages go along each time",
    lost: "with no folder Claude keeps no session",
  },
  folder: "Claude in a folder has a suite of its own, claude-folder.test.ts",
  open(name) {
    const { query, asked } = name === "ready" ? { query: async function* () {}, asked: [] } : playSDK(fixturePath("claude", name));
    return {
      agent: claude({ id: "claude", auth: "key" }, { query, fetch: answering(200), key: () => KEY }),
      asked: () => asked.map((a) => JSON.stringify({ ...a, options: { ...a.options, abortController: undefined } })),
    };
  },
});

const abort = () => new AbortController().signal;
const check = (parts: Parameters<typeof claude>[1], settings = {}) =>
  claude({ id: "claude", ...settings }, { query: async function* () {}, key: () => KEY, ...parts }).check(abort());

test("the free check: no key, a wrong key, a model Anthropic doesn't have, and no internet", async () => {
  assert.deepEqual(await check({ key: () => undefined }), { ok: false, code: "auth", detail: "no ANTHROPIC_API_KEY", variant: "no_key" });
  const codes: string[] = [];
  for (const status of [401, 403, 404, 429, 529]) codes.push(((await check({ fetch: answering(status) })) as any).code);
  assert.deepEqual(codes, ["auth", "auth", "model", "rate_limit", "busy"]);
  const offline = await check({ fetch: (async () => { throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ENOTFOUND" } }); }) as any });
  assert.deepEqual(offline, { ok: false, code: "offline", detail: "ENOTFOUND" });
});

test("the check asks about the model with the key, and nothing that costs money", async () => {
  let asked: any;
  await check({ fetch: (async (url: any, init: any) => { asked = { url: String(url), ...init }; return new Response("{}"); }) as any }, { model: "claude-opus-5-5" });
  assert.equal(asked.url, "https://api.anthropic.com/v1/models/claude-opus-5-5");
  assert.equal(asked.method, undefined);
  assert.equal(asked.headers["x-api-key"], KEY);
});

/** What the SDK was handed for one plain turn. */
async function handed(settings = {}) {
  const { query, asked } = playSDK(fixturePath("claude", "append"));
  const agent = claude({ id: "claude", ...settings }, { query, key: () => KEY });
  for await (const _ of agent.run(turn())) { /* only the options matter */ }
  return asked[0].options;
}
const turn = (message: Partial<Turn["message"]> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "Be brief", history: [],
  message: { text: "hi", notes: [], images: [], files: [], ...message }, tools: [], toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_x.y" }, signal: abort(),
});

test("with no folder it gets the web and Halfwild's tools, and nothing of the person's own Claude", async () => {
  const o = await handed();
  assert.deepEqual(o.tools, ["WebSearch", "WebFetch"]);
  assert.deepEqual([o.settingSources, o.strictMcpConfig, o.persistSession, o.permissionPrompts], [[], true, false, "none"]);
  assert.deepEqual(o.disallowedTools, ["AskUserQuestion"]);
  assert.deepEqual(o.mcpServers.halfwild, { type: "http", url: "http://127.0.0.1:1/mcp", headers: { Authorization: "Bearer halfwild_x.y" }, alwaysLoad: true });
});

test("Claude's program gets the one key, and settings that keep it and the account where they are", async () => {
  process.env.OPENAI_API_KEY = "sk-proj-someone-elses";
  process.env.ANTHROPIC_AUTH_TOKEN = "another-account";
  try {
    const { env } = await handed();
    assert.equal(env.ANTHROPIC_API_KEY, KEY);
    assert.equal(env.OPENAI_API_KEY, undefined);
    assert.equal(env.ANTHROPIC_AUTH_TOKEN, undefined);
    assert.deepEqual([env.CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST, env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB, env.CLAUDE_CODE_DISABLE_AUTO_MEMORY, env.CLAUDE_CODE_DISABLE_FILE_MENTIONS], ["1", "1", "1", "1"]);
    assert.equal((await handed({ passEnv: ["OPENAI_API_KEY"] })).env.OPENAI_API_KEY, "sk-proj-someone-elses", "unless the person allowed it by name");
  } finally { delete process.env.OPENAI_API_KEY; delete process.env.ANTHROPIC_AUTH_TOKEN; }
});

test("a key Claude's program writes in two pieces is still taken out of the log", async () => {
  const wrote: string[] = [];
  const real = console.log;
  console.log = (line: string) => { wrote.push(line); };
  try {
    const agent = claude({ id: "claude" }, { key: () => KEY, query: async function* ({ options }) {
      options.stderr("using sk-ant-api0");
      options.stderr("3-only-for-this-test\nand a last line");
      yield { type: "result", subtype: "success" };
    } });
    for await (const _ of agent.run(turn())) { /* only the log matters */ }
  } finally { console.log = real; }
  assert.deepEqual(wrote, ["claude: using [hidden]", "claude: and a last line"]);
});

test("with no key it never starts Claude, so a sign-in on this Mac is never used", async () => {
  let started = false;
  const agent = claude({ id: "claude" }, { key: () => undefined, query: async function* () { started = true; } });
  await assert.rejects(async () => { for await (const _ of agent.run(turn())) { /* nothing comes */ } }, { code: "auth", variant: "no_key" });
  assert.equal(started, false);
});

test("a cloud account isn't built yet, and says so instead of running without it", async () => {
  assert.deepEqual(await check({}, { auth: "cloud" as const }), { ok: false, code: "unknown", detail: "Claude: not built yet", variant: "not_built" });
});

test("photos, a PDF, a text file and a picture sent as a file become content blocks; anything else is named", () => {
  const { images, files } = saveMedia({ clientId: "blocks-0001", images: [fixture("sky.jpg"), fixture("sky.png")], imageText: ["", "EXIT 12"], files: [
    { name: "market.pdf", data: fixture("market.pdf") },
    { name: "notes.md", data: Buffer.from("# List\nBread").toString("base64") },
    { name: "photo.png", data: fixture("sky.png") },
    { name: "archive.zip", data: Buffer.from([0x50, 0x4b, 3, 4, 0, 0]).toString("base64") },
  ] });
  const can = (claude({ id: "claude" }) as Agent).can;
  const out = blocks(turn({ images: images.map((i) => ({ path: i.path, mediaType: i.mediaType, words: i.text })), files }), can);
  assert.deepEqual(out.map((b) => b.type), ["image", "image", "text", "document", "document", "text", "image", "text"]);
  assert.deepEqual(out[0].source, { type: "base64", media_type: "image/jpeg", data: fixture("sky.jpg") });
  assert.equal(out[2].text, "Words the phone read off photo 2: EXIT 12");
  assert.deepEqual(out[3], { type: "document", source: { type: "base64", media_type: "application/pdf", data: fixture("market.pdf") }, title: "market.pdf" });
  assert.deepEqual(out[4], { type: "document", source: { type: "text", media_type: "text/plain", data: "# List\nBread" }, title: "notes.md" });
  assert.match(out[7].text, /"archive\.zip", a file you can't open here \(only pictures, PDFs and text files come through\)/);
});

test("a message that begins with a slash goes as words, or Claude's program would run it as a command", async () => {
  const can = (claude({ id: "claude" }) as Agent).can;
  const goes = async (text: string) => { for await (const m of prompt(turn({ text }), can)) return m.message.content[0].text; };
  assert.equal(await goes("/config theme=light"), " /config theme=light");
  assert.equal(await goes("what's in /etc?"), "what's in /etc?");
});

test("an error that comes only as words still finds its code", () => {
  const found = ["Invalid API key", "Your credit balance is too low", "529 Overloaded", "Prompt is too long", "fetch failed", "a bad day"].map(codeForWords);
  assert.deepEqual(found, ["auth", "billing", "busy", "too_long", "offline", undefined]);
});
