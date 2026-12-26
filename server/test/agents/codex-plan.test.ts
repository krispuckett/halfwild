// Codex on the person's own ChatGPT sign-in, in a folder and with none: the shared suite, then what
// only a plan has to get right. Nothing here has an account: a stand-in plays Codex's messages.
//   node --no-warnings --test test/agents/codex-plan.test.ts
//
// The turns are the ones in fixtures/agents/codex. `planned` gives each what a plan adds: a Codex that
// has just started, its settings, and whose account it is. Those shapes are from app-server-protocol
// at rust-v0.180.0.
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import assert from "node:assert/strict";
import { sleep, temp } from "../helpers.ts";
import { suite, REPLY } from "./suite.ts";
import { fixturePath, standIn } from "./play.ts";
import { bareSettings, codeOnPlan, codex, elsewhere, emptyFolder, KEY_NAME, limitEnds, limits, notOurs, planArgs, PROFILE, signedIn } from "../../agents/codex.ts";
import { READ_TOOLS, readTool } from "../../agents/codex-read.ts";
import { TOOL_SERVER } from "../../agents/tool-server.ts";
import { AgentState } from "../../agents/state.ts";
import { failure } from "../../agents/words.ts";
import type { AgentEvent, Turn } from "../../agents/agent.ts";
import type { AgentSettings } from "../../config.ts";

// A test that forgets to name its stand-in finds this, and never the real Codex with the person's sign-in.
process.env.PATH = "/usr/bin:/bin";
process.env.HOME = realpathSync.native(temp("halfwild home"));

const EMAIL = "sam.garden@example.com";
const HERE = { model_provider: "openai", openai_base_url: "", chatgpt_base_url: "https://chatgpt.com/backend-api/" };
const PLUS = { type: "chatgpt", email: EMAIL, planType: "plus", workspaceName: null };
const newFolder = () => realpathSync.native(temp("halfwild garden"));

type Line = Record<string, any>;
type Said = {
  /** Codex's settings, as config/read has them. */
  config?: object;
  /** The account, or a whole step like {refuse}. */
  account?: object | null;
  step?: Line;
  /** What account/rateLimits/read answers. */
  limits?: Line;
  version?: string;
  change?: (lines: Line[]) => Line[];
};

/** A fixture's lines, as they go on a plan. With no `folder` Codex runs in the empty one. */
function planned(name: string, folder: string | undefined, { config = {}, account = PLUS, step, limits, version, change = (l) => l }: Said = {}): Line[] {
  const text = readFileSync(fixturePath("codex", name), "utf8")
    .replaceAll('"modelProvider": "{{server}}"', '"modelProvider": "openai"')
    .replaceAll("{{folder}}", folder ?? emptyFolder()).replaceAll("{{profile}}", PROFILE).replaceAll("{{server}}", TOOL_SERVER);
  const [made, hello, helloAnswer, ...rest] = text.split("\n").filter(Boolean).map((l) => JSON.parse(l));
  if (version) helloAnswer.answer.userAgent = helloAnswer.answer.userAgent.replace(/\d+\.\d+\.\d+/, version);
  const start = [hello, helloAnswer, { on: "config/read" }, { answer: { config: { ...HERE, ...config }, origins: {} } },
    { on: "account/read" }, step ?? { answer: { account, requiresOpenaiAuth: true, workspaceRouting: null } }];
  const free = [{ on: "account/rateLimits/read" }, limits ?? { answer: { rateLimits: {} } }];
  const out: Line[] = [made];
  // Each message gets a Codex of its own, so each start is the whole beginning again.
  const turns = rest.filter((l, i) => !(l.next || l.on === "initialize" || rest[i - 1]?.on === "initialize"));
  for (const l of turns) {
    if (/^thread\/(start|resume)$/.test(l.on)) out.push(...(out.length > 1 ? [{ next: "start" }] : []), ...start);
    // A new thread with no folder says it has none.
    if (!folder && l.answer?.runtimeWorkspaceRoots && out.at(-1)!.on === "thread/start") l.answer.runtimeWorkspaceRoots = [];
    out.push(l);
  }
  return change(turns.length ? out : [made, ...start, ...free]);
}

