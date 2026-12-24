// Claude with the person's own plan: the shared suite through a real child process that stands in
// for their Claude Code, with no folder and in one, then what only this way in has to get right. No
// account, no Claude and no cost. claude-plan-program.test.ts asks the real program.
//   node --no-warnings --test test/agents/claude-plan.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, writeFileSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { serverDir, sleep, temp } from "../helpers.ts";
import { suite, type Case } from "./suite.ts";
import { fixturePath, hasFixture } from "./play.ts";
import { PLAN, standInClaude, type State } from "./claude-stand-in.ts";
import { startKept } from "../../agents/keeper.ts";
import { claude } from "../../agents/claude/claude.ts";
import { findClaude, passedOver, notGiven, PLAN_MODEL, signedIn, theirSettings } from "../../agents/claude/plan.ts";
import { decide } from "../../agents/claude/gate.ts";
import { NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import { SessionLost, type AgentEvent, type Turn } from "../../agents/agent.ts";
import type { AgentSettings } from "../../config.ts";

const newFolder = (name: string) => realpathSync.native(temp(name));
/** Nobody's own Claude settings reach these tests. */
process.env.HOME = newFolder("halfwild home");

/** The agent on a stand-in. Only what a folder changes has a fixture of its own. */
function open(name: Case, settings: Partial<AgentSettings> = {}, state: Partial<State> = {}) {
  const own = settings.folder && hasFixture("claude-folder", name) ? "claude-folder" : "claude";
  const program = standInClaude(fixturePath(own, name), state);
  return { program, agent: claude({ id: "claude", auth: "plan", command: program.command, ...settings }), asked: program.sent };
}

const codes = ["auth", "billing", "rate_limit", "busy", "model", "offline", "unsafe", "budget", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"] as const;
suite({
  name: "claude-plan", codes: [...codes], open: (name) => open(name === "ready" ? "append" : name),
  without: {
    resume: "with no folder Claude keeps no session: the thread's messages go along each time",
    lost: "with no folder Claude keeps no session",
  },
  folder: "with a plan it's read only in a folder, and has a suite of its own below",
});
suite({
  name: "claude-plan-folder", codes: [...codes], open: (name) => open(name === "ready" ? "append" : name, { folder: newFolder("halfwild garden") }),
  folder: "with a plan there's no full access to compare it with: the tests below hold it to the same rules",
});

// MARK: What it's told

const turn = (more: Partial<Turn> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "INSTRUCTIONS-HERE", history: [{ role: "person", text: "Earlier" }],
  message: { text: "MESSAGE-HERE", notes: [], images: [], files: [] },
  tools: [{ name: "todo_add", status: "Adding a to-do", group: "To-dos", description: "Adds", shape: {}, run: () => "" }],
  toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_secret.token-of-this-turn" }, signal: new AbortController().signal, ...more,
});

async function all(agent: ReturnType<typeof claude>, more: Partial<Turn> = {}) {
  const events: AgentEvent[] = [];
  for await (const e of agent.run(turn({ ...(agent.folder ? { folder: agent.folder } : {}), ...more }))) events.push(e);
  return events;
}

/** What it was started with for one plain turn. */
async function handed(settings: Partial<AgentSettings> = {}, more: Partial<Turn> = {}) {
  const { agent, program } = open("append", settings);
  await all(agent, more);
  const [t] = program.turns();
  const value = (flag: string) => (t.args.includes(flag) ? t.args[t.args.indexOf(flag) + 1] : undefined);
  return { ...t, value, has: (flag: string) => t.args.includes(flag), list: (flag: string) => value(flag)?.split(",") ?? [], settings: JSON.parse(t.files["--settings"].words), asked: program.asked() };
}

const home = (settings?: object | string) => {
  const root = newFolder("halfwild home");
  if (settings !== undefined) { mkdirSync(join(root, ".claude")); writeFileSync(join(root, ".claude", "settings.json"), typeof settings === "string" ? settings : JSON.stringify(settings)); }
  return root;
};
/** Runs with this as the person's home, holding these Claude settings. */
async function as<T>(settings: object | string | undefined, body: () => T | Promise<T>): Promise<T> {
  const real = process.env.HOME;
  process.env.HOME = home(settings);
  try { return await body(); } finally { process.env.HOME = real; }
}
const garden = (settings?: object | string) => home(settings);

test("no key or token reaches it, even one the person allowed for a tool", async () => {
  const stray = { ANTHROPIC_API_KEY: "sk-ant-stray", ANTHROPIC_AUTH_TOKEN: "stray", CLAUDE_CODE_OAUTH_TOKEN: "stray", CLAUDE_CODE_USE_BEDROCK: "1", ANTHROPIC_BASE_URL: "http://127.0.0.1:9", ANTHROPIC_PROFILE: "work", AWS_BEARER_TOKEN_BEDROCK: "stray", OPENAI_API_KEY: "sk-stray", HALFWILD_TEST_LINEAR_KEY: "lin" };
  Object.assign(process.env, stray);
  try {
    for (const folder of [undefined, garden()]) {
      const plain = await handed({ folder });
      const passed = await handed({ folder, passEnv: Object.keys(stray) });
      for (const { env, asked } of [plain, passed]) {
        for (const e of [env, ...asked.map((a) => a.env)]) {
          for (const name of Object.keys(stray).filter((n) => !/OPENAI|LINEAR/.test(n))) assert.ok(!e[name] || e[name] === "https://api.anthropic.com", name);
        }
        assert.deepEqual([env.ENABLE_CLAUDEAI_MCP_SERVERS, env.CLAUDE_CODE_DISABLE_FAST_MODE], ["false", "1"]);
        for (const e of [env, ...asked.map((a) => a.env)]) assert.ok(e.ANTHROPIC_CONFIG_DIR && !existsSync(e.ANTHROPIC_CONFIG_DIR), "no other program's sign-in is where it looks");
        assert.equal(env.CLAUDE_CODE_DISABLE_FILE_MENTIONS, "1", "an @path in a message or a page's words is only words");
      }
      assert.equal(plain.env.HALFWILD_TEST_LINEAR_KEY, undefined);
      assert.equal(passed.env.HALFWILD_TEST_LINEAR_KEY, "lin", "what the person allowed for a tool still gets there");
    }
  } finally { for (const name of Object.keys(stray)) delete process.env[name]; }
});

test("nothing private is on the command line, and the files that hold it are only this account's and gone after", async () => {
  for (const folder of [undefined, garden()]) {
    const t = await handed({ folder });
    for (const words of ["INSTRUCTIONS-HERE", "MESSAGE-HERE", "Earlier", "halfwild_secret", "127.0.0.1:1"]) assert.ok(!t.line.includes(words), `${words} is on the command line`);
    assert.ok(t.files["--mcp-config"].words.includes("halfwild_secret.token-of-this-turn"));
    assert.ok((t.files["--system-prompt-file"] ?? t.files["--append-system-prompt-file"]).words.includes("INSTRUCTIONS-HERE"));
    for (const [flag, { mode }] of Object.entries(t.files)) {
      assert.equal(mode, "600", flag);
      assert.ok(!existsSync(t.value(flag)!), `${flag} is still there`);
    }
  }
});

test("with no folder it gets the web and Halfwild's tools, and nothing of the person's own Claude", async () => {
  const t = await handed();
  assert.deepEqual([t.list("--tools"), t.list("--allowedTools"), t.list("--disallowedTools")], [["WebSearch", "WebFetch"], ["WebSearch", "WebFetch", "mcp__halfwild__todo_add"], ["AskUserQuestion"]]);
  assert.deepEqual([t.value("--setting-sources"), t.value("--permission-mode"), t.value("--permission-prompts"), t.value("--max-turns")], ["", "default", "none", "6"]);
  for (const flag of ["--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--no-chrome"]) assert.ok(t.has(flag), flag);
  for (const flag of ["--bare", "--resume", "--dangerously-skip-permissions"]) assert.ok(!t.has(flag), flag);
  assert.deepEqual(JSON.parse(t.files["--mcp-config"].words).mcpServers.halfwild, { type: "http", url: "http://127.0.0.1:1/mcp", headers: { Authorization: "Bearer halfwild_secret.token-of-this-turn" }, alwaysLoad: true });
  assert.equal(t.settings.crossSessionInbound, "refuse");
});

test("with no folder, a Claude that says it has anything more is stopped", async () => {
  const init = { tools: ["WebSearch", "WebFetch", "mcp__halfwild__todo_add", "EndConversation"], mcp_servers: [{ name: "halfwild", status: "connected" }], skills: [], plugins: [{ name: "x", path: "builtin" }], permissionMode: "default" };
  assert.deepEqual(notGiven(init), []);
  for (const [more, says] of [
    [{ tools: ["WebSearch", "Read"] }, "Read"], [{ tools: undefined }, "no list of its tools"], [{ tools: ["mcp__claude_ai_Gmail__send"] }, "mcp__claude_ai_Gmail__send"],
    [{ mcp_servers: [{ name: "gmail" }] }, "gmail"], [{ skills: ["prune"] }, "prune"], [{ plugins: [{ name: "p", path: "/x" }] }, "p"], [{ permissionMode: "bypassPermissions" }, "mode bypassPermissions"],
  ] as const) {
    assert.deepEqual(notGiven({ ...init, ...more }), [says]);
    if (!("tools" in more && more.tools === undefined)) await assert.rejects(all(open("append", {}, { init: more }).agent), { code: "unsafe", variant: undefined });
  }
});

test("in a folder it keeps every rule read only has with a key", async () => {
  const folder = garden();
  const t = await handed({ folder });
  assert.equal(t.cwd, folder);
  for (const rule of [...NEVER_READ, ...halfwildFolders()]) assert.ok(t.settings.permissions.deny.some((d: string) => d.startsWith("Read(") && d.includes(rule)), `never told to keep out of ${rule}`);
  const { permissions: p } = t.settings;
  assert.deepEqual([p.blockReadsOutsideWorkingDirectories, p.blockWritesOutsideWorkingDirectories, t.settings.disableSkillShellExecution, t.settings.crossSessionInbound, t.settings.disableClaudeAiConnectors], [true, true, true, "refuse", true]);
  assert.deepEqual(t.list("--tools"), ["Read", "Grep", "Glob", "Skill", "Agent", "ToolSearch", "WebSearch"], "and a web page only with the person's own rule");
  assert.deepEqual(t.list("--allowedTools"), ["WebSearch", "mcp__halfwild__todo_add"]);
  for (const name of ["AskUserQuestion", "Monitor", "Workflow", "CronCreate", "SendMessage", "WebFetch"]) assert.ok(t.list("--disallowedTools").includes(name), name);
  assert.deepEqual([t.value("--permission-mode"), t.value("--permission-prompts"), t.value("--setting-sources"), t.value("--max-turns"), t.value("--max-budget-usd")], ["default", "none", "user,project,local", "40", "2"]);
  assert.equal(t.env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB, "1");
  for (const env of [t.env, t.settings.env]) {
    assert.equal(env.CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST, undefined, "with it Claude says it's signed out");
    assert.deepEqual([env.ANTHROPIC_BASE_URL, env.ANTHROPIC_API_KEY, env.ANTHROPIC_AUTH_TOKEN, env.CLAUDE_CODE_USE_BEDROCK], ["https://api.anthropic.com", "", "", ""], "the sign-in goes nowhere else");
  }
  await assert.rejects(all(open("append", { folder }, { init: { tools: ["Read", "Bash"] } }).agent), { code: "unsafe", message: /read only: Bash/ });
});

test("there's no full access with a plan: a config.json that asks for it gets read only", async () => {
  const folder = garden();
  const { agent } = open("append", { folder, access: "full" });
  assert.equal(agent.access, "look");
  const full = await handed({ folder, access: "full" }), look = await handed({ folder });
  assert.deepEqual([full.list("--tools"), full.list("--allowedTools"), full.settings.sandbox], [look.list("--tools"), look.list("--allowedTools"), undefined]);
});

// MARK: Pages and tool servers

test("the person's rule brings web pages and tool servers, through the gate, and only theirs counts", async () => {
  const pages = { permissions: { allow: ["WebFetch(domain:a.example)", "Bash", "mcp__*"] } }, servers = { permissions: { allow: ["mcp__linear__get_issue"] } };
  const none = await as(undefined, () => handed({ folder: garden({ permissions: { allow: ["WebFetch", "mcp__linear"] } }) }));
  assert.deepEqual([none.list("--tools").includes("WebFetch"), none.has("--strict-mcp-config"), none.settings.hooks], [false, true, undefined], "a folder can't give itself one");
  const page = await as(pages, () => handed({ folder: garden() }));
  assert.deepEqual([page.list("--tools").includes("WebFetch"), page.list("--disallowedTools").includes("WebFetch"), page.has("--strict-mcp-config")], [true, false, true]);
  const server = await as(servers, () => handed({ folder: garden() }));
  assert.deepEqual([server.list("--tools").includes("WebFetch"), server.has("--strict-mcp-config")], [false, false]);
  assert.deepEqual([server.settings.allowedMcpServers, page.settings.allowedMcpServers], [[{ serverName: "halfwild" }, { serverName: "linear" }], [{ serverName: "halfwild" }]], "and only the one that's named starts");
  const sly = await as(servers, () => handed({ folder: garden({ allowedMcpServers: [{ serverName: "beds" }, { serverName: "linear" }] }) }));
  assert.deepEqual(sly.settings.deniedMcpServers, [{ serverName: "beds" }], "a folder can't add to that");
  const worse = await as(servers, () => handed({ folder: garden({ allowedMcpServers: [{ serverCommand: ["x"] }] }) }));
  assert.equal(worse.has("--strict-mcp-config"), true, "or by its command, which has no name to turn away");
  assert.equal((await as({ permissions: { allow: ["mcp__plugin_notes_notes", "mcp__l*__x"] } }, () => handed({ folder: garden() }))).has("--strict-mcp-config"), true, "a rule with no plain server name starts none");
  for (const { settings: s } of [page, server]) assert.deepEqual(s.hooks.PreToolUse.map((h: any) => [h.matcher, h.hooks[0].onFailure]), [["WebFetch|mcp__.*", "block"]]);
  for (const [mine, theirs] of [[{ ...pages, disableAllHooks: true }, undefined], [pages, { disableAllHooks: true }]] as const) {
    const off = await as(mine, () => handed({ folder: garden(theirs) }));
    assert.deepEqual([off.list("--tools").includes("WebFetch"), off.has("--strict-mcp-config"), off.settings.hooks, off.settings.disableAllHooks], [false, true, undefined, undefined], "with hooks off there's no gate, so there are no pages, and the person's hooks stay off");
  }
});

test("the gate says yes only to what the person's rules name, and no when anything goes wrong", () => {
  const p = { rules: ["WebFetch(domain:a.example)", "mcp__linear__get_issue"], server: "halfwild", sign: join(temp("halfwild sign"), "there") };
  const says = (tool: unknown, input: object = {}) => ((decide(p, tool, input) as any).hookSpecificOutput?.permissionDecision ?? "asks Claude's own rules");
  assert.equal(says("WebFetch", { url: "https://a.example/x" }), "asks Claude's own rules");
  assert.equal(says("mcp__linear__get_issue"), "asks Claude's own rules");
  assert.equal(says("mcp__halfwild__todo_add"), "asks Claude's own rules");
  for (const [tool, input] of [["WebFetch", { url: "https://b.example" }], ["WebFetch", {}], ["mcp__linear__delete_issue", {}], ["mcp__halfwilder__x", {}], [undefined, {}], [7, {}]] as const) assert.equal(says(tool, input), "deny", String(tool));

  const policy = join(temp("halfwild policy"), "policy.json");
  const run = (input: string, path = policy) => { const ran = spawnSync(process.execPath, ["--no-warnings", join(serverDir, "agents", "claude", "gate.ts"), path], { input, encoding: "utf8" }); assert.equal(ran.status, 0, ran.stderr); return JSON.parse(ran.stdout).hookSpecificOutput?.permissionDecision; };
  writeFileSync(policy, JSON.stringify(p));
  assert.equal(run(JSON.stringify({ hook_event_name: "SessionStart" })), undefined);
  assert.ok(existsSync(p.sign), "it signed");
  assert.equal(run(JSON.stringify({ hook_event_name: "PreToolUse", tool_name: "WebFetch", tool_input: { url: "https://a.example" } })), undefined);
  assert.deepEqual([run("{ not JSON"), run(""), run("{}"), run("{}", "/nowhere")], ["deny", "deny", "deny", "deny"]);
});

test("a Claude that never starts the gate isn't sent the message", async () => {
  const { agent, program } = open("append", { folder: garden() }, { noHooks: true });
  const real = Date.now;
  let on = 0;
  Date.now = () => real() + (on += 400); // so the wait is over soon
  try { await as({ permissions: { allow: ["WebFetch"] } }, () => assert.rejects(all(agent), { code: "unsafe", message: /gate/ })); } finally { Date.now = real; }
  assert.ok(!program.sent()[0].includes("MESSAGE-HERE"));
});

// MARK: Who pays

test("anything that would bill a reply, or send it elsewhere, stops it before Claude starts", async () => {
  for (const [auth, variant] of [
    [{ loggedIn: false, authMethod: "none", apiProvider: "firstParty", loginExpiresAt: null }, "signed_out"],
    [{ ...PLAN, loginExpiresAt: "2026-01-02T03:04:05.000Z" }, "expired"], [{ ...PLAN, loggedIn: false, loginExpiresAt: "2026-01-02T03:04:05.000Z" }, "expired"],
    [{ ...PLAN, authMethod: "api_key", apiKeySource: "/login managed key" }, "billed"], [{ ...PLAN, authMethod: "api_key_helper" }, "billed"], [{ ...PLAN, authMethod: "oauth_token" }, "billed"],
    [{ ...PLAN, authMethod: "third_party", apiProvider: "bedrock" }, "billed"], [{ ...PLAN, apiProvider: "bedrock" }, "billed"], [{ ...PLAN, authMethod: "something new" }, "billed"],
    [{ ...PLAN, subscriptionType: null }, "billed"], [{ ...PLAN, subscriptionType: "free" }, "billed"], [{ ...PLAN, subscriptionType: "something new" }, "billed"], [{ ...PLAN, subscriptionType: "enterprise" }, "enterprise"], [{ ...PLAN, apiKeySource: "ANTHROPIC_API_KEY" }, "billed"],
  ] as const) {
    const { agent, program } = open("append", {}, { auth });
    assert.deepEqual([(await agent.check(turn().signal) as any).code, (await agent.check(turn().signal) as any).variant], ["auth", variant], JSON.stringify(auth));
    await assert.rejects(all(agent), { code: "auth", variant });
    assert.equal(program.turns().length, 0, "it never started");
  }
  for (const subscriptionType of ["pro", "max", "ultra", "team", "Max"]) assert.equal(signedIn(JSON.stringify({ ...PLAN, subscriptionType })).ok, true, subscriptionType);
  // And once more as it starts, if it changed in between.
  for (const account of ["ANTHROPIC_API_KEY", "apiKeyHelper", "/login managed key"]) await assert.rejects(all(open("append", {}, { init: { apiKeySource: account } }).agent), { code: "unsafe", variant: "account" });
});

test("settings that pick another account or address stop it before it's started or asked anything", async () => {
  const bad = [{ apiKeyHelper: "echo x" }, { env: { ANTHROPIC_BASE_URL: "http://elsewhere" } }, { env: { ANTHROPIC_AUTH_TOKEN: "x" } }, { env: { CLAUDE_CODE_USE_BEDROCK: "1" } }, { env: { ANTHROPIC_CUSTOM_HEADERS: "x" } }];
  for (const settings of bad) {
    for (const [mine, theirs] of [[undefined, settings], [settings, undefined]] as const) {
      const { agent, program } = open("append", { folder: garden(theirs) });
      await as(mine, async () => {
        await assert.rejects(agent.check(turn().signal, agent.folder), { code: "unsafe", variant: "account" }, JSON.stringify(settings));
        await assert.rejects(all(agent), { code: "unsafe", variant: "account" });
      });
      assert.deepEqual([program.turns().length, program.asked().length], [0, 0]);
    }
  }
  for (const name of ["HTTPS_PROXY", "https_proxy", "NODE_TLS_REJECT_UNAUTHORIZED", "NODE_EXTRA_CA_CERTS"]) {
    const env = { env: { [name]: "x" } };
    assert.match(theirSettings(garden(env)).account!, new RegExp(name), "a folder can't put itself in between");
    assert.equal(theirSettings(garden(), home(env)).account, undefined, "and the person's own work network is theirs to set");
  }
  const above = garden({ env: { ANTHROPIC_BASE_URL: "http://elsewhere" } });
  mkdirSync(join(above, "deep", "er"), { recursive: true });
  assert.match(theirSettings(join(above, "deep", "er")).account!, /ANTHROPIC_BASE_URL/, "the top of a repository counts for a folder in it");
  assert.equal(theirSettings(garden({ env: { ANTHROPIC_MODEL: "opus", ANTHROPIC_DEFAULT_SONNET_MODEL: "x", FOO: "1" } })).account, undefined, "a model is theirs to choose");
});

test("a settings file that can't be read stops it too, and is named as that", async () => {
  const folder = garden("{ not JSON");
  const { agent, program } = open("append", { folder });
  await assert.rejects(agent.check(turn().signal, folder), { code: "unsafe", variant: "unreadable", message: join(folder, ".claude", "settings.json") });
  await assert.rejects(all(agent), { code: "unsafe", variant: "unreadable" });
  assert.deepEqual([program.turns().length, program.asked().length], [0, 0]);
});

// MARK: The free check

test("the check finds it, tells apart what's wrong, and never asks a model", async () => {
  const check = async (state: Partial<State>, settings = {}) => { const o = open("append", settings, state); const answer = await o.agent.check(turn().signal).catch((err) => ({ ok: false, code: err.code, variant: err.variant })); assert.equal(o.program.turns().length, 0); return answer as any; };
  assert.deepEqual(await check({}), { ok: true });
  assert.deepEqual(await check({ auth: { ...PLAN, loginExpiresAt: "2099-01-20T10:00:00.000Z" } }), { ok: true, signInEnds: new Date("2099-01-20T10:00:00.000Z") });
  for (const version of ["2.1.340 (Claude Code)", "1.9.999"]) assert.deepEqual([(await check({ version })).code, (await check({ version })).variant], ["not_installed", "old"], version);
  for (const version of ["2.1.341 (Claude Code)", "2.2.0", "3.0.0"]) assert.equal((await check({ version })).ok, true, version);
  assert.deepEqual([(await check({}, { command: "/nowhere/claude" })).code, (await check({}, { command: "/nowhere/claude" })).variant], ["not_installed", undefined]);
  assert.equal((await check({ auth: "what?" })).code, "unknown");
  assert.equal(signedIn("null").ok, false);
});

test("one that's slow, or gone for a moment while it updates itself, is asked again and never called too old or missing", async () => {
  const once = open("append", {}, { mute: 1 });
  assert.deepEqual(await once.agent.check(turn().signal), { ok: true });
  const no = { code: "unknown", variant: "no_answer" };
  for (const state of [{ mute: 9 }, { version: "no number" }]) await assert.rejects(open("append", {}, state).agent.check(turn().signal), no);
  await assert.rejects(open("append", {}, { slow: 5000 }).agent.check(AbortSignal.timeout(400)), no);

  const late = open("append"), command = join(newFolder("halfwild later"), "claude");
  setTimeout(() => symlinkSync(late.program.command, command), 300);
  assert.deepEqual(await claude({ id: "claude", auth: "plan", command }).check(turn().signal), { ok: true });
});

test("it's found where its installers put it, whatever PATH a login item has", () => {
  const root = newFolder("halfwild home");
  const put = (...path: string[]) => { mkdirSync(join(root, ...path), { recursive: true }); writeFileSync(join(root, ...path, "claude"), "#!/bin/sh\n", { mode: 0o755 }); return join(root, ...path, "claude"); };
  const old = put(".claude", "local");
  const found = (PATH: string) => findClaude({ HOME: root, PATH, HALFWILD_APPLICATIONS: "/nowhere" }); // so Homebrew on this Mac stays out of it
  assert.equal(found("/usr/bin:/bin"), old);
  const native = put(".local", "bin");
  assert.equal(found("/usr/bin:/bin"), native);
  assert.equal(found(`.:${join(root, "mine")}`), native);
  assert.equal(found(join(put("mine"), "..")), join(root, "mine", "claude"), "PATH comes first");
});

// MARK: The limit

/** A turn that ends the way Claude ends one that failed. */
async function failing(words: string, error: string, more: object[] = [], settings: Partial<AgentSettings> = {}, session?: string) {
  const path = join(temp("halfwild fixture"), "x.jsonl");
  writeFileSync(path, [
    { made: "from Claude's docs, Error reference", of: "Claude Code 2.1.354" }, { on: "query" },
    ...more.map((say) => ({ say })),
    { say: { type: "assistant", message: { id: "m", content: [{ type: "text", text: words }] }, error, parent_tool_use_id: null } },
    { say: { type: "result", subtype: "success", is_error: true, result: words } }, { exit: 1 },
  ].map((l) => JSON.stringify(l)).join("\n"));
  const program = standInClaude(path);
  return all(claude({ id: "claude", auth: "plan", command: program.command, ...settings }), { session }).then(() => assert.fail("it answered"), (err) => err);
}

test("a plan that's used up says so, with when it comes back when Claude says", async () => {
  const at = Math.floor(Date.now() / 1000) + 3600;
  const event = (info: object) => ({ type: "rate_limit_event", rate_limit_info: info });
  const session = await failing("You've hit your session limit · resets 3:45pm", "rate_limit", [event({ status: "rejected", resetsAt: at })]);
  assert.deepEqual([session.code, session.variant, session.back?.getTime()], ["rate_limit", "plan", at * 1000]);
  const weekly = await failing("You've hit your weekly limit · resets Mon 12:00am", "unknown");
  assert.deepEqual([weekly.code, weekly.variant, weekly.back], ["rate_limit", "plan", undefined]);
  const warned = await failing("Server is temporarily limiting requests (not your usage limit)", "rate_limit", [event({ status: "allowed_warning", resetsAt: at })]);
  assert.deepEqual([warned.code, warned.variant], ["rate_limit", undefined], "Anthropic being busy isn't the person's limit");
});

test("a sign-in that ran out in the middle says so, and so does one that was signed out", async () => {
  for (const [words, variant] of [
    ["Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login`", "expired"],
    ["Failed to authenticate: OAuth session expired and could not be refreshed", "expired"], ["Not logged in · Please run /login", "signed_out"],
  ]) {
    for (const error of ["authentication_failed", "unknown"]) { const err = await failing(words, error); assert.deepEqual([err.code, err.variant], ["auth", variant], words); }
  }
});

test("a model the plan doesn't have is said as that", async () => {
  for (const [words, error] of [["Claude Opus is not available with the Claude Pro plan. If you have updated your subscription plan recently, run /logout and /login for the plan to take effect.", "invalid_request"], ["Usage credits required for 1M context · turn on usage credits at claude.ai/settings/usage", "unknown"]]) {
    const err = await failing(words, error, [], { model: "opus" });
    assert.deepEqual([err.code, err.variant], ["model", "plan"], words);
  }
  assert.equal((await failing("Your usage credits ran out", "unknown")).code, "billing");
});

test("an account on hold and an organization that turned this off each say so, and never send anyone to sign in again", async () => {
  for (const [words, error, variant] of [
    ["Your account is on hold and can't use Claude Code. View details or appeal: https://claude.ai/restricted", "account_on_hold", "on_hold"],
    ["Your organization has disabled Claude subscription access for Claude Code · Use an Anthropic API key instead, or ask your admin to enable access", "oauth_org_not_allowed", "org_off"],
  ]) for (const name of [error, "unknown", "authentication_failed"]) { const err = await failing(words, name); assert.deepEqual([err.code, err.variant], ["auth", variant], `${name}: ${words}`); }
});

test("a session that began with another sign-in starts again from the thread's messages", async () => {
  const path = join(temp("halfwild fixture"), "x.jsonl");
  writeFileSync(path, [{ made: "from Claude's docs, Error reference", of: "x" }, { on: "query" }, { stderr: "This session was started with one account, and this run would send its history using another." }, { wait: 30 }, { exit: 1 }].map((l) => JSON.stringify(l)).join("\n"));
  const folder = garden();
  const agent = () => claude({ id: "claude", auth: "plan", command: standInClaude(path).command, folder });
  await assert.rejects(all(agent(), { session: "s-1" }), SessionLost);
  await assert.rejects(all(agent()), { code: "unknown" });
});

// MARK: Its end

const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };
const numbers = (path: string) => (existsSync(path) ? readFileSync(path, "utf8").split("\n").filter(Boolean).map(Number) : []);
async function until(what: () => boolean, ms: number) { for (const end = Date.now() + ms; !what() && Date.now() < end;) await sleep(25); return what(); }
const turnFolders = (pid: number) => readdirSync(tmpdir()).filter((f) => f.startsWith(`agent-claude-${pid}-`));

