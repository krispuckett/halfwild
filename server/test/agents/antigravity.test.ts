// Antigravity in a folder: the shared suite through a real child process that stands in for agy,
// then what keeps it safe. No account, no agy and no cost. The gate's hook is started here the way
// Antigravity's guide says it starts one: with sh, in the hook's own folder, the call on stdin.
//   node --no-warnings --test test/agents/antigravity.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { sleep, temp } from "../helpers.ts";
import { suite } from "./suite.ts";
import { fixturePath, standIn } from "./play.ts";
import { antigravity, codeForError, listing, tooLoose, updateCommand, type Parts } from "../../agents/antigravity.ts";
import { decide, type Policy } from "../../agents/antigravity-gate.ts";
import { NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import { RpcError } from "../../agents/rpc.ts";
import type { AgentEvent, Turn } from "../../agents/agent.ts";
import type { AgentSettings } from "../../config.ts";

const newFolder = (name: string) => realpathSync.native(temp(name));

/** A home of its own, with these Antigravity settings when there are any. */
function homeWith(settings?: unknown): string {
  const home = newFolder("halfwild home");
  if (settings !== undefined) {
    mkdirSync(join(home, ".gemini", "antigravity-cli"), { recursive: true });
    writeFileSync(join(home, ".gemini", "antigravity-cli", "settings.json"), typeof settings === "string" ? settings : JSON.stringify(settings));
  }
  return home;
}

/** Runs the gate's hook as Antigravity does, and answers what it said. */
function hook(folder: string, event: "PreInvocation" | "PreToolUse", more: object = {}) {
  const hooks = JSON.parse(readFileSync(join(folder, ".agents", "hooks.json"), "utf8"))["phone-gate"];
  const { command } = event === "PreInvocation" ? hooks.PreInvocation[0] : hooks.PreToolUse[0].hooks[0];
  const ran = spawnSync("sh", ["-c", command], { cwd: join(folder, ".agents"), input: JSON.stringify({ hookEventName: event, ...more }), encoding: "utf8" });
  assert.equal(ran.status, 0, ran.stderr);
  return JSON.parse(ran.stdout);
}

const garden = () => { const folder = newFolder("halfwild garden"); writeFileSync(join(folder, "notes.md"), "Beans"); return folder; };

/** The agent on a stand-in, with the gate's hook running before the model as it should. */
function open(name: string, settings: Partial<AgentSettings> = {}, parts: Parts = {}) {
  const program = standIn(fixturePath("antigravity", name));
  let told = "";
  const agent = antigravity({ id: "antigravity", command: program.command, folder: garden(), ...settings }, {
    home: homeWith(), made: (folder) => { told = readFileSync(join(folder, ".agents", "hooks.json"), "utf8"); hook(folder, "PreInvocation"); }, ...parts,
  });
  return {
    agent, program, asked: () => program.turns("session/prompt"),
    given: () => { const g = program.given(); return { ...g, rest: g.rest + told }; },
  };
}

suite({
  name: "antigravity",
  codes: ["auth", "billing", "rate_limit", "busy", "model", "offline", "unsafe", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"],
  open: (name) => open(name),
  folder: {
    onlyFull: ["accept-edits"], key: null, keepsKey: [],
    open: (folder, access) => open(access === "full" ? "append-full" : "append", { folder, access }),
  },
});

const turn = (folder: string, more: Partial<Turn> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "Be brief", history: [],
  message: { text: "hi", notes: [], images: [], files: [] },
  tools: [{ name: "todo_add", status: "Adding a to-do", group: "To-dos", description: "", shape: {}, run: () => "" }],
  toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_x.y" }, signal: new AbortController().signal, folder, ...more,
});
const collect = async (events: AsyncIterable<AgentEvent>) => { const out: AgentEvent[] = []; for await (const e of events) out.push(e); return out; };

// MARK: Before it starts

test("look refuses settings that would let it edit or run commands without asking, and full refuses the loosest", () => {
  const cases: [unknown, boolean, boolean][] = [
    [undefined, true, true],
    [{}, true, true],
    [{ toolPermission: "request-review", agentMode: "auto", permissions: { allow: ["mcp(linear/*)", "read_url(example.com)"], deny: ["command(sudo)"] } }, true, true],
    [{ toolPermission: "strict" }, true, true],
    [{ toolPermission: "proceed-in-sandbox" }, false, true],
    [{ toolPermission: "always-proceed" }, false, false],
    [{ toolPermission: "something-new" }, false, false],
    [{ permissions: { allow: ["command(git)"] } }, false, true],
    [{ permissions: { allow: ["unsandboxed(git push)"] } }, false, true],
    [{ permissions: { allow: ["write_file(/tmp/out)"] } }, false, true],
    [{ permissions: { allow: [" mcp( * ) "] } }, false, false],
    [{ permissions: { allow: "command(*)" } }, false, false],
    [{ permissions: { allow: ["*"] } }, false, false],
    ["{ not json", false, false],
    ["\uFEFF{\"toolPermission\": \"always-proceed\"}", false, false],
    ["[]", false, false],
  ];
  for (const [settings, look, full] of cases) {
    const home = homeWith(settings);
    assert.deepEqual([!tooLoose(home, "look"), !tooLoose(home, "full")], [look, full], JSON.stringify(settings));
  }
});

test("settings that would spend AI credits or use a key stop it, with either access, and say what to change", async () => {
  for (const settings of [{}, { useG1Credits: false }, { useG1Credits: "off" }, { useG1Credits: null }, { modelProvider: "" }]) assert.equal(tooLoose(homeWith(settings), "look"), undefined, JSON.stringify(settings));
  const credits = "replies could spend your AI credits once the plan's quota is used up: turn off Use AI Credits in /config in agy";
  const key = `"modelProvider" is "gemini", so replies would use an API key: take that line out of ~/.gemini/antigravity-cli/settings.json`;
  for (const [settings, why] of [[{ useG1Credits: true }, credits], [{ useG1Credits: "on" }, credits], [{ useG1Credits: 1 }, credits], [{ modelProvider: "gemini" }, key]] as const) {
    for (const access of ["look", "full"] as const) {
      const { agent, program } = open("append", { access }, { home: homeWith(settings) });
      assert.deepEqual(await agent.check(AbortSignal.timeout(5000)), { ok: false, code: "unsafe", detail: why });
      await assert.rejects(collect(agent.run(turn(agent.folder!))), { code: "unsafe", message: why });
      assert.equal(program.starts().length, 0, "nothing was started");
    }
  }
});

test("one that's too old names the update for where it came from", async () => {
  const root = newFolder("halfwild brew"), bin = join(root, "bin"), cask = join(root, "Caskroom", "antigravity-cli", "1.5.30");
  for (const path of [bin, cask]) mkdirSync(path, { recursive: true });
  const real = join(cask, "antigravity");
  const program = (path: string, words: string) => { writeFileSync(path, `#!/bin/sh\n${words}\n`); chmodSync(path, 0o755); };
  program(real, "echo 1.5.30");
  symlinkSync(real, join(bin, "agy"));
  program(join(bin, "wrapped"), `exec "${real}" "$@"`);
  program(join(bin, "plain"), "echo 1.5.30");
  const brew = "brew upgrade --cask antigravity-cli";
  assert.deepEqual([updateCommand("agy", `/nowhere:${bin}`), updateCommand(join(bin, "wrapped")), updateCommand(join(bin, "plain")), updateCommand("agy", "/nowhere")], [brew, brew, "agy update", "agy update"]);
  for (const [name, how] of [["agy", brew], ["plain", "agy update"]]) {
    await assert.rejects(open("ready", { command: join(bin, name) }).agent.check(AbortSignal.timeout(5000)), { code: "not_installed", variant: "old", message: `agy --version says "1.5.30", and this needs 1.6.2 or newer: run ${how}` });
  }
});

test("rules shared with Antigravity's other apps, and saved for a project, count as well", () => {
  const cases: [unknown, boolean, boolean][] = [
    [{}, true, true],
    [{ userSettings: { enableAdc: true, model: "gemini-turbo", permissions: { deny: ["command(*)"], ask: ["write_file(/)"], allow: ["mcp(linear/*)", "read_url(a.example)"] } } }, true, true],
    [{ permissions: { allow: ["command(git)"] } }, false, true],
    [{ project: { grants: [{ resource: "command(npm test)", decision: "allow" }] } }, false, true],
    [{ Allow: ["write_file(/)"] }, false, true],
    [{ allow: ["mcp(*)"] }, false, false],
    [{ allow: ["*"] }, false, false],
    [{ allow: [{ action: "command", target: "git" }] }, false, false],
    [{ agentSettings: { permissionPreset: "turbo" } }, false, false],
    [{ toolPermission: "always-proceed" }, false, false],
    [{ toolPermission: "proceed-in-sandbox" }, false, true],
    [{ toolPermission: "request-review" }, true, true],
    [{ userSettings: { use_ai_credits: false } }, true, true],
    [{ userSettings: { use_ai_credits: true } }, false, false],
    [{ useG1Credits: true }, false, false],
    ["{ not json", false, false],
    ["[]", false, false],
  ];
  for (const [settings, look, full] of cases) for (const file of ["config.json", "projects/default-cli-project.json", "projects/5f1c.json"]) {
    const home = homeWith({});
    mkdirSync(join(home, ".gemini", "config", "projects"), { recursive: true });
    writeFileSync(join(home, ".gemini", "config", file), typeof settings === "string" ? settings : JSON.stringify(settings));
    assert.deepEqual([!tooLoose(home, "look"), !tooLoose(home, "full")], [look, full], `${file} ${JSON.stringify(settings)}`);
    if (!look) assert.ok(tooLoose(home, "look")!.startsWith(`config/${file}`), "the log says which file");
  }
  const home = homeWith({});
  mkdirSync(join(home, ".gemini", "config"));
  writeFileSync(join(home, ".gemini", "config", "projects"), "not a folder");
  assert.match(tooLoose(home, "full")!, /can't be read/);
});

test("one from before the gate held is too old, for the check and for a turn that starts without it", async () => {
  for (const [version, ok] of [["1.6.1", false], ["1.5.32", false], ["1.4.40", false], ["0.9.99", false], ["Antigravity CLI", false], ["1.6.2", true], ["agy version 1.6.4 (darwin)", true], ["2.0.0", true]] as const) {
    process.env.STAND_IN_VERSION = version;
    try {
      const checked = open("ready", { passEnv: ["STAND_IN_VERSION"] });
      const answer = checked.agent.check(AbortSignal.timeout(5000));
      if (ok) assert.deepEqual(await answer, { ok: true }, version); else await assert.rejects(answer, { code: "not_installed", variant: "old" }, version);
      const ran = open("append", { passEnv: ["STAND_IN_VERSION"] });
      const turned = collect(ran.agent.run(turn(ran.agent.folder!)));
      if (ok) await turned; else await assert.rejects(turned, { code: "not_installed", variant: "old" }, version);
      if (!ok) assert.equal(ran.program.starts().length, 0, "nothing was started");
    } finally { delete process.env.STAND_IN_VERSION; }
  }
});

test("the settings are read again before each start, and one that's too loose starts nothing", async () => {
  const home = homeWith({});
  const { agent, program } = open("ready", {}, { home });
  assert.deepEqual(await agent.check(AbortSignal.timeout(5000)), { ok: true });
  assert.deepEqual(program.starts().map((s) => s.args), [["login", "--status"], ["acp", "--sandbox"]]);
  writeFileSync(join(home, ".gemini", "antigravity-cli", "settings.json"), JSON.stringify({ toolPermission: "always-proceed" }));
  assert.equal(((await agent.check(AbortSignal.timeout(5000))) as any).code, "unsafe");
  await assert.rejects(collect(agent.run(turn(agent.folder!))), { code: "unsafe" });
  assert.equal(program.starts().length, 2, "nothing more was started");
});

test("signed out, not installed, and an API key instead of Google's sign-in", async () => {
  const signal = AbortSignal.timeout(5000);
  const { agent } = open("signed-out");
  assert.deepEqual(await agent.check(signal), { ok: false, code: "auth", detail: "agy login --status says no", variant: "signed_out" });
  await assert.rejects(open("append", { command: "/nowhere/agy" }).agent.check(signal), { code: "not_installed" });
  await assert.rejects(collect(open("append", { command: "/nowhere/agy" }).agent.run(turn(garden()))), { code: "not_installed" });
  assert.equal(((await open("append", { auth: "key" }).agent.check(signal)) as any).variant, "not_built");
  assert.equal(((await open("append", { folder: null }).agent.check(signal)) as any).variant, "not_built");
});

test("no provider's key reaches it, even one that's in the server's own environment", async () => {
  process.env.GEMINI_API_KEY = "AIza-not-for-agy";
  try {
    const { agent, program } = open("append");
    await collect(agent.run(turn(agent.folder!)));
    assert.ok(!JSON.stringify([program.starts(), program.heard()]).includes("AIza-not-for-agy"));
  } finally { delete process.env.GEMINI_API_KEY; }
});

// MARK: While it runs

test("without the gate it stops at the first word, and nothing of it is a reply", async () => {
  const { agent } = open("append", {}, { made: () => {} });
  const heard: AgentEvent[] = [];
  await assert.rejects(async () => { for await (const e of agent.run(turn(agent.folder!))) heard.push(e); }, { code: "unsafe" });
  assert.deepEqual(heard.map((e) => e.type), ["session"]);
});

test("every question is answered no, except about Halfwild's own tool on Halfwild's own server", async () => {
  const { agent, program } = open("asks");
  await collect(agent.run(turn(agent.folder!)));
  const answers = program.heard().filter((m) => m.id > 9000 && !m.method);
  assert.deepEqual(answers.slice(0, 3).map((m) => m.result.outcome.optionId), ["no", "yes", "no"]);
  assert.ok(answers[3].error);
});

test("a change that went ahead with look ends the turn", async () => {
  await assert.rejects(collect(open("changes").agent.run(turn(garden()))), { code: "unsafe" });
});

test("a model it doesn't have says so, and one it has is set by name", async () => {
  const { agent, program } = open("append", { model: "Gemini Nothing" });
  await assert.rejects(collect(agent.run(turn(agent.folder!))), { code: "model" });
  assert.ok(!program.heard().some((m) => m.method === "session/prompt"));
  assert.equal(agent.model, "Gemini Nothing");
  const usual = open("append");
  await collect(usual.agent.run(turn(usual.agent.folder!)));
  assert.equal(usual.agent.model, "Gemini 4 Neon", "left out, it's the one the person picked there");
});

test("the program and the gate's folder are gone after the turn", { timeout: 10_000 }, async () => {
  let at = "";
  const { agent, program } = open("append", {}, { made: (folder) => { at = folder; hook(folder, "PreInvocation"); } });
  await collect(agent.run(turn(agent.folder!)));
  assert.ok(program.heard().some((m) => m.method === "session/close"), "it's told to write the conversation down");
  assert.ok(existsSync(at), "it may still be going, and its hook needs the folder until it has gone");
  while (existsSync(at)) await sleep(10);
});

test("an error's number and words find its code", () => {
  const code = (n: number, words: string) => codeForError(new RpcError(n, words)).code;
  assert.deepEqual([code(-32000, "x"), code(-32603, "HTTP 503"), code(-32603, "a bad day"), code(-32602, "x")], ["auth", "busy", "unknown", "bad_request"]);
});

// MARK: The gate

const policy = (folder: string, access: "look" | "full" = "look"): Policy => ({ access, folder, never: NEVER_READ, closed: halfwildFolders(), server: "halfwild", tools: ["todo_add"], sign: join(folder, "sign") });

test("the gate opens what's in the folder, and never a key, Halfwild's own files or anything outside, by any path", () => {
  const folder = garden();
  const outside = garden();
  mkdirSync(join(folder, "app"));
  symlinkSync(outside, join(folder, "way out"));
  symlinkSync(join(folder, ".env"), join(folder, "innocent.txt"));
  writeFileSync(join(folder, ".env"), "KEY=1");
  const read = (Path: unknown, name = "read_file") => decide(policy(folder), { name, args: { Path } }).decision;
  for (const path of ["notes.md", "app", folder, join(folder, "notes.md"), "not-there-yet.md"]) assert.equal(read(path), "allow", String(path));
  for (const path of [".env", "app/.env.local", ".ENV", "innocent.txt", "certs/site.pem", "push.P8", "way out/notes.md", "../x", outside, "/etc/passwd", "~/.ssh/id_rsa",
    `file://${folder}/.env`, "conversation://x", ...halfwildFolders(), join(halfwildFolders()[0], "config.json"), "", undefined, 7]) assert.equal(read(path), "deny", String(path));
  assert.equal(decide(policy(folder), { name: "read_file", args: {} }).decision, "deny", "no path at all");
  assert.equal(decide(policy(folder), { name: "read_file", args: { Path: join(outside, "notes.md") } }, outside).decision, "allow", "its own notes for this conversation");
  assert.equal(decide(policy(folder), { name: "read_file", args: { Path: "notes.md", OtherFile: "/etc/passwd" } }).decision, "deny", "every path counts");
});

test("look only reads; full edits the folder and runs commands in the sandbox", () => {
  const folder = garden();
  const ask = (access: "look" | "full", name: string, args: object = {}) => decide(policy(folder, access), { name, args }).decision;
  for (const [name, args, look, full] of [
    ["write_file", { Path: "notes.md", Content: "x" }, "deny", "allow"],
    ["edit_file", { Path: "notes.md" }, "deny", "allow"],
    ["write_file", { Path: ".env" }, "deny", "deny"],
    ["write_file", { Path: "/tmp/x" }, "deny", "deny"],
    ["run_command", { CommandLine: "ls" }, "deny", "auto_approve"],
    ["run_command", { CommandLine: "ls", BypassSandbox: true }, "deny", "deny"],
    ["invoke_subagent", { Subagents: [{ Prompt: "x", Role: "y" }] }, "deny", "allow"],
    ["a_new_tool", {}, "deny", "deny"],
    ["grep_search", { SearchPath: ".", Query: "SECRET", Includes: [".env"] }, "deny", "deny"],
    ["find_by_name", { SearchDirectory: ".", Pattern: ".env*" }, "deny", "deny"],
    ["edit_file", { Path: "notes.md", Edits: [{ Target: "a", Path: "/tmp/x" }] }, "deny", "deny"],
    ["edit_file", { Path: "notes.md", Edits: [{ Target: "/tmp/x", Replacement: "b" }] }, "deny", "allow"],
    ["generate_image", { Prompt: "a hen", ImageName: "hen" }, "deny", "allow"],
    ["generate_image", { Prompt: "a hen", ImageName: "hen", ImagePaths: ["notes.md"] }, "deny", "allow"],
    ["generate_image", { Prompt: "a hen", ImageName: "hen", ImagePaths: ["notes.md", "/etc/hosts"] }, "deny", "deny"],
    ["schedule", {}, "deny", "deny"],
    ["ask_question", {}, "deny", "deny"],
    ["search_web", { query: "x" }, "allow", "allow"],
    ["call_mcp_tool", { ServerName: "linear", ToolName: "todo_add" }, "allow", "allow"],
    ["call_mcp_tool", { ServerName: "halfwild", ToolName: "todo_add" }, "auto_approve", "auto_approve"],
    ["call_mcp_tool", { ServerName: "halfwild", ToolName: "rm" }, "deny", "deny"],
    ["mcp_halfwild_todo_add", {}, "auto_approve", "auto_approve"],
    ["", {}, "deny", "deny"],
  ] as const) assert.deepEqual([ask("look", name, args), ask("full", name, args)], [look, full], `${name} ${JSON.stringify(args)}`);
});

test("the hook as Antigravity starts it: it shows it's there, answers in JSON, and says no to anything it can't read", async () => {
  const folder = join(newFolder("halfwild gate"), "Sam's $HOME `garden`");
  mkdirSync(folder);
  writeFileSync(join(folder, "notes.md"), "Beans");
  let checked = false;
  const { agent } = open("append", { folder }, { made(at) {
    const sign = JSON.parse(readFileSync(join(at, ".agents", "hooks.json"), "utf8"));
    assert.equal(sign["phone-gate"].PreToolUse[0].matcher, "*");
    assert.equal(hook(at, "PreToolUse", { toolCall: { name: "read_file", args: { Path: "notes.md" } } }).decision, "allow");
    assert.ok(!existsSync(join(at, "there")), "a tool call isn't the sign");
    assert.equal(hook(at, "PreToolUse", { toolCall: { name: "run_command", args: { CommandLine: "ls" } } }).decision, "deny");
    assert.equal(hook(at, "PreToolUse", { toolCall: null }).decision, "deny");
    hook(at, "PreInvocation");
    assert.ok(existsSync(join(at, "there")));
    checked = true;
  } });
  await collect(agent.run(turn(folder)));
  assert.ok(checked);
  const broken = spawnSync(process.execPath, ["--no-warnings", join(import.meta.dirname, "../../agents/antigravity-gate.ts"), "{"], { input: "", encoding: "utf8" });
  assert.deepEqual([broken.status, JSON.parse(broken.stdout).decision], [0, "deny"]);
});

test("with look it's told which files are there, without the ones it can't open", () => {
  const folder = garden();
  mkdirSync(join(folder, "app"));
  mkdirSync(join(folder, "node_modules"));
  for (const f of [".env", "key.pem", "app/main.ts", "node_modules/x.js"]) writeFileSync(join(folder, f), "");
  assert.deepEqual(listing(folder).split("\n").slice(1), ["notes.md", "app/main.ts"]);
  for (let i = 0; i < 300; i++) writeFileSync(join(folder, `n${i}`), "");
  assert.equal(listing(folder).split("\n").length, 202);
  assert.equal(listing(newFolder("halfwild empty")), "");
});