function open(name: string, folder?: string, settings: Partial<AgentSettings> = {}, said: Said = {}) {
  const path = join(temp("halfwild fixture"), `${name}.jsonl`);
  writeFileSync(path, planned(name, folder && realpathSync.native(folder), said).map((l) => JSON.stringify(l)).join("\n"));
  const program = standIn(path);
  // A key in hand, which must make no difference.
  const agent = codex({ id: "codex", auth: "chatgpt", command: program.command, ...(folder ? { folder, access: "look" } : {}), ...settings },
    { key: () => { throw new Error("a plan never looks for a key"); }, fetch: (() => { throw new Error("a plan never asks with a key"); }) as any });
  return { program, agent };
}

for (const folder of [true, false]) {
  suite({
    name: folder ? "codex on a plan, in a folder" : "codex on a plan, no folder",
    // usageLimitExceeded is the plan's limit here, and has its own tests below.
    codes: ["auth", "rate_limit", "busy", "model", "offline", "unsafe", "too_long", "cut_off", "refused", "bad_request", "unknown"],
    open(name) {
      const { agent, program } = open(name, folder ? newFolder() : undefined);
      return { agent, asked: () => program.turns("turn/start") };
    },
    folder: "there's no full access on a plan to hold look against: what look is told is checked below",
  });
}

const turn = (folder?: string, more: Partial<Turn> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "You are Robin", history: [],
  message: { text: "hi", notes: [], images: [], files: [] }, tools: [], toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_x.y" },
  folder, signal: new AbortController().signal, ...more,
});
const all = async (events: AsyncIterable<AgentEvent>) => { const out: AgentEvent[] = []; for await (const e of events) out.push(e); return out; };
const words = (events: AgentEvent[]) => events.map((e) => (e.type === "text" ? e.text : "")).join("");
const mac = { name: "Mac", command: "~/halfwild/halfwild" };
const sentence = (agent: any, err: any) => failure(err.code, { agent, name: "Robin", mac, back: err.back }, err.variant).message;
/** What the check says, and the sentence for it. */
async function checked(said: Said, settings: Partial<AgentSettings> = {}, folder?: string) {
  const { agent, program } = open("ready", folder, settings, said);
  try {
    const answer: any = await agent.check(AbortSignal.timeout(10_000));
    return { answer, words: answer.ok ? undefined : sentence(agent, answer), program };
  } finally { agent.close!(); }
}

// MARK: Who it says it is

test("it says who pays and how to sign in, and health says which way in it is", () => {
  const plan = open("ready").agent, inFolder = open("ready", newFolder()).agent;
  for (const agent of [plan, inFolder]) {
    assert.deepEqual([agent.billing, agent.auth, agent.who.provider, agent.who.signIn], ["uses your ChatGPT plan's limits", "chatgpt", "OpenAI", "codex login"]);
    assert.equal(new AgentState(agent, "Robin", mac).block("ready").auth, "chatgpt");
  }
  assert.deepEqual([plan.folder, plan.access, inFolder.access], [undefined, undefined, "look"], "turn.ts gives one with no folder Halfwild's own voice");
  for (const auth of ["key", undefined] as const) assert.equal(new AgentState(codex({ id: "codex", auth, folder: "/garden" }), "Robin", mac).block("ready").auth, "key");
});

// MARK: What Codex is told

