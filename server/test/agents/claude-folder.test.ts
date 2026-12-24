// Claude in a folder: the shared suite on the SDK's messages played back, then what it's allowed,
// what it's kept from, and the sessions. No key and no SDK needed. claude-program.test.ts asks the
// published program whether it keeps to these rules.
//   node --no-warnings --test test/agents/claude-folder.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { temp } from "../helpers.ts";
import { suite, type Case } from "./suite.ts";
import { fixturePath, hasFixture, playSDK } from "./play.ts";
import { brings } from "../../agents/claude/brings.ts";
import { folderHooks } from "../../agents/claude/folder.ts";
import { allowedByRule } from "../../agents/claude/rules.ts";
import { claude, DEFAULT_MODEL, stepFor } from "../../agents/claude/claude.ts";
import { SessionLost, type Turn } from "../../agents/agent.ts";
import type { AgentSettings } from "../../config.ts";

const KEY = "sk-ant-api03-only-for-this-test";
const answering = (status: number) => (async () => new Response("{}", { status })) as unknown as typeof fetch;
const garden = temp("halfwild garden");
process.env.HOME = temp("halfwild home"); // the person's own skills and settings stay out of it

/** Only what a folder changes has a fixture of its own. The rest are Claude's. */
const playing = (name: Case) => playSDK(fixturePath(hasFixture("claude-folder", name) ? "claude-folder" : "claude", name));
const text = (asked: { content: any[]; options: Record<string, any> }) => JSON.stringify({ ...asked, options: { ...asked.options, env: undefined, abortController: undefined } });

function inside(name: Case, folder: string, access: "look" | "full" = "look") {
  const { query, asked } = playing(name);
  return {
    agent: claude({ id: "claude", auth: "key", folder, access }, { query, fetch: answering(200), key: () => KEY }),
    asked: () => asked.map(text),
    given: () => ({ where: asked.at(-1)!.options.cwd, env: asked.at(-1)!.options.env, rest: text(asked.at(-1)!) }),
  };
}

suite({
  name: "claude-folder",
  codes: ["auth", "billing", "rate_limit", "busy", "model", "offline", "unsafe", "budget", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"],
  folder: {
    onlyFull: ['"Edit(/**)"', '"Bash"', "failIfUnavailable"],
    key: KEY,
    keepsKey: ['"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB":"1"', '"CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST":"1"'],
    open: (folder, access) => inside("append", folder, access),
  },
  open: (name) => (name === "ready" ? { ...inside("append", garden), asked: () => [] } : inside(name, garden)),
});

// MARK: What it's told

const turn = (more: Partial<Turn> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "How to write a card", history: [{ role: "person", text: "Earlier" }],
  message: { text: "hi", notes: [], images: [], files: [] }, folder: garden,
  tools: [], toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_x.y" }, signal: new AbortController().signal, ...more,
});

/** What the SDK was handed for one plain turn. */
async function handed(settings: Partial<AgentSettings> = {}, more: Partial<Turn> = {}) {
  const { query, asked } = playing("append");
  for await (const _ of claude({ id: "claude", folder: garden, ...settings }, { query, key: () => KEY }).run(turn(more))) { /* only the options matter */ }
  return asked[0];
}

test("it gets the folder as Claude itself would: instructions, skills, subagents and tool servers, with Halfwild's rules added", async () => {
  const { options: o } = await handed();
  assert.deepEqual(o.systemPrompt, { type: "preset", preset: "claude_code", append: "How to write a card" });
  assert.deepEqual(o.settingSources, ["user", "project", "local"]);
  assert.equal(o.cwd, garden);
  assert.equal(o.strictMcpConfig, undefined, "the folder's own tool servers load");
  assert.equal(o.persistSession, undefined, "the session is kept, to pick up next time");
  assert.equal(o.env.CLAUDE_CODE_DISABLE_AUTO_MEMORY, undefined, "and so is what Claude remembers about the folder");
  assert.deepEqual(Object.keys(o.mcpServers), ["halfwild"]);
});

test("read only has no tool that changes a file or runs a command, and full has them", async () => {
  const look = (await handed()).options, full = (await handed({ access: "full" })).options;
  assert.deepEqual(look.tools, ["Read", "Grep", "Glob", "Skill", "Agent", "ToolSearch", "WebSearch", "WebFetch"]);
  assert.deepEqual(look.allowedTools, ["WebSearch"]);
  assert.equal(look.settings.disableSkillShellExecution, true, "the commands in a skill's own words don't run");
  assert.equal(full.tools, undefined);
  assert.deepEqual(full.allowedTools, ["WebSearch", "Bash", "Edit(/**)"]);
  assert.equal(full.settings.disableSkillShellExecution, undefined);
  assert.deepEqual([full.settings.sandbox.enabled, full.settings.sandbox.failIfUnavailable, full.settings.sandbox.allowUnsandboxedCommands], [true, true, false], "and only in Claude's sandbox");
  assert.equal(full.managedSettings.sandbox.allowManagedExcludedCommandsOnly, true);
  const odd = (await handed({ access: "everything" as any })).options;
  assert.deepEqual(odd.allowedTools, look.allowedTools, "anything that isn't full is read only");
  assert.deepEqual(odd.tools, look.tools);
});