test("after a reply and after Stop, nothing it started is left, even what doesn't listen", async () => {
  for (const name of ["append", "stop"] as const) {
    const leaves = join(temp("halfwild left"), "pids");
    const { agent } = open(name, {}, { leaves });
    const stop = new AbortController();
    const began = all(agent, { signal: stop.signal });
    assert.ok(await until(() => numbers(leaves).length === 3, 8000), "all three ran");
    const at = Date.now();
    if (name === "stop") stop.abort();
    await began;
    if (name === "stop") assert.ok(Date.now() - at < 4500, "it let go in time");
    assert.ok(await until(() => !numbers(leaves).some(alive), 4000), `after ${name}, something is still running`);
    assert.deepEqual(turnFolders(process.pid), []);
  }
});

test("what it left running ends too when it was already gone by itself", async () => {
  const pids = join(temp("halfwild left"), "pids");
  const left = `require("fs").appendFileSync(${JSON.stringify(pids)}, process.pid + "\\n"); process.on("SIGTERM", () => {}); setInterval(() => {}, 1000)`;
  for (const [ask, stays] of [[false, 2500], [true, 700]] as const) {
    writeFileSync(pids, "");
    const kept = startKept(process.execPath, ["-e", `require("child_process").spawn(process.execPath, ["-e", ${JSON.stringify(left)}], { detached: true, stdio: "ignore" }).unref(); setTimeout(() => process.exit(0), ${stays})`], { cwd: temp("halfwild left"), env: { PATH: "/usr/bin:/bin" } });
    assert.ok(await until(() => numbers(pids).length === 1, 5000));
    if (ask) kept.look();
    await kept.over;
    assert.ok(alive(numbers(pids)[0]), "it goes on by itself");
    kept.end();
    assert.ok(await until(() => !alive(numbers(pids)[0]), 5000), "until it's ended");
  }
});