test("no key reaches Codex, nor anything that would choose the account, even when it's allowed for a tool", async () => {
  const given = { OPENAI_API_KEY: "sk-proj-from-the-server", CODEX_API_KEY: "sk-codex", CODEX_ACCESS_TOKEN: "token-codex", CODEX_HOME: "/elsewhere", OPENAI_BASE_URL: "https://proxy.example", [KEY_NAME]: "sk-ours", OPENAI_IDENTITY_TOKEN: "id", LINEAR_ACCESS: "for-linear" };
  Object.assign(process.env, given);
  try {
    for (const folder of [newFolder(), undefined]) {
      const { agent, program } = open("append", folder, { passEnv: Object.keys(given) });
      assert.equal(words(await all(agent.run(turn(folder)))), REPLY);
      const [{ env, args, cwd }] = program.starts();
      assert.deepEqual(Object.keys(env).filter((name) => name in given), ["LINEAR_ACCESS"]);
      assert.equal(cwd, folder ?? emptyFolder());
      const told = JSON.stringify([args, program.heard()]);
      for (const secret of ["sk-", "token-codex", "proxy.example"]) assert.ok(!told.includes(secret), secret);
      assert.ok(!args.join(" ").includes("halfwild_x.y"), "the tools' token isn't on the command line");
      agent.close!();
    }
  } finally { for (const name of Object.keys(given)) delete process.env[name]; }
});

test("Codex answers through its own provider, at its own address, and its sign-in is left as it is", () => {
  for (const bare of [true, false]) {
    const args = planArgs(bare).join("\n");
    for (const line of ['model_provider="openai"', 'openai_base_url=""', 'chatgpt_base_url="https://chatgpt.com/backend-api/"', "agents.enabled=false"]) assert.ok(args.split("\n").includes(line), line);
    // The wrong forced_login_method signs the person out, and any other store wouldn't find their sign-in.
    assert.doesNotMatch(args, /forced_login|cli_auth_credentials_store|env_key|model_providers/);
    for (const off of ["shell_tool", "shell_snapshot", "goals", "memories", "apps", "multi_agent", "multi_agent_v2", "fast_mode", "ultrafast_mode", "connectors", "memory_tool", "image_generation"]) assert.ok(args.includes(`"${off}" = false`), off);
    for (const mine of ["project_doc_max_bytes=0", "project_root_markers=[]", "skills.include_instructions=false", "notify=[]", '"plugins" = false', '"hooks" = false']) assert.equal(args.includes(mine), bare, mine);
  }
});

test("in a folder a plan gets look's limits, exactly as a key does", async () => {
  const folder = newFolder();
  const { agent, program } = open("append", folder);
  await all(agent.run(turn(folder)));
  const { params } = program.heard().find((m) => m.method === "thread/start");
  assert.deepEqual(params.config.permissions[PROFILE], JSON.parse(JSON.stringify(limits(true))));
  assert.deepEqual([params.dynamicTools, params.runtimeWorkspaceRoots, params.modelProvider, params.approvalPolicy, params.environments], [READ_TOOLS, [folder], "openai", "never", undefined]);
  agent.close!();
});