test("a skill or a subagent opens unless it brings hooks or tool servers of its own, which would run past every rule", () => {
  const front = (words: string) => `---\n${words}\n---\nWords about hooks: none`;
  const root = temp("halfwild skills"), folder = join(root, "garden"), home = join(root, "home");
  const put = (path: string, words: string) => { mkdirSync(dirname(join(root, path)), { recursive: true }); writeFileSync(join(root, path), front(words)); };
  put("garden/.claude/skills/prune/SKILL.md", "name: prune\ndescription: All about React hooks\nallowed-tools: Read");
  put("garden/.claude/skills/quotes/SKILL.md", 'name: quotes\ndescription: "Say \\"when\\" for id: \\\\.self, *or* not"');
  put("garden/.claude/skills/tidy/SKILL.md", "name: Tidy Up\ndescription: d");
  put("home/.claude/skills/mine/SKILL.md", "name: own\ndescription: d");
  put("garden/.claude/commands/ship.md", "description: d");
  ["hooks:\n  Stop: []", "\"hooks\": {Stop: []}", "{name: x, 'hooks' : {}}", "? hooks\n: {}", "\"\\x68ooks\": {}", "description: &h hooks\n*h : {}"].forEach((w, i) => put(`garden/.claude/skills/bad${i}/SKILL.md`, w));
  put(".claude/skills/above/SKILL.md", "name: above\nhooks: {}");
  put("garden/.claude/skills/twice/SKILL.md", "name: twice"); put("home/.claude/skills/other/SKILL.md", "name: twice\nhooks: {}");
  put("garden/.claude/agents/in/a.md", "name: helper\nhooks: {}"); put("home/.claude/agents/b.md", "name: serves\nmcpServers: [{}]"); put("home/.claude/agents/c.md", "name: fine\ndescription: d");
  const { opens, shut } = brings(folder, home);
  assert.deepEqual(opens.sort(), ["Skill(mine)", "Skill(own)", "Skill(prune)", "Skill(quotes)", "Skill(ship)", "Skill(tidy)"]);
  assert.deepEqual(shut.sort(), ["Agent(helper)", "Agent(serves)", "Skill(above)", ...[0, 1, 2, 3, 4, 5].map((i) => `Skill(bad${i})`), "Skill(other)", "Skill(twice)"]);
  put("garden/.claude/agents/odd.md", "name: \"\\x68\"\nhooks: {}");
  assert.ok(brings(folder, home).shut.includes("Agent"), "one whose name can't be read closes them all");
});

test("with either, nobody is asked, web pages need the person's own rule, and nothing goes on after the reply", async () => {
  for (const access of ["look", "full"] as const) {
    const { options: o } = await handed({ access });
    assert.deepEqual([o.permissionMode, o.permissionPrompts, o.maxTurns, o.maxBudgetUsd], ["default", "none", 40, 2]);
    assert.ok(!o.allowedTools.some((t: string) => t.startsWith("WebFetch")));
    for (const name of ["AskUserQuestion", "Monitor", "Workflow", "CronCreate", "ScheduleWakeup", "SendMessage"]) assert.ok(o.disallowedTools.includes(name), name);
    assert.equal(o.settings.crossSessionInbound, "refuse", "the person's other Claude sessions can't write into it");
    assert.equal(o.env.CLAUDE_CODE_DISABLE_BACKGROUND_TASKS, "1");
    assert.equal(o.settings.permissions.blockWritesOutsideWorkingDirectories, true);
    assert.equal(o.settings.permissions.blockFileToolReadsOutsideWorkingDirectories, true);
    assert.deepEqual(o.hooks.PreToolUse.map((h: any) => [h.matcher, h.onFailure]), [["WebFetch|mcp__.*", "block"]]);
  }
});

