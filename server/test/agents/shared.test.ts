// The pieces every agent's module is built from: the tool endpoint, the stdio program, SSE, the
// folder and environment rules, the words, and the log.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join, parse } from "node:path";
import { z } from "zod";
import { serverDir, sleep, temp } from "../helpers.ts";
import { checkGiven, type Given } from "./suite.ts";
import { callTool, playHTTP, standIn, toolAddress } from "./play.ts";
import { AgentError, CODES, type Agent, type AgentTool, type Variant } from "../../agents/agent.ts";
import { ToolServer } from "../../agents/tool-server.ts";
import { Events, Program, RpcError } from "../../agents/rpc.ts";
import { sse } from "../../agents/sse.ts";
import { childEnv } from "../../agents/env.ts";
import { checkFolder, NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import { failure, steps, timeAt } from "../../agents/words.ts";
import { fakeReply } from "../../agents/fake.ts";
import { makeAgent, modelLine } from "../../agents/index.ts";
import { AgentState } from "../../agents/state.ts";
import { agentSettings, hidePassed, replyLimit } from "../../config.ts";
import { byLine, clip, hide, redact } from "../../log.ts";
import { pasteable } from "../../mac.ts";

// MARK: Halfwild's tools over MCP

test("the tool endpoint: this Mac only, each thread its own token, and only while its turn runs", async () => {
  const server = await new ToolServer().listen();
  const added: string[] = [];
  const add: AgentTool = { name: "todo_add", status: "Adding a to-do", group: "To-dos", description: "Add", shape: { title: z.string() }, run: (a) => { added.push(a.title); return `Added ${a.title}`; } };
  const breaks: AgentTool = { ...add, name: "todo_break", run: () => { throw new Error("secret detail"); } };
  try {
    const at = server.address("messages");
    assert.deepEqual(server.address("messages"), at, "the same token while the session goes on");
    const close = server.open("messages", [add, breaks]);
    assert.equal(await callTool(at, "todo_add", { title: "Milk" }), "Added Milk");
    assert.match(await callTool(at, "todo_add", {}), /title/);
    assert.equal(await callTool(at, "todo_break", { title: "x" }), "That didn't work.");
    close();
    assert.equal(await callTool(at, "todo_add", { title: "Late" }), "No tool called todo_add");
    assert.deepEqual(added, ["Milk"]);

    const ask = (headers: object, method = "POST") => server.handle(method, { host: "127.0.0.1:9", authorization: `Bearer ${at.token}`, ...headers }, '{"id":1,"method":"ping"}').status;
    assert.equal(ask({}), 200);
    assert.equal(ask({ authorization: "Bearer nope" }), 401);
    const [, mark] = at.token.split(".");
    assert.equal(ask({ authorization: `Bearer halfwild_${Buffer.from("t_other").toString("base64url")}.${mark}` }), 401, "one thread's token isn't another's");
    assert.equal(ask({ host: "evil.example" }), 403);
    assert.equal(ask({ origin: "https://evil.example" }), 403);
    assert.equal(ask({}, "GET"), 405);
    const fresh = server.address("messages", true);
    assert.equal(ask({}), 401, "a new session retires the token before it");
    assert.equal(ask({ authorization: `Bearer ${fresh.token}` }), 200);
    assert.deepEqual(toolAddress({ deep: { url: at.url, header: `Bearer ${at.token}` } }), at);
  } finally { server.close(); }
});

// MARK: A program over stdio

function program(lines: object[], more: object = {}) {
  const path = join(temp("halfwild rpc"), "case.jsonl");
  writeFileSync(path, [{ made: "for this test" }, ...lines].map((l) => JSON.stringify(l)).join("\n"));
  const stand = standIn(path);
  const notices: any[] = [];
  const p = new Program({ name: "test", command: stand.command, args: ["serve", "--flag"], cwd: tmpdir(), env: childEnv({ THE_KEY: "k" }),
    onNotice: (method, params) => notices.push([method, params]), ...more });
  return { p, stand, notices };
}

test("a program gets its arguments and only the environment it was given; it can be asked, and can ask", async () => {
  process.env.HALFWILD_SECRET_FOR_TEST = "no";
  const { p, stand, notices } = program([{ on: "one" }, { say: { method: "news", params: { n: 1 } } }, { answer: { ok: 1 } },
    { on: "two" }, { ask: { method: "may I", params: {} } }, { refuse: { code: 7, message: "no" } }]);
  try {
    assert.deepEqual(await p.ask("one", { a: 1 }), { ok: 1 });
    assert.deepEqual(notices, [["news", { n: 1 }]]);
    await assert.rejects(p.ask("two"), (err) => err instanceof RpcError && err.code === 7);
    const [{ args, env }] = stand.starts();
    assert.deepEqual(args, ["serve", "--flag"]);
    assert.equal(env.THE_KEY, "k");
    assert.equal(env.HALFWILD_SECRET_FOR_TEST, undefined);
    const answer = stand.heard().find((m) => m.id === 9001);
    assert.ok(answer.error, "a question nobody answers is refused, so a turn can't hang on it");
  } finally { p.end(); }
});

/** A program that writes these bytes, a chunk at a time, and goes. */
function writes(...chunks: (string | Buffer)[]) {
  const path = join(temp("halfwild rpc"), "writes.mjs");
  writeFileSync(path, `for (const c of ${JSON.stringify(chunks.map((c) => Buffer.from(c).toString("base64")))}) { process.stdout.write(Buffer.from(c, "base64")); await new Promise((r) => setTimeout(r, 30)); }`);
  const heard: any[] = [];
  return new Promise<any[]>((resolve) => new Program({ name: "test", command: process.execPath, args: [path], cwd: tmpdir(), env: {},
    onNotice: (method, params) => heard.push([method, params]), onExit: () => resolve(heard) }));
}

test("a program's words are whole with U+2028 or U+2029 in them, and however its lines are cut into chunks", async () => {
  const said = (method: string, text: string) => JSON.stringify({ method, params: { text } });
  const odd = "three\u2028four\u2029five\u0085six";
  assert.deepEqual(await writes(said("delta", odd) + "\n" + said("completed", `One two ${odd}`) + "\r\n\n"),
    [["delta", { text: odd }], ["completed", { text: `One two ${odd}` }]]);

  // Cut inside a letter, inside a line and between a line and its end, with the last line never ended.
  const bytes = Buffer.from(said("delta", "caf\u00e9 \u{1F331} " + odd) + "\n" + said("completed", "\u{1F331}"));
  const cuts = [bytes.indexOf(0xc3) + 1, bytes.indexOf(0xf0) + 2, bytes.indexOf(0x0a), bytes.indexOf(0x0a) + 1, bytes.lastIndexOf(0xf0) + 3];
  assert.deepEqual(await writes(...cuts.map((end, n) => bytes.subarray(cuts[n - 1] ?? 0, end)), bytes.subarray(cuts.at(-1))),
    [["delta", { text: "caf\u00e9 \u{1F331} " + odd }], ["completed", { text: "\u{1F331}" }]]);
});

test("a program that dies fails what was waiting; one that isn't there says so; one that won't stop is ended", async () => {
  const died = program([{ on: "one" }, { exit: 3 }]);
  await assert.rejects(died.p.ask("one"), (err) => err instanceof AgentError && err.code === "unknown" && /exit 3/.test(err.message));
  assert.equal(died.p.running, false);
  await assert.rejects(died.p.ask("again"), AgentError);

  const none = new Program({ name: "none", command: "/no/such/program", args: [], cwd: tmpdir(), env: {}, onNotice: () => {} });
  await assert.rejects(none.ask("hello"), { code: "not_installed" });

  const stuck = program([{ on: "one" }]);
  const asked = stuck.p.ask("one");
  asked.catch(() => {});
  await sleep(200);
  await stuck.p.endUnless(asked, 50);
  await assert.rejects(asked, AgentError);
  assert.equal(stuck.p.running, false);
  const late = program([{ on: "one" }]);
  await assert.rejects(late.p.ask("one", {}, 100), /didn't answer one in 100 ms/);
  late.p.end();
});

test("something it says that Halfwild can't take ends that program, not the server", async () => {
  let why: any;
  const odd = program([{ on: "one" }, { say: { method: "odd" } }], {
    onNotice: (_m: string, p: any) => p.item.id,
    onExit: (err: AgentError) => { why = err; throw new Error("and this breaks too"); },
  });
  await assert.rejects(odd.p.ask("one"), { code: "unknown" });
  assert.equal(odd.p.running, false);
  assert.equal(why.code, "unknown");
});

test("events are read in order, whenever they come, and an error comes after what was said", async () => {
  const events = new Events<number>();
  events.add(1);
  setTimeout(() => { events.add(2); events.end(new Error("over")); events.add(3); }, 10);
  const seen: number[] = [];
  await assert.rejects(async () => { for await (const n of events) seen.push(n); }, /over/);
  assert.deepEqual(seen, [1, 2]);
});

// MARK: A model's API

test("SSE survives any cut: inside a line break, inside a letter, and with no blank line at the end", async () => {
  const bytes = Buffer.from('event: a\r\ndata: {"t":"caf\u00e9"}\r\n\r\n: still here\r\n\r\ndata: {"a":\r\ndata: 1}\n\ndata: [DONE]\n\ndata: {"last":true}');
  for (let size = 1; size <= bytes.length; size++) {
    const chunks = (async function* () { for (let i = 0; i < bytes.length; i += size) yield new Uint8Array(bytes.subarray(i, i + size)); })();
    const seen: any[] = [];
    for await (const e of sse(chunks)) seen.push(e);
    assert.deepEqual(seen, [{ t: "caf\u00e9" }, { a: 1 }, { last: true }], `cut every ${size}`);
  }
});

test("the HTTP stand-in plays a fixture: words as events, an error with its status, and a dropped line", async () => {
  const path = join(temp("halfwild http"), "case.jsonl");
  writeFileSync(path, [{ made: "for this test" }, { on: "POST /v1/x" }, { say: { type: "d", t: "Hi" } }, { wait: 5 }, { say: { type: "d", t: " Sam" } },
    { on: "POST /v1/x" }, { answer: { status: 429, body: { error: "slow down" } } }, { on: "POST /v1/x" }, { say: { type: "d", t: "Hi" } }, { exit: 1 }].map((l) => JSON.stringify(l)).join("\n"));
  const api = await playHTTP(path);
  try {
    const post = () => fetch(`${api.base}/v1/x`, { method: "POST", body: "{}" });
    const words: string[] = [];
    for await (const e of sse((await post()).body!)) words.push(e.t);
    assert.deepEqual(words, ["Hi", " Sam"]);
    assert.equal((await post()).status, 429);
    await assert.rejects(async () => { for await (const _ of sse((await post()).body!)) { /* until it drops */ } });
    assert.equal(api.calls.length, 3);
  } finally { api.close(); }
});

// MARK: Where it may run, and what it's given

test("folders an agent may not run in: home, what holds it, and anything around or inside Halfwild, links followed", () => {
  const person = temp("halfwild person");
  const garden = join(person, "garden");
  mkdirSync(garden);
  assert.deepEqual(checkFolder(garden, person), { ok: true, folder: realpathSync.native(garden) });
  symlinkSync(garden, join(person, "short-cut"));
  assert.deepEqual(checkFolder(join(person, "short-cut"), person), { ok: true, folder: realpathSync.native(garden) }, "where the link leads, so it can't change later");
  symlinkSync(person, join(garden, "way-home"));
  symlinkSync(serverDir, join(garden, "way-in"));
  for (const path of [person, dirname(person), parse(person).root, serverDir, join(serverDir, "agents"), dirname(serverDir), dirname(dirname(serverDir)),
    process.env.HALFWILD_HOME!, join(garden, "way-home"), join(garden, "way-in"), join(garden, "nothing-here"), join(serverDir, "server.ts")]) {
    const answer = checkFolder(path, person);
    assert.equal(answer.ok ? "ok" : answer.code, "no_folder", path);
  }
  assert.equal(checkFolder(homedir()).ok, false);
});

test("the Mac's second path to the same folders is refused too", { skip: !existsSync("/System/Volumes/Data") && "only on a Mac" }, () => {
  const data = "/System/Volumes/Data";
  for (const path of [data, dirname(data), data + homedir(), data + dirname(homedir()), data + realpathSync.native(serverDir), data + realpathSync.native(process.env.HALFWILD_HOME!)]) {
    const answer = checkFolder(path);
    assert.equal(answer.ok ? "ok" : answer.code, "no_folder", path);
  }
  assert.ok(halfwildFolders().includes(data + realpathSync.native(serverDir)), "and an agent is told to keep out by both");
});

test("an agent whose folder isn't allowed fails its check and never runs", async () => {
  const agent = makeAgent({ id: "codex", folder: serverDir });
  const answer: any = await agent.check(AbortSignal.timeout(100));
  assert.deepEqual([answer.ok, answer.code], [false, "no_folder"]);
  await assert.rejects(async () => { for await (const _ of agent.run({} as any)) { /* nothing comes */ } }, { code: "no_folder" });
  assert.deepEqual([agent.label, agent.access, agent.folder], ["Codex", "look", serverDir]);
});

test("the suite's folder rules catch an agent that forgets one", () => {
  const rules = JSON.stringify([...NEVER_READ, ...halfwildFolders()]);
  const given = (rest: string, more: Partial<Given> = {}): Given => ({ where: "/garden", env: { CLEAN: "1", KEY: "the-key" }, rest: rules + rest, ...more });
  const bench = { onlyFull: ['"write"'], key: "the-key", keepsKey: ["CLEAN"] };
  const look = given('"read"'), full = given('"read" "write"');
  checkGiven(look, full, bench);
  const wrong: [string, Given, Given][] = [
    ["a rule left out", { ...look, rest: look.rest.replace(NEVER_READ[0], "") }, full],
    ["Halfwild's folder left out of full", look, { ...full, rest: '"write"' + NEVER_READ.join() }],
    ["look can write", full, full],
    ["full can't", look, look],
    ["the key in its arguments", given("the-key"), full],
    ["commands get the key", given("", { env: { KEY: "the-key" } }), full],
  ];
  for (const [what, l, f] of wrong) assert.throws(() => checkGiven(l, f, bench), assert.AssertionError, what);
});

test("a program's environment is a short list, its one key, and names the person allowed", () => {
  const from = { HOME: "/h", PATH: "/p", ANTHROPIC_API_KEY: "a", OPENAI_API_KEY: "o", LINEAR_API_KEY: "l", NODE_OPTIONS: "--inspect" };
  assert.deepEqual(childEnv({ OPENAI_API_KEY: "mine" }, ["LINEAR_API_KEY", "NOT_SET"], from), { HOME: "/h", PATH: "/p", LINEAR_API_KEY: "l", OPENAI_API_KEY: "mine" });
});

// MARK: Which agent

test("config.json from before agents still says who answers, and HALFWILD_MODEL still wins", () => {
  assert.deepEqual(agentSettings({ model: "fake" }, {}), { id: "fake" });
  assert.deepEqual(agentSettings({ model: "claude-sonnet-5-5" }, {}), { id: "claude", auth: "key", model: "claude-sonnet-5-5" });
  assert.deepEqual(agentSettings({ model: "claude-sonnet-5-5" }, { HALFWILD_MODEL: "fake" }), { id: "fake" });
  assert.deepEqual(agentSettings({ model: "fake" }, { HALFWILD_MODEL: "claude-opus-5-5" }), { id: "claude", auth: "key", model: "claude-opus-5-5" });
  assert.equal(agentSettings({ agent: { id: "codex", access: "everything" as any } }, {}).access, "look", "a level Halfwild doesn't know is the careful one");
  assert.equal(modelLine(makeAgent({ id: "claude", model: "claude-sonnet-5-5" })), "Model: claude-sonnet-5-5 (each reply bills your Anthropic key)");
  assert.throws(() => makeAgent({ id: "gemini" as any }), /doesn't know: "gemini"/);
});

test("a daily limit in quotes counts, and one that can't be read is 200 and known to be wrong", () => {
  const read = (given: unknown) => { const { limit, wrong } = replyLimit(given); return [limit, wrong]; };
  for (const [given, limit] of [[undefined, 200], [0, 0], [5, 5], ["5", 5], [" 50 ", 50]]) assert.deepEqual(read(given), [limit, false]);
  for (const given of [-1, 1.5, "five", "", "-1", null, true, [5]]) assert.deepEqual(read(given), [200, true], JSON.stringify(given));
});

test("the ones that aren't built yet say so to the free check", async () => {
  for (const id of ["antigravity"] as const) {
    const answer: any = await makeAgent({ id }).check(AbortSignal.timeout(100));
    assert.deepEqual([answer.ok, answer.variant], [false, "not_built"]);
    assert.match(answer.detail, /not built yet/);
  }
});

test("the check gives up in time, is asked once at a time, and a crash in it is only a problem", async () => {
  let asked = 0;
  const agent = { ...makeAgent({ id: "fake" }), check: () => { asked++; return new Promise(() => {}); } } as unknown as Agent;
  const state = new AgentState(agent, "Halfwild", { name: "Mac", command: "~/halfwild/halfwild" }, 50);
  assert.deepEqual([state.health().state, state.health().problem], ["checking", null]);
  const [a, b] = await Promise.all([state.check(), state.check()]);
  assert.equal(asked, 1);
  assert.deepEqual([a?.code, b?.code, state.health().state], ["unknown", "unknown", "problem"]);
  const broken = new AgentState({ ...agent, check: async () => { throw new Error("oops"); } }, "Halfwild", { name: "Mac", command: "x" }, 50);
  assert.equal((await broken.check())?.code, "unknown");
});

// MARK: Words

test("every error sentence is the one CONTRACT.md promises, word for word, with the same Retry", () => {
  const contract = readFileSync(join(serverDir, "..", "CONTRACT.md"), "utf8");
  const rows = [...contract.matchAll(/^\| `(\w+)`(?:, ([^|]+?))? \| ([^|]+?) \| `(true|false)` \|$/gm)].map(([, code, which, message, retry]) => ({ code, which, message, retry: retry === "true" }));
  assert.ok(rows.length >= CODES.length, `found ${rows.length} rows`);
  assert.deepEqual([...new Set(rows.map((r) => r.code))].sort(), [...CODES].sort());
  const mac = { name: "Mac", command: "~/halfwild/halfwild" };
  const openai = { label: "Codex", model: "gpt-x", folder: "/Users/sam/garden", who: { provider: "OpenAI", creditAt: "platform.openai.com" } };
  const plan = { label: "Claude", model: "sonnet", who: { provider: "Anthropic", signIn: "claude auth login" } };
  const chatgpt = { label: "Codex", model: "gpt-x", who: { provider: "OpenAI", signIn: "codex login", plan: "ChatGPT" } };
  const agents: Record<string, [Pick<Agent, "label" | "model" | "who" | "folder">, Variant?]> = {
    "no key yet": [openai, "no_key"],
    "too old": [openai, "old"],
    "signed out": [{ ...openai, label: "Antigravity", who: { provider: "Google", signIn: "agy login" } }, "signed_out"],
    "a local model": [{ ...openai, who: { provider: "Ollama", local: true } }],
    "another account": [{ ...openai, label: "Claude" }, "account"],
    "its sign-in ran out": [plan, "expired"],
    "not a plan": [plan, "billed"],
    "a settings file that can't be read": [plan, "unreadable"],
    "no answer from its program": [plan, "no_answer"],
    "one the plan doesn't have": [{ ...plan, model: "opus" }, "plan"],
    "an Enterprise plan": [plan, "enterprise"],
    "a ChatGPT plan from work or school": [chatgpt, "enterprise"],
    "a ChatGPT plan's limit": [chatgpt, "plan"],
    "one a ChatGPT plan doesn't have": [chatgpt, "plan"],
    "an account on hold": [plan, "on_hold"],
    "an organization that turned it off": [plan, "org_off"],
    "a plan's limit": [plan, "plan"],
    "a plan's limit with no time given": [plan, "plan"],
    "from a plan": [plan, "plan"],
  };
  const today = new Date();
  today.setHours(15, 45);
  for (const { code, which, message, retry } of rows) {
    const [agent, variant] = which ? agents[which] : [openai, undefined];
    assert.deepEqual(failure(code as any, { agent, name: "Halfwild", mac, limit: 200, ...(/^a (ChatGPT )?plan's limit$/.test(which ?? "") ? { back: today } : {}) }, variant), { code, message, retryable: retry }, `${code} ${which ?? ""}`);
  }
});

test("when a limit comes back is said by this Mac's clock, with the day once it isn't today", () => {
  const now = new Date(2026, 11, 22, 9, 0);
  const at = (...when: [number, number, number, number, number]) => timeAt(new Date(...when), now);
  assert.deepEqual([at(2026, 11, 22, 15, 45), at(2026, 11, 23, 0, 0), at(2026, 11, 27, 9, 5), at(2027, 0, 4, 9, 0)],
    ["at 3:45 PM", "Wednesday at 12:00 AM", "Sunday at 9:05 AM", "January 4 at 9:00 AM"]);
});

test("a name from someone's folder is made safe for a status line", () => {
  assert.equal(steps.skill("invoices").words, "Using the invoices skill");
  assert.equal(steps.server("linear").words, "Using Linear");
  assert.equal(steps.server("x\n\u0007" + "y".repeat(90)).words.length, "Using ".length + 40);
  assert.equal(steps.skill("x".repeat(39) + "\u{1f331} and more").words, `Using the ${"x".repeat(39)}\u{1f331} skill`);
});

test("practice says long words back, cut between characters", () => {
  const seed = "\u{1f331}", message = (text: string) => ({ text, images: [], files: [] });
  assert.ok(fakeReply(message("x".repeat(299) + seed + " and more")).includes(`"${"x".repeat(299)}${seed}..."`));
  assert.ok(fakeReply(message("x".repeat(299) + seed)).includes(`"${"x".repeat(299)}${seed}"`));
  assert.ok(fakeReply(message("what came earlier?"), [{ role: "person", text: "x".repeat(59) + seed + " and more" }]).includes(`you, "${"x".repeat(59)}${seed}"`));
});

test("the path to ./halfwild can be pasted whole", () => {
  assert.equal(pasteable("/Users/sam/halfwild/halfwild", "/Users/sam"), "~/halfwild/halfwild");
  assert.equal(pasteable("/Users/sam/My Projects/halfwild (1)/halfwild", "/Users/sam"), "~/My\\ Projects/halfwild\\ \\(1\\)/halfwild");
  assert.equal(pasteable("/Volumes/Work/halfwild/halfwild", "/Users/sam"), "/Volumes/Work/halfwild/halfwild");
});

// MARK: The log

test("the log takes out keys it knows, and anything shaped like one", () => {
  hide("correct-horse-battery");
  const line = redact("key correct-horse-battery sk-ant-api03-abcdefghijklmnop1234 sk-proj-abcdefghijklmnop1234 AIzaSyA1234567890abcdefghijklmnopq " +
    `Authorization: Bearer abc.def code=${"9f".repeat(16)} ${"0a".repeat(32)} halfwild://pair?host=x&token=${"b".repeat(48)}`);
  assert.equal(line, "key [hidden] [hidden] [hidden] [hidden] Authorization: Bearer [hidden] code=[hidden] [hidden] halfwild://pair?host=x&token=[hidden]");
  const plain = "GET /app/v1/threads/t_3f9a21c0/messages m_1a04 model claude-sonnet-5-5 in 2100 ms";
  assert.equal(redact(plain), plain);
});

test("the log knows keys in headers and JSON, GitHub's and Slack's, and a key cut in half by a long line", () => {
  const line = redact(`x-goog-api-key: abc-123 {"api_key":"abc","ok":true} {\\"apiKey\\": \\"abc\\"} OPENAI_API_KEY=abc client_secret: 'abc' ghp_${"a1".repeat(18)} github_pat_${"b2".repeat(20)} xoxb-1234567890-abcdef`);
  assert.equal(line, `x-goog-api-key: [hidden] {"api_key":"[hidden]","ok":true} {\\"apiKey\\": \\"[hidden]\\"} OPENAI_API_KEY=[hidden] client_secret: '[hidden]' [hidden] [hidden] [hidden]`);
  hide("straddles-the-cut-0123456789");
  assert.equal(clip("x".repeat(490) + "straddles-the-cut-0123456789 and more", 500), "x".repeat(490) + "[hidden] a");
});

test("the log knows Google's sign-in, Linear's and Amazon's keys by their shape, and leaves dates and paths alone", () => {
  // Put together here, so nothing that scans this repo takes them for real ones.
  for (const key of [`GOCSPX-${"aB3".repeat(9)}`, `4/0${"Ab_9".repeat(10)}`, `1//0${"Ab-9".repeat(10)}`, `lin_api_${"aB3".repeat(12)}`, `AKIA${"A1B2".repeat(4)}`]) {
    assert.equal(redact(`saw ${key}, then went on`), "saw [hidden], then went on", key);
  }
  const plain = "4/01/2026 https://a.example/1//0 docs/4/0-the-first-chapter-of-the-garden.md AKIAN lin_api";
  assert.equal(redact(plain), plain);
});

test("what a program writes in pieces is read a line at a time", () => {
  const heard: string[] = [];
  const lines = byLine((l) => heard.push(l));
  for (const piece of ["the key is stradd", "les-the", "-cut\n\nnext", "\nlast"]) lines.add(piece);
  assert.deepEqual(heard, ["the key is straddles-the-cut", "next"]);
  lines.end();
  assert.deepEqual(heard.at(-1), "last");
});

test("the value of every name the person passes along stays out of the log, whatever it's called", () => {
  process.env.LINEAR_ACCESS = "plain-looking-value";
  try {
    hidePassed({ agent: { id: "codex", passEnv: ["LINEAR_ACCESS"] } });
    assert.equal(redact("got plain-looking-value"), "got [hidden]");
  } finally { delete process.env.LINEAR_ACCESS; }
});

test("nothing in the running server writes to the log any other way", () => {
  const scripts = ["setup.ts", "doctor.ts", "pair.ts", "push.ts", "log.ts"]; // these print to a person's Terminal
  const files = ["", "agents", "agents/claude"].flatMap((d) => readdirSync(join(serverDir, d)).filter((f) => f.endsWith(".ts")).map((f) => join(d, f)));
  assert.ok(files.length > 20);
  for (const f of files) if (!scripts.includes(f)) assert.doesNotMatch(readFileSync(join(serverDir, f), "utf8"), /console\.(log|error|warn|info|debug)|process\.std(out|err)\.write/, f);
});