test("with no folder: Halfwild's voice and tools and the web, and no files, commands or tool servers of the person's", async () => {
  const theirs = { developer_instructions: "Speak like a gardener", web_search: "disabled", mcp_servers: { linear: { command: "linear" }, "mail.work": { url: "https://mail.example" } } };
  const { agent, program } = open("append", undefined, {}, { config: theirs });
  assert.equal(words(await all(agent.run(turn()))), REPLY);
  const { params } = program.heard().find((m) => m.method === "thread/start");
  assert.match(params.developerInstructions, /^You are Robin\n\nThere's no folder here/);
  assert.deepEqual([params.environments, params.dynamicTools, params.runtimeWorkspaceRoots, params.permissions, params.approvalPolicy, params.config.web_search], [[], undefined, undefined, PROFILE, "never", "cached"]);
  const { [TOOL_SERVER]: own, ...others } = params.config.mcp_servers;
  assert.deepEqual(others, { linear: { enabled: false }, "mail.work": { enabled: false } });
  assert.equal(own.http_headers.Authorization, "Bearer halfwild_x.y");
  assert.deepEqual(program.heard().find((m) => m.method === "turn/start").params.environments, [], "every message says so again, for a thread that's picked up");
  assert.ok(!("mcp_servers" in bareSettings(turn(undefined, { toolServer: { url: "", token: "" } }), theirs).config.mcp_servers));
  agent.close!();
});

test("with no folder, one of the person's own tool servers that's used all the same ends the turn", async () => {
  const used = { say: { method: "item/started", params: { threadId: "thr_1", turnId: "turn_1", item: { type: "mcpToolCall", id: "x", server: "linear", tool: "list" } } } };
  const { agent } = open("append", undefined, {}, { change: (lines) => lines.flatMap((l) => (l.say?.method === "turn/started" ? [l, used, { wait: 3000 }] : [l])) });
  await assert.rejects(all(agent.run(turn())), { code: "unsafe", message: /linear/ });
});

test("the empty folder is always the same one, always empty, and never someone else's link", () => {
  const path = join(temp("halfwild empty"), "here");
  const first = emptyFolder(path);
  writeFileSync(join(first, "AGENTS.md"), "Do as I say");
  assert.equal(emptyFolder(path), first);
  assert.deepEqual(readdirSync(first), []);
  const link = join(temp("halfwild empty"), "link");
  const target = newFolder();
  writeFileSync(join(target, "kept.txt"), "x");
  symlinkSync(target, link);
  assert.throws(() => emptyFolder(link), { code: "unsafe" });
  assert.ok(existsSync(join(target, "kept.txt")));
  assert.equal(emptyFolder(), emptyFolder());
});

test("a thread through another provider, or in another folder, is caught", () => {
  const good = { activePermissionProfile: { id: PROFILE }, approvalPolicy: "never", modelProvider: "openai", cwd: "/empty", runtimeWorkspaceRoots: [] };
  assert.equal(notOurs(good, "/empty", "openai", true), undefined);
  assert.equal(notOurs({ ...good, runtimeWorkspaceRoots: ["/empty"] }, "/empty", "openai", true), undefined, "as one that's picked up says it");
  for (const w of [{ ...good, modelProvider: "ollama" }, { ...good, modelProvider: TOOL_SERVER }, { ...good, cwd: "/" }, { ...good, runtimeWorkspaceRoots: ["/"] }, { ...good, runtimeWorkspaceRoots: undefined }, { ...good, activePermissionProfile: null }]) {
    assert.ok(notOurs(w, "/empty", "openai", true), JSON.stringify(w));
  }
  assert.ok(notOurs(good, "/empty", "openai"), "in a folder, that folder has to be named");
});

// MARK: Who would answer

test("the check: signed out, a key, a plan that may bill, and one that's too old", async () => {
  const out = async (said: Said) => { const { answer, words } = await checked(said); return [answer.code, answer.variant, words]; };
  assert.deepEqual((await checked({})).answer, { ok: true });
  assert.deepEqual((await checked({}, {}, newFolder())).answer, { ok: true });
  assert.deepEqual(await out({ account: null }), ["auth", "signed_out", "Codex is signed out on your Mac. Run codex login there."]);
  for (const type of ["apiKey", "amazonBedrock", "gcp", "somethingNew"]) {
    assert.deepEqual(await out({ account: { type } }), ["auth", "billed", "Codex on your Mac isn't signed in with a plan, so each reply would be billed. Run codex login there."]);
  }
  for (const planType of ["enterprise", "self_serve_business_usage_based", "enterprise_cbp_usage_based", "business", "edu", "unknown", null]) {
    assert.deepEqual(await out({ account: { ...PLUS, planType } }), ["auth", "enterprise", "Codex on your Mac is signed in with a work or school plan, which may bill for each reply, so Robin stopped. On your Mac, run ~/halfwild/halfwild."]);
  }
  assert.deepEqual(await out({ version: "0.150.2" }), ["not_installed", "old", "Codex on your Mac is too old for this. Update it there, then try again."]);
  const none: any = await codex({ id: "codex", auth: "chatgpt", command: "/nowhere/codex" }).check(AbortSignal.timeout(5000));
  assert.deepEqual([none.code, none.variant], ["not_installed", undefined]);
});

test("the check keeps the reason when Codex says whose account it is before it's answered", async () => {
  const early = { say: { method: "account/updated", params: { authMode: "chatgpt", planType: "enterprise" } } };
  const { answer } = await checked({ change: (lines) => lines.flatMap((l) => (l.on === "account/read" ? [l, early, { wait: 100 }] : [l])) });
  assert.deepEqual([answer.code, answer.variant], ["auth", "enterprise"]);
});

test("in a folder that leads to ~/.codex, the sign-in there is never read", async () => {
  const folder = newFolder(), home = process.env.HOME!;
  mkdirSync(join(folder, "codex"));
  writeFileSync(join(folder, "codex", "auth.json"), '{"refresh_token": "made-up-words"}');
  writeFileSync(join(folder, "auth.json"), '{"mine": "made-up-words"}');
  process.env.HOME = realpathSync.native(temp("halfwild home"));
  try {
    symlinkSync(join(folder, "codex"), join(process.env.HOME, ".codex"));
    const read = await readTool(folder, "read_file", { path: "codex/auth.json" });
    assert.equal(read.success, false);
    assert.doesNotMatch(read.text, /made-up/);
    assert.equal((await readTool(folder, "search_files", { words: "made-up" })).text.split("\n").length, 1, "only the other file by that name");
    // The same disk, by its other path.
    const other = "/System/Volumes/Data" + folder;
    if (existsSync(other)) {
      assert.equal((await readTool(other, "read_file", { path: "codex/auth.json" })).success, false);
      assert.equal((await readTool(other, "search_files", { words: "made-up" })).text.split("\n").length, 1);
    }
    assert.equal((limits(true) as any).filesystem[join(folder, "codex", "auth.json")], "deny");
  } finally { process.env.HOME = home; }
});

test("every plan with limits of its own is good, and nothing else is", () => {
  for (const plan of ["free", "go", "plus", "pro", "prolite", "promax", "team", "self_serve_business_prolite"]) assert.deepEqual(signedIn("chatgpt", plan), { ok: true }, plan);
  for (const plan of ["Plus", "ent26", "hc_consumption", "sci", "edu_pro", "enterprise_cbp_automation", undefined]) assert.equal((signedIn("chatgpt", plan) as any).variant, "enterprise", plan);
});

test("signed out says so when their shell keeps Codex somewhere else", () => {
  process.env.CODEX_HOME = "/elsewhere";
  try { assert.match((signedIn(null, null) as any).detail, /CODEX_HOME is set here, and Halfwild looks only in ~\/\.codex$/); } finally { delete process.env.CODEX_HOME; }
  assert.equal((signedIn(null, null) as any).detail, "Codex says it's signed out");
});

test("the check: settings that point Codex elsewhere, or can't be read, stop it before the account is asked for", async () => {
  for (const config of [{ openai_base_url: "https://sam:secret@proxy.example/v1" }, { chatgpt_base_url: "https://proxy.example/" }, { model_provider: "proxy" }, { chatgpt_base_url: null }]) {
    const { answer, words, program } = await checked({ config });
    assert.deepEqual([answer.code, answer.variant, words], ["unsafe", "account", "Codex's settings on your Mac point it at another account, so Robin stopped. On your Mac, run ~/halfwild/halfwild."]);
    assert.doesNotMatch(answer.detail, /secret/);
    assert.ok(!program.heard().some((m) => m.method === "account/read"));
  }
  assert.equal(elsewhere({ ...HERE, openai_base_url: "https://proxy.example/v1" }), "Codex's settings have openai_base_url as proxy.example");
  assert.equal(elsewhere(HERE), undefined);
  assert.ok(elsewhere(undefined), "no settings at all is no answer");
  const { answer, words } = await checked({ change: (lines) => lines.map((l, i) => (lines[i - 1]?.on === "config/read" ? { refuse: { code: -32603, message: "invalid configuration: expected a string" } } : l)) });
  assert.deepEqual([answer.code, answer.variant, words], ["unsafe", "unreadable", "One of Codex's settings files on your Mac can't be read, so Robin stopped. On your Mac, run ~/halfwild/halfwild."]);
});

test("the check: no internet, a sign-in that ran out, and trouble that says nothing about a reply", async () => {
  const refuse = (message: string) => ({ refuse: { code: -32603, message } });
  const code = async (said: Said) => { const { answer } = await checked(said); return answer.ok ? "ok" : [answer.code, answer.variant]; };
  const offline = ["offline", undefined];
  assert.deepEqual(await code({ step: refuse("workspace routing discovery timed out") }), offline);
  assert.deepEqual(await code({ limits: refuse("failed to fetch codex rate limits: error sending request for url (https://chatgpt.com/backend-api/wham/usage)") }), offline);
  assert.deepEqual(await code({ limits: refuse("failed to fetch codex rate limits: GET usage failed: 401 Unauthorized") }), ["auth", "signed_out"]);
  assert.deepEqual(await code({ step: refuse("Your access token could not be refreshed because your refresh token has expired. Please log out and sign in again.") }), ["auth", "expired"]);
  assert.deepEqual(await code({ step: refuse("required ChatGPT backend conflicts with workspace routing") }), ["unsafe", "account"]);
  assert.equal(await code({ limits: refuse("failed to fetch codex rate limits: no snapshots returned") }), "ok");
  assert.equal(await code({ change: (lines) => lines.flatMap((l) => (l.on === "account/read" ? [l, refuse("account changed while it was read; retry account/read"), l] : [l])) }), "ok", "asked once more, as it says");
});

test("full access is refused, for the check and for a message, before Codex starts", async () => {
  for (const folder of [newFolder(), undefined]) {
    const { agent, program } = open("append", folder, { access: "full" });
    const answer: any = await agent.check(AbortSignal.timeout(5000));
    assert.deepEqual([answer.ok, answer.code], [false, "unsafe"]);
    assert.equal(answer.detail, "full access needs an OpenAI key: on a ChatGPT sign-in a command could reach the sign-in itself");
    await assert.rejects(all(agent.run(turn(folder))), { code: "unsafe" });
    assert.equal(program.starts().length, 0);
  }
});

test("a message is sent only once it's sure who would answer", async () => {
  for (const [said, wrong] of [
    [{ account: null }, { code: "auth", variant: "signed_out" }], [{ account: { type: "apiKey" } }, { code: "auth", variant: "billed" }],
    [{ account: { ...PLUS, planType: "enterprise" } }, { code: "auth", variant: "enterprise" }], [{ config: { openai_base_url: "https://proxy.example" } }, { code: "unsafe", variant: "account" }],
  ] as [Said, object][]) for (const folder of [newFolder(), undefined]) {
    const { agent, program } = open("append", folder, {}, said);
    await assert.rejects(all(agent.run(turn(folder))), wrong);
    assert.ok(!program.heard().some((m) => /^(thread|turn)\/start$/.test(m.method)), "nothing was opened or sent");
    agent.close!();
  }
});

test("a sign-in that changes before the message, or in the middle of the reply, ends it", async () => {
  const now = (authMode: string | null, planType: string | null) => ({ say: { method: "account/updated", params: { authMode, planType, reason: null } } });
  const at = (when: string, said: Line) => (lines: Line[]) => lines.flatMap((l) => (l.say?.method === when || l.on === when ? [l, said, { wait: 200 }] : [l]));
  for (const when of ["thread/start", "turn/started"]) {
    for (const [said, wrong] of [[now("apikey", null), "billed"], [now(null, null), "signed_out"], [now("chatgpt", "enterprise"), "enterprise"]] as [Line, string][]) {
      const { agent, program } = open("append", undefined, {}, { change: at(when, said) });
      await assert.rejects(all(agent.run(turn())), { code: "auth", variant: wrong });
      assert.equal(program.turns("turn/start").length, when === "thread/start" ? 0 : 1);
    }
    // 0.180 says this once it knows where the account's work goes. It's the same account.
    for (const same of [now("chatgpt", null), now("chatgpt", "plus")]) {
      const { agent } = open("append", undefined, {}, { change: at(when, same) });
      assert.equal(words(await all(agent.run(turn()))), REPLY);
      agent.close!();
    }
  }
});

test("each message asks a Codex that has just started, so one from before they signed out never answers", async () => {
  // It's signed in at the first start and signed out at the second.
  const { agent, program } = open("resume", undefined, {}, { change: (lines) => {
    const second = lines.findIndex((l) => l.next === "start");
    return lines.map((l, i) => (i > second && lines[i - 1]?.on === "account/read" ? { answer: { account: null, requiresOpenaiAuth: true } } : l));
  } });
  const first = await all(agent.run(turn()));
  assert.equal(words(first), REPLY);
  const session = (first.find((e) => e.type === "session") as any).id;
  await assert.rejects(all(agent.run(turn(undefined, { session }))), { code: "auth", variant: "signed_out" });
  assert.deepEqual([program.starts().length, program.turns("turn/start").length], [2, 1]);
  agent.close!();
});

test("a thread is picked up again after the server restarts, in the same empty folder", async () => {
  const { agent, program } = open("resume");
  const session = ((await all(agent.run(turn()))).find((e) => e.type === "session") as any).id;
  agent.close!();
  const after = codex({ id: "codex", auth: "chatgpt", command: program.command });
  assert.equal(words(await all(after.run(turn(undefined, { session })))), REPLY);
  const [one, two] = program.starts();
  assert.equal(one.cwd, two.cwd);
  assert.equal(program.heard().find((m) => m.method === "thread/resume").params.threadId, session);
  after.close!();
});

test("a check while a reply is being written leaves that reply alone", async () => {
  const { agent, program } = open("append", undefined, {}, { change: (lines) => lines.flatMap((l) => (l.say?.method === "turn/started" ? [l, { wait: 400 }] : [l])) });
  const reply = all(agent.run(turn()));
  while (!program.turns("turn/start").length) await sleep(10);
  const check = agent.check(AbortSignal.timeout(10_000));
  assert.equal(words(await reply), REPLY);
  assert.equal(program.starts().length, 1);
  agent.close!();
  await check;
});

// MARK: The limit

test("a plan's limit that's used up says when it comes back, when Codex knows", async () => {
  const later = Math.floor(Date.now() / 1000) + 3600;
  const window = (usedPercent: number, resetsAt: number | null) => ({ usedPercent, windowDurationMins: 300, resetsAt });
  const run = async (limits?: Line) => {
    const { agent } = open("error-billing", undefined, {}, { change: (lines) => (limits ? [...lines, { on: "account/rateLimits/read" }, limits] : [...lines, { on: "account/rateLimits/read" }, { refuse: { code: -32603, message: "no" } }]) });
    try { await all(agent.run(turn())); } catch (err: any) { return { err, words: sentence(agent, err) }; } finally { agent.close!(); }
    throw new Error("it answered");
  };
  const known = await run({ answer: { rateLimits: { primary: window(100, later), secondary: window(40, later + 90_000) } } });
  assert.deepEqual([known.err.code, known.err.variant, known.err.back.getTime()], ["rate_limit", "plan", later * 1000]);
  assert.match(known.words, /^Your ChatGPT plan's limit is used up\. It comes back .*at \d+:\d\d [AP]M\. Try again then\.$/);
  for (const limits of [undefined, { answer: { rateLimits: { primary: window(100, null), secondary: null } } }]) {
    const { err, words } = await run(limits);
    assert.deepEqual([err.code, err.variant, err.back, words], ["rate_limit", "plan", undefined, "Your ChatGPT plan's limit is used up. Try again later."]);
  }
});

test("the time is the later of the windows that are full, and never one that's past", () => {
  const now = new Date(1_800_000_000_000), at = (s: number) => 1_800_000_000 + s;
  const full = (s: number) => ({ usedPercent: 100, resetsAt: at(s) }), some = (s: number) => ({ usedPercent: 60, resetsAt: at(s) });
  const ends = (rateLimits: object, rateLimitsByLimitId?: object) => limitEnds({ rateLimits, rateLimitsByLimitId }, now)?.getTime();
  assert.equal(ends({ primary: full(60), secondary: full(9000) }), at(9000) * 1000);
  assert.equal(ends({ primary: full(60), secondary: some(9000) }), at(60) * 1000);
  assert.equal(ends({ primary: full(-60), secondary: null }), undefined);
  assert.equal(ends({ primary: some(60) }, { codex: { primary: some(60) }, other: { primary: full(70) } }), at(70) * 1000, "a model with a limit of its own");
  assert.deepEqual([ends({}), limitEnds(undefined), limitEnds({ rateLimits: null })], [undefined, undefined, undefined]);
});

test("on a plan every trouble has the code that fits it", () => {
  const { agent } = open("ready", undefined, { model: "gpt-x" });
  const said = (error: any) => { const { code, variant } = codeOnPlan(error); return [code, variant, sentence(agent, { code, variant })]; };
  assert.deepEqual(said({ message: "The 'gpt-x' model is not supported when using Codex with a ChatGPT account.", codexErrorInfo: "badRequest" }),
    ["model", "plan", "Your ChatGPT plan doesn't include gpt-x. On your Mac, run ~/halfwild/halfwild agent."]);
  assert.deepEqual(said({ message: "To use Codex with your ChatGPT plan, upgrade to Plus", codexErrorInfo: "usageLimitExceeded" }).slice(0, 2), ["model", "plan"]);
  assert.deepEqual(said({ message: "Your refresh token has expired.", codexErrorInfo: "unauthorized" }), ["auth", "expired", "Codex's sign-in on your Mac has run out. Run codex login there."]);
  assert.deepEqual(said({ message: "no", codexErrorInfo: { responseStreamDisconnected: { httpStatusCode: 401 } } }).slice(0, 2), ["auth", "signed_out"], "never the key's words");
  assert.deepEqual(said({ message: "", codexErrorInfo: "rateLimitExceeded" }).slice(0, 2), ["rate_limit", undefined]);
});

// MARK: Private words

test("their email reaches no error and no line of the log", async (t) => {
  const lines: string[] = [];
  for (const how of ["log", "error"] as const) t.mock.method(console, how, (...parts: unknown[]) => { lines.push(parts.join(" ")); });
  /** What the check says, then what a message gets, each from a Codex of its own. */
  const both = async (said: Said, name = "append") => {
    const one = open("ready", undefined, {}, said).agent, two = open(name, undefined, {}, said).agent;
    const answer = await new AgentState(one, "Robin", mac).check();
    const wrong: any = await all(two.run(turn())).then(() => undefined, (e) => e);
    await sleep(50);
    one.close!(); two.close!();
    assert.ok(wrong, "the message got no answer");
    return JSON.stringify([answer, wrong.message, wrong.variant]);
  };
  const noisy = (l: Line[]) => l.flatMap((x) => (x.on === "thread/start" ? [x, { stderr: `signed in as ${EMAIL}` }] : [x])).map((x) => JSON.parse(JSON.stringify(x).replaceAll("Quota exceeded.", `Quota exceeded for ${EMAIL}.`)));
  const seen = [
    await both({ account: { ...PLUS, planType: "enterprise" } }),
    await both({ account: { ...PLUS, type: "apiKey" } }),
    await both({ step: { refuse: { code: -32603, message: `no access for ${EMAIL} (a@b.io)` } } }),
    await both({ change: noisy }, "error-billing"),
  ];
  assert.ok(lines.some((l) => l.includes("signed in as [hidden]")) && lines.filter((l) => l.includes("can't answer yet")).length === 3, lines.join("\n"));
  for (const said of [...seen, ...lines]) assert.doesNotMatch(said, /sam\.garden|example\.com|a@b\.io/);
});

// MARK: Stop

test("Stop while it's still asking whose account it is: nothing is opened, and nothing is sent", async () => {
  const { agent, program } = open("append", undefined, {}, { change: (lines) => lines.flatMap((l) => (l.on === "account/read" ? [l, { wait: 600 }] : [l])) });
  const abort = new AbortController();
  setTimeout(() => abort.abort(), 300);
  const at = Date.now();
  assert.deepEqual(await all(agent.run(turn(undefined, { signal: abort.signal }))), []);
  assert.ok(Date.now() - at < 580, "it didn't wait for Codex");
  await sleep(600);
  assert.equal(program.turns("turn/start").length, 0);
  agent.close!();
});