test("only a rule the person saved lets a web page or a tool server through", async () => {
  const saved = (rule: string, source = "userSettings", more = {}) => [{ behavior: "allow", source, rule, ...more }];
  const page = (rule: string, url: unknown) => allowedByRule(saved(rule), "WebFetch", { url });
  for (const [rule, url, yes] of [
    ["WebFetch", "https://a.example", true], ["WebFetch(domain:*)", "https://a.example", true],
    ["WebFetch(domain:a.example)", "https://A.example./x", true], ["WebFetch(domain:a.example)", "https://b.a.example", false],
    ["WebFetch(domain:*.a.example)", "https://c.b.a.example", true], ["WebFetch(domain:*.a.example)", "https://a.example", false],
    ["WebFetch(domain:a.*)", "https://a.org", true], ["WebFetch(domain:a.*)", "https://a.evil.org", false],
    ["WebFetch(domain:a.example)", "https://aXexample", false], ["WebFetch(domain:a.example)", "https://evil.example/?a.example", false],
    ["WebFetch(domain:a.example)", "not an address", false], ["WebFetch(domain:a.example)", undefined, false], ["WebSearch", "https://a.example", false],
  ] as const) assert.equal(page(rule, url), yes, `${rule} ${url}`);
  const tool = (rule: string, name = "mcp__linear__get_issue") => allowedByRule(saved(rule), name, {});
  for (const rule of ["mcp__linear", "mcp__linear__*", "mcp__linear__get_*", "mcp__linear__get_issue"]) assert.ok(tool(rule), rule);
  for (const rule of ["mcp__lin", "mcp__*", "mcp__linear__get", "mcp__other__*", "*", "Bash"]) assert.ok(!tool(rule), rule);
  assert.ok(!allowedByRule(saved("mcp__linear", "command"), "mcp__linear__get_issue", {}), "a skill's own yes doesn't count");
  assert.ok(!allowedByRule(saved("mcp__linear", "projectSettings", { notInEffect: true }), "mcp__linear__get_issue", {}));
  assert.ok(!allowedByRule([{ behavior: "deny", source: "userSettings", rule: "mcp__linear" }], "mcp__linear__get_issue", {}));

  const asked = async (rules: () => Promise<any>, tool_name: string) => folderHooks(rules).PreToolUse[0].hooks[0]({ tool_name, tool_input: {} });
  assert.deepEqual(await asked(async () => [], "mcp__halfwild__todo_add"), {}, "Halfwild's own need no rule");
  assert.deepEqual(await asked(async () => saved("mcp__linear"), "mcp__linear__get_issue"), {});
  for (const none of [async () => [], async () => undefined, async () => { throw new Error("gone"); }]) {
    assert.equal(((await asked(none, "mcp__linear__get_issue")) as any).hookSpecificOutput.permissionDecision, "deny");
  }
});

test("the rules go over stdin, never on the command line, and the folder's own settings can't undo them", async () => {
  const { options: o } = await handed();
  assert.equal(o.settingsDelivery, "initialize");
  assert.deepEqual(o.settings.env, { CLAUDE_CODE_DISABLE_FILE_MENTIONS: "1", CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST: "1", CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: "1" });
});

test("a name the person allowed reaches the folder's tools, and the key still doesn't", async () => {
  process.env.HALFWILD_TEST_LINEAR_KEY = "lin-only-for-this-test";
  try {
    const { options: o } = await handed({ passEnv: ["HALFWILD_TEST_LINEAR_KEY"] });
    assert.equal(o.env.HALFWILD_TEST_LINEAR_KEY, "lin-only-for-this-test");
    // The scrub would empty it. The other setting keeps the key from them on its own (claude-program.test.ts).
    assert.deepEqual(o.settings.env, { CLAUDE_CODE_DISABLE_FILE_MENTIONS: "1", CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST: "1", CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: "0" });
    assert.equal(o.env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB, "0");
  } finally { delete process.env.HALFWILD_TEST_LINEAR_KEY; }
});

test("it stops when Claude says it has more than read only, or signed in some other way", async () => {
  const init = { type: "system", subtype: "init", apiKeySource: "ANTHROPIC_API_KEY", permissionMode: "default", tools: ["Read"], session_id: "s" };
  const playingInit = (given: object, access: "look" | "full" = "look") => async () => {
    const agent = claude({ id: "claude", folder: garden, access }, { key: () => KEY, query: async function* () { yield { ...init, ...given }; yield { type: "result", subtype: "success" }; } });
    for await (const _ of agent.run(turn())) { /* only whether it stops */ }
  };
  await playingInit({})();
  await assert.rejects(playingInit({ tools: ["Read", "Bash"] }), { code: "unsafe", variant: undefined, message: /read only: Bash/ });
  await assert.rejects(playingInit({ permissionMode: "bypassPermissions" }), { code: "unsafe", message: /mode bypassPermissions/ });
  await assert.rejects(playingInit({ apiKeySource: "none" }), { code: "unsafe", variant: "account" });
  await playingInit({ tools: ["Read", "Bash", "Edit"] }, "full")();
});