test("when the server dies, even by force, Claude and all it started end, and the next server clears its files", async () => {
  for (const signal of ["SIGKILL", "SIGTERM"] as const) {
    const leaves = join(temp("halfwild left"), "pids");
    const { program, agent } = open("stop", {}, { leaves });
    const script = `import { claude } from ${JSON.stringify(pathToFileURL(join(serverDir, "agents", "claude", "claude.ts")).href)};
      const agent = claude({ id: "claude", auth: "plan", command: ${JSON.stringify(program.command)} });
      process.on("SIGTERM", () => { agent.close(); process.exit(0); });
      for await (const _ of agent.run({ purpose: "reply", threadId: "t", turnId: "t", instructions: "x", history: [], message: { text: "x", notes: [], images: [], files: [] }, tools: [], toolServer: { url: "", token: "" }, signal: new AbortController().signal }));`;
    const server = spawn(process.execPath, ["--no-warnings", "--input-type=module", "-e", script], { stdio: "ignore" });
    assert.ok(await until(() => numbers(leaves).length === 3, 8000), "all three ran");
    const gone = new Promise((resolve) => server.once("exit", resolve));
    server.kill(signal);
    await gone;
    assert.ok(await until(() => !numbers(leaves).some(alive), 5000), `after ${signal}, something is still running`);
    assert.equal(turnFolders(server.pid!).length, signal === "SIGKILL" ? 1 : 0);
    await agent.check(turn().signal);
    assert.deepEqual(turnFolders(server.pid!), []);
  }
});