test("a turn that lost its folder never runs without it", async () => {
  let started = false;
  const agent = claude({ id: "claude", folder: garden }, { key: () => KEY, query: async function* () { started = true; } });
  await assert.rejects(async () => { for await (const _ of agent.run(turn({ folder: undefined }))) { /* nothing comes */ } }, { code: "no_folder" });
  assert.equal(started, false);
});

// MARK: Sessions

test("a session is picked up by its id, and the thread's messages stay home", async () => {
  const first = await handed(), next = await handed({}, { session: "s-1" });
  assert.equal(first.options.resume, undefined);
  assert.match(first.content[0].text, /Earlier/);
  assert.equal(next.options.resume, "s-1");
  assert.equal(next.content[0].text, "hi");
});

test("a session that's gone, or open in Claude on this Mac, starts again; any other failure doesn't", async () => {
  const failing = (given: object, session?: string) => async () => {
    const agent = claude({ id: "claude", folder: garden }, { key: () => KEY, query: async function* () {
      yield { type: "result", subtype: "error_during_execution", is_error: true, errors: [], ...given };
      throw new Error("Claude Code returned an error result");
    } });
    for await (const _ of agent.run(turn({ session }))) { /* only how it ends */ }
  };
  for (const given of [{ startup_failure_reason: "resume_target_not_found" }, { startup_failure_reason: "session_held_by_background" }, { errors: ["No conversation found with session ID: s-1"] }]) {
    await assert.rejects(failing(given, "s-1"), SessionLost);
    await assert.rejects(failing(given), { code: "unknown" }, "with no session there's nothing to lose");
  }
  await assert.rejects(failing({ startup_failure_reason: "config_file_invalid" }, "s-1"), { code: "unknown" });
});

// MARK: The model

test("the model is config.json's, then the folder's, then the person's, then Halfwild's own", async () => {
  const home = temp("halfwild home"), folder = temp("halfwild folder");
  const real = process.env.HOME;
  const write = (root: string, name: string, words: string) => { mkdirSync(join(root, ".claude"), { recursive: true }); writeFileSync(join(root, ".claude", name), words); };
  process.env.HOME = home;
  try {
    const agent = claude({ id: "claude", folder });
    assert.equal(agent.model, DEFAULT_MODEL);
    write(home, "settings.json", '{"model": "opus"}');
    assert.equal(agent.model, "opus");
    write(folder, "settings.json", '{"model": "claude-haiku-5-5"}');
    assert.equal(agent.model, "claude-haiku-5-5");
    write(folder, "settings.local.json", "{ not JSON");
    assert.equal(agent.model, "claude-haiku-5-5", "one that can't be read is passed over");
    assert.equal(claude({ id: "claude", folder, model: "claude-opus-5-5" }).model, "claude-opus-5-5");
    assert.equal((await handed({ folder }, { folder })).options.model, "claude-haiku-5-5", "and that's the one it runs");
    assert.equal(claude({ id: "claude" }).model, DEFAULT_MODEL, "with no folder nobody's settings are read");
  } finally { process.env.HOME = real; }
});

test("the free check asks about a model by its name, and only about the key for one like \"opus\"", async () => {
  const asked: string[] = [];
  const listen = (async (url: any) => { asked.push(String(url)); return new Response("{}"); }) as any;
  for (const model of ["claude-sonnet-5-5[1m]", "opus"]) {
    assert.deepEqual(await claude({ id: "claude", folder: garden, model }, { query: async function* () {}, key: () => KEY, fetch: listen }).check(new AbortController().signal, garden), { ok: true });
  }
  assert.deepEqual(asked, ["https://api.anthropic.com/v1/models/claude-sonnet-5-5", "https://api.anthropic.com/v1/models?limit=1"]);
});

// MARK: What it's doing

test("each of Claude's tools has its line, and a tool server goes by its name", () => {
  const words = (name: string, input = {}) => (stepFor(name, input, []) as any).words;
  assert.deepEqual(["Read", "Grep", "Write", "Bash", "Agent", "ToolSearch"].map((n) => words(n)),
    ["Looking through files", "Looking through files", "Editing a file", "Running a command", "Handing part of it to a helper", "Working"]);
  assert.equal(words("Skill", { skill: "prune" }), "Using the prune skill");
  assert.equal(words("Skill", { skill: 7 }), "Using a skill");
  assert.deepEqual(["mcp__linear__get_issue", "mcp__claude_ai_Google_Drive__search", "mcp__plugin_garden_seed-box__find"].map((n) => words(n)),
    ["Using Linear", "Using Google Drive", "Using Seed-box"]);
});