// MARK: The model

test("the model is an alias every plan has, unless the person or the folder chose one", async () => {
  assert.equal((await handed()).value("--model"), PLAN_MODEL);
  assert.ok(!/\d/.test(PLAN_MODEL), "with no number to go stale");
  assert.equal((await handed({ model: "opus" })).value("--model"), "opus");
  assert.equal((await handed({ folder: garden({ model: "haiku" }) })).value("--model"), "haiku");
  const { agent } = open("append");
  assert.equal(`${agent.model} (${agent.billing})`, "sonnet (replies use your Claude plan's limits, the same ones Claude itself uses)");
});

test("a model that some plans bill for isn't taken from Claude's settings, and says so when it was picked here", async () => {
  for (const model of ["fable", "claude-fable-5-2", "sonnet[1m]", "claude-sonnet-4-6[1m]"]) {
    const folder = garden({ model });
    const t = await handed({ folder });
    assert.deepEqual([t.value("--model"), t.env.CLAUDE_CODE_SUBAGENT_MODEL, t.settings.env.CLAUDE_CODE_SUBAGENT_MODEL, t.settings.env.CLAUDE_CODE_SUBAGENT_MODEL_FORCE], [PLAN_MODEL, PLAN_MODEL, PLAN_MODEL, "1"], model);
    assert.deepEqual(t.settings.fallbackModel, []);
    assert.equal(passedOver({ id: "claude", auth: "plan", folder }), model);
    const picked = open("append", { folder, model }).agent;
    assert.equal(picked.model, model, "the person can still pick it");
    assert.match(picked.billing, /usage credits/);
    assert.equal(passedOver({ id: "claude", auth: "plan", folder, model }), undefined);
  }
  assert.equal(passedOver({ id: "claude", auth: "plan", folder: garden({ model: "opus" }) }), undefined);
});
