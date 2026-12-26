// Codex in a folder: the shared suite through a real child process that plays Codex's messages
// back, then what only Codex has to get right. No key, no Codex and no cost.
//   node --no-warnings --test test/agents/codex.test.ts
//
// The fixtures were made from the types codex app-server publishes. Three words in them are filled
// in here, since they're different each time: {{folder}}, {{profile}} (the name of the limits) and
// {{server}} (the name Halfwild's tools go by).
import { mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import assert from "node:assert/strict";
import { fixture, sleep, temp } from "../helpers.ts";
import { suite, REPLY } from "./suite.ts";
import { fixturePath, standIn } from "./play.ts";
import { codeFor, codex, Hearing, input, KEY_NAME, limits, notOurs, programArgs, PROFILE, refuse, stepFor, threadSettings, type Parts } from "../../agents/codex.ts";
import { READ_TOOLS, readTool } from "../../agents/codex-read.ts";
import { NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import { TOOL_SERVER } from "../../agents/tool-server.ts";
import type { AgentEvent, Turn } from "../../agents/agent.ts";
import type { AgentSettings } from "../../config.ts";

// A test that forgets to name its stand-in finds this, and never the real Codex with the person's sign-in.
process.env.PATH = "/usr/bin:/bin";
process.env.HOME = realpathSync.native(temp("halfwild home"));

const KEY = "sk-proj-only-for-this-test-1234";
const answering = (status: number, body = "{}") => (async () => new Response(body, { status })) as unknown as typeof fetch;
const newFolder = () => realpathSync.native(temp("halfwild garden"));

type Line = Record<string, any>;
/** Codex playing a fixture in this folder. `change` rewrites its lines first. */
function play(name: string, folder: string, change: (lines: Line[]) => Line[] = (l) => l) {
  const text = readFileSync(fixturePath("codex", name), "utf8")
    .replaceAll("{{folder}}", folder).replaceAll("{{profile}}", PROFILE).replaceAll("{{server}}", TOOL_SERVER);
  const lines = change(text.split("\n").filter(Boolean).map((l) => JSON.parse(l)));
  const path = join(temp("halfwild fixture"), `${name}.jsonl`);
  writeFileSync(path, lines.map((l) => JSON.stringify(l)).join("\n"));
  return standIn(path);
}
/** With full nobody asks whether commands are off, so that question and its answer go. */
const forFull = (lines: Line[]) => lines.filter((l, i) => l.on !== "experimentalFeature/list" && lines[i - 1]?.on !== "experimentalFeature/list");
const open = (name: string, folder: string, settings: Partial<AgentSettings> = {}, parts: Parts = {}, change?: (lines: Line[]) => Line[]) => {
  const program = play(name, realpathSync.native(folder), change ?? (settings.access === "full" ? forFull : undefined));
  return { program, agent: codex({ id: "codex", command: program.command, folder, ...settings }, { key: () => KEY, fetch: answering(200), ...parts }) };
};

suite({
  name: "codex",
  codes: ["auth", "billing", "rate_limit", "busy", "model", "offline", "unsafe", "too_long", "cut_off", "refused", "bad_request", "unknown"],
  open(name) {
    const { agent, program } = open(name, newFolder());
    return { agent, asked: () => program.turns("turn/start") };
  },
  folder: {
    onlyFull: ['"extends":":workspace"', '".":"write"', "shell_tool\\\" = true"],
    key: KEY,
    keepsKey: ["shell_environment_policy"],
    open(folder, access) {
      const { agent, program } = open("append", folder, { access });
      return { agent, asked: () => program.turns("turn/start"), given: program.given };
    },
  },
});

const turn = (folder: string, more: Partial<Turn> = {}, message: Partial<Turn["message"]> = {}): Turn => ({
  purpose: "reply", threadId: "messages", turnId: "t", instructions: "Be brief", history: [],
  message: { text: "hi", notes: [], images: [], files: [], ...message }, tools: [], toolServer: { url: "http://127.0.0.1:1/mcp", token: "halfwild_x.y" },
  folder, signal: new AbortController().signal, ...more,
});
const all = async (events: AsyncIterable<AgentEvent>) => { const out: AgentEvent[] = []; for await (const e of events) out.push(e); return out; };

// MARK: The limits

test("look: no commands, the folder and nothing else on the Mac, and never a key or Halfwild's own files", () => {
  const { filesystem, network, ...rest } = limits(true) as any;
  assert.deepEqual(rest, {}, "it builds on nothing wider");
  assert.deepEqual(network, { enabled: false });
  assert.equal(filesystem[":workspace_roots"]["."], "read");
  for (const glob of NEVER_READ) assert.equal(filesystem[":workspace_roots"][glob], "deny");
  for (const path of halfwildFolders()) assert.equal(filesystem[path], "deny");
  for (const f of ["auth.json", ".env"]) assert.equal((limits(false) as any).filesystem[join(process.env.HOME!, ".codex", f)], "deny", "nor, with full, the sign-in saved in Codex");
  assert.ok(!JSON.stringify(filesystem).includes("write") && !filesystem[":root"]);
  assert.ok(programArgs(true).join(" ").includes('"shell_tool" = false'));
});

test("the program is told to use Halfwild's key, keep it from commands, and leave the person's sign-in alone", () => {
  const args = programArgs(true).join("\n");
  assert.match(args, /^app-server\n/);
  assert.match(args, /^cli_auth_credentials_store="ephemeral"$/m);
  assert.match(args, /^shell_environment_policy=\{"inherit" = "core", "ignore_default_excludes" = false\}$/m);
  assert.ok(args.includes(`"env_key" = "${KEY_NAME}"`) && args.includes('"requires_openai_auth" = false'));
  assert.match(KEY_NAME, /KEY/, "a name Codex's own rule leaves out of commands");
  for (const off of ["shell_snapshot", "goals", "memories", "apps", "computer_use", "browser_use", "fast_mode", "unbounded_connection_retries", "multi_agent", "multi_agent_v2"]) assert.ok(args.includes(`"${off}" = false`), off);
  assert.match(args, /^agents\.enabled=false$/m, "a model can't ask for helpers itself");
});

test("each thread carries the limits, never asks, and never names the folder as one to trust", () => {
  const t = threadSettings(turn("/garden"), "/garden", true, { developer_instructions: "Speak like a gardener", web_search: "live" });
  assert.deepEqual([t.permissions, t.approvalPolicy, t.approvalsReviewer, t.modelProvider], [PROFILE, "never", "user", TOOL_SERVER]);
  assert.ok(!("sandbox" in t) && !("cwd" in t));
  assert.deepEqual(t.config.permissions[PROFILE], limits(true));
  assert.match(t.developerInstructions, /^Speak like a gardener\n\nBe brief\n\n# This folder/);
  assert.equal(t.config.web_search, "cached", "a page can't name an address to open");
  assert.equal(threadSettings(turn("/garden"), "/garden", true, { web_search: "disabled" }).config.web_search, "disabled", "off stays off");
  assert.equal(t.config[`mcp_servers.${TOOL_SERVER}`].http_headers.Authorization, "Bearer halfwild_x.y");
  assert.ok(!threadSettings(turn("/garden"), "/garden", false, {}).developerInstructions.includes("read_file"));
});

const good = { activePermissionProfile: { id: PROFILE }, approvalPolicy: "never", modelProvider: TOOL_SERVER, cwd: "/garden", runtimeWorkspaceRoots: ["/garden"] };
test("a thread with other limits, another account or another folder is caught", () => {
  assert.equal(notOurs(good, "/garden"), undefined);
  const wrong = [undefined, {}, { ...good, activePermissionProfile: null }, { ...good, activePermissionProfile: { id: ":danger-full-access" } }, { ...good, approvalPolicy: "on-request" },
    { ...good, approvalPolicy: undefined }, { ...good, modelProvider: "openai" }, { ...good, cwd: "/" }, { ...good, runtimeWorkspaceRoots: ["/garden", "/"] }, { ...good, runtimeWorkspaceRoots: undefined }];
  for (const w of wrong) assert.ok(notOurs(w, "/garden"), JSON.stringify(w));
});

test("nothing is sent to a thread until it's sure: other limits, or commands still on, stop the turn", async () => {
  const on = (lines: Line[]) => lines.map((l) => (l.answer?.data ? { answer: { data: [{ name: "shell_tool", enabled: true }], nextCursor: null } } : l));
  const silent = (lines: Line[]) => lines.map((l) => (l.answer?.data ? { answer: {} } : l));
  const old = (lines: Line[]) => lines.map((l) => (l.answer?.data ? { refuse: { code: -32601, message: "unknown method" } } : l));
  for (const change of [on, silent, old]) {
    const folder = newFolder();
    const { agent, program } = open("append", folder, {}, {}, change);
    await assert.rejects(all(agent.run(turn(folder))), { code: "unsafe" });
    assert.equal(program.turns("turn/start").length, 0);
    agent.close!();
  }
  const folder = newFolder();
  const { agent, program } = open("error-unsafe", folder);
  await assert.rejects(all(agent.run(turn(folder))), { code: "unsafe" });
  assert.equal(program.turns("turn/start").length, 0);
  agent.close!();
});

test("a thread that comes back with other limits is left, and the turn starts a new one", async () => {
  const folder = newFolder();
  const { agent, program } = open("resume", folder, {}, {}, (lines) => lines.map((l, i) => (lines[i - 1]?.on === "thread/resume" ? { answer: { ...l.answer, activePermissionProfile: null } } : l)));
  await all(agent.run(turn(folder)));
  await assert.rejects(all(agent.run(turn(folder, { session: "thr_1" }))), { name: "Error", message: /its limits/ });
  assert.equal(program.turns("turn/start").length, 1);
  agent.close!();
});

test("with full, a path Codex would read as a pattern is refused before it starts", async () => {
  const folder = join(newFolder(), "garden [old]");
  mkdirSync(folder);
  const { agent, program } = open("append", folder, { access: "full" });
  await assert.rejects(all(agent.run(turn(folder))), { code: "unsafe" });
  assert.equal(program.starts().length, 0);
});

test("whatever Codex asks for, the answer is no", async () => {
  assert.deepEqual(refuse("item/commandExecution/requestApproval"), { decision: "decline" });
  assert.deepEqual(refuse("item/fileChange/requestApproval"), { decision: "decline" });
  assert.deepEqual(refuse("item/permissions/requestApproval"), { permissions: {}, scope: "turn" });
  assert.equal((refuse("mcpServer/elicitation/request") as any).action, "decline");
  for (const other of ["account/chatgptAuthTokens/refresh", "attestation/generate", "execCommandApproval", "something/new"]) assert.throws(() => refuse(other), other);

  const folder = newFolder();
  const { agent, program } = open("append", folder, { access: "full" }, {}, (lines) => forFull(lines).flatMap((l) => (l.say?.method === "turn/started"
    ? [l, { ask: { method: "item/commandExecution/requestApproval", params: { threadId: "thr_1", turnId: "turn_1", itemId: "c", command: "rm -rf ." } } }] : [l])));
  await all(agent.run(turn(folder)));
  assert.deepEqual(program.heard().find((m) => m.id === 9001).result, { decision: "decline" });
  agent.close!();
});

// MARK: The key

test("only Codex's own environment has the key, and nothing of the server's", async () => {
  process.env.OPENAI_API_KEY = "sk-proj-from-the-server";
  process.env.LINEAR_ACCESS = "for-linear";
  try {
    const folder = newFolder();
    const { agent, program } = open("append", folder, { passEnv: ["LINEAR_ACCESS"] });
    await all(agent.run(turn(folder)));
    const [{ env, args }] = program.starts();
    assert.equal(env[KEY_NAME], KEY);
    assert.deepEqual([env.OPENAI_API_KEY, env.CODEX_API_KEY, env.LINEAR_ACCESS], [undefined, undefined, "for-linear"]);
    assert.ok(!JSON.stringify([args, program.heard()]).includes(KEY));
    assert.ok(!args.join(" ").includes("halfwild_x.y"), "the tools' token isn't on the command line, where others on the Mac could see it");
    agent.close!();
  } finally { delete process.env.OPENAI_API_KEY; delete process.env.LINEAR_ACCESS; }
});

test("with no key Codex never starts, so its own sign-in is never used", async () => {
  const folder = newFolder();
  const { agent, program } = open("append", folder, {}, { key: () => undefined });
  assert.deepEqual(await agent.check(AbortSignal.timeout(5000)), { ok: false, code: "auth", detail: "no OPENAI_API_KEY", variant: "no_key" });
  await assert.rejects(all(agent.run(turn(folder))), { code: "auth", variant: "no_key" });
  assert.equal(program.starts().length, 0);
});

// MARK: The free check

test("the check: a wrong key, a model OpenAI doesn't have, no internet, and a key that may only answer", async () => {
  const folder = newFolder();
  const check = async (parts: Parts, settings = {}) => {
    const { agent } = open("ready", folder, settings, parts);
    try { return await agent.check(AbortSignal.timeout(5000)); } finally { agent.close!(); }
  };
  const codes: any[] = [];
  for (const status of [401, 404, 429, 503]) codes.push(((await check({ fetch: answering(status) })) as any).code);
  assert.deepEqual(codes, ["auth", "model", "rate_limit", "busy"]);
  assert.deepEqual(await check({ fetch: answering(403, '{"error":{"message":"You have insufficient permissions for this operation. Missing scopes: api.model.read."}}') }), { ok: true });
  assert.deepEqual(await check({ fetch: (async () => { throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ENOTFOUND" } }); }) as any }), { ok: false, code: "offline", detail: "ENOTFOUND" });
  let asked: any;
  await check({ fetch: (async (url: any, init: any) => { asked = { url: String(url), ...init }; return new Response("{}"); }) as any }, { model: "gpt-x" });
  assert.deepEqual([asked.url, asked.method, asked.headers.authorization], ["https://api.openai.com/v1/models/gpt-x", undefined, `Bearer ${KEY}`]);
});

test("the check: no Codex, one that's too old, and no folder", async () => {
  const folder = newFolder();
  const check = (settings: Partial<AgentSettings>) => codex({ id: "codex", folder, ...settings }, { key: () => KEY, fetch: answering(200) }).check(AbortSignal.timeout(5000));
  await assert.rejects(check({ command: "/nowhere/codex" }), { code: "not_installed", variant: undefined });
  const old = play("ready", folder, (lines) => lines.map((l) => JSON.parse(JSON.stringify(l).replace("0.179.0", "0.150.2"))));
  await assert.rejects(check({ command: old.command }), { code: "not_installed", variant: "old" });
  assert.equal(((await check({ folder: null })) as any).code, "no_folder");
});

// MARK: Turns

test("one Codex answers threads side by side, and each hears only its own words", async () => {
  const folder = newFolder();
  // Both threads are open before either is answered, and their words come mixed together.
  const { agent, program } = open("append", folder, {}, {}, (lines) => {
    const start = lines.findIndex((l) => l.on === "turn/start");
    const second = (l: Line) => JSON.parse(JSON.stringify(l).replaceAll("thr_1", "thr_2").replaceAll("turn_1", "turn_2").replaceAll("It opens", "Two opens"));
    const setUp = lines.slice(3, start), said = lines.slice(start + 2);
    return [...lines.slice(0, 3), ...setUp, lines[start], lines[start + 1], ...setUp.map(second), lines[start], second(lines[start + 1]), ...said.flatMap((l) => [l, second(l)])];
  });
  const first = all(agent.run(turn(folder)));
  while (!program.turns("turn/start").length) await sleep(10);
  const [a, b] = await Promise.all([first, all(agent.run(turn(folder, { threadId: "work" })))]);
  const words = (events: AgentEvent[]) => events.map((e) => (e.type === "text" ? e.text : "")).join("");
  assert.deepEqual([words(a), words(b)], [REPLY, REPLY.replace("It opens", "Two opens")]);
  assert.equal(program.starts().length, 1);
  agent.close!();
});

test("Stop while Codex is still getting ready ends at once, and the message is never sent", async () => {
  const folder = newFolder();
  const { agent, program } = open("append", folder, {}, {}, (lines) => lines.flatMap((l) => (l.on === "thread/start" ? [l, { wait: 600 }] : [l])));
  const abort = new AbortController();
  setTimeout(() => abort.abort(), 250);
  const at = Date.now();
  assert.deepEqual(await all(agent.run(turn(folder, { signal: abort.signal }))), []);
  assert.ok(Date.now() - at < 550, "it didn't wait for Codex");
  await sleep(700);
  assert.equal(program.turns("turn/start").length, 0);
  agent.close!();
});

test("with full, a command left running ends with the reply too, before Codex puts the thread away", async () => {
  for (const access of ["full", "look"] as const) {
    const folder = newFolder();
    const { agent, program } = open("append", folder, { access });
    await all(agent.run(turn(folder)));
    await sleep(100);
    const asked = program.heard().map((m) => m.method);
    assert.equal(asked.includes("thread/backgroundTerminals/clean"), access === "full", asked.join(", "));
    agent.close!();
  }
});

test("a helper that starts all the same ends the turn, and Codex with it", async () => {
  for (const item of [{ type: "collabAgentToolCall", tool: "spawnAgent" }, { type: "subAgentActivity", kind: "started" }]) {
    const folder = newFolder();
    const { agent, program } = open("append", folder, {}, {}, (lines) => {
      const at = lines.findIndex((l) => l.on === "turn/start") + 2;
      const helped = [...lines.slice(1, at), { say: { method: "item/started", params: { threadId: "thr_1", turnId: "turn_1", item: { id: "h", ...item } } } }, { wait: 5000 }];
      return [lines[0], ...helped, { next: "start" }, ...helped];
    });
    await assert.rejects(all(agent.run(turn(folder))), { code: "unsafe" });
    await assert.rejects(all(agent.run(turn(folder, { threadId: "next" }))), { code: "unsafe" });
    assert.equal(program.starts().length, 2, "the next turn got a new Codex");
    agent.close!();
  }
});

test("with full, Stop also ends the commands left running", async () => {
  const folder = newFolder();
  const { agent, program } = open("stop", folder, { access: "full" });
  const abort = new AbortController();
  for await (const e of agent.run(turn(folder, { signal: abort.signal }))) if (e.type === "text") abort.abort();
  await sleep(100);
  const asked = program.heard().map((m) => m.method);
  assert.ok(asked.indexOf("turn/interrupt") > 0 && asked.indexOf("thread/backgroundTerminals/clean") > asked.indexOf("turn/interrupt"), asked.join(", "));
  assert.deepEqual(program.heard().find((m) => m.method === "turn/interrupt").params, { threadId: "thr_1", turnId: "turn_1" });
  agent.close!();
});

test("one that won't stop is ended", { timeout: 15_000 }, async () => {
  const folder = newFolder();
  const { agent, program } = open("stop", folder, {}, {}, (lines) => lines.slice(0, lines.findIndex((l) => l.on === "turn/interrupt")));
  const abort = new AbortController();
  const at = Date.now();
  for await (const e of agent.run(turn(folder, { signal: abort.signal }))) if (e.type === "text") abort.abort();
  const took = Date.now() - at;
  assert.ok(took > 3500 && took < 5000, `${took} ms`);
  assert.equal(program.starts().length, 1);
});

test("the person's pictures go inside the message, and a picture sent as a file says its name", () => {
  const sky = join(import.meta.dirname, "..", "fixtures", "sky.png");
  const [words, ...pictures] = input(turn("/garden", {}, {
    images: [{ path: sky, mediaType: "image/png", words: "EXIT 12" }],
    files: [{ name: "map.png", path: sky, kind: "image", mediaType: "image/png" }],
  })) as any[];
  assert.match(words.text, /EXIT 12\n\nPicture 2 is the file "map\.png"\./);
  assert.deepEqual(pictures, Array(2).fill({ type: "image", url: `data:image/png;base64,${fixture("sky.png")}` }));
});

// MARK: Codex's words

function hear(...said: [string, object][]): Promise<AgentEvent[]> {
  const hearing = new Hearing([]);
  hearing.hear("turn/started", { turn: { id: "u" } });
  for (const [method, params] of said) hearing.hear(method, { turnId: "u", ...params });
  hearing.hear("turn/completed", { turn: { id: "u", status: "completed" } });
  return all(hearing.events);
}
const message = (id: string, text: string, phase: string | null): [string, object] => ["item/completed", { item: { type: "agentMessage", id, text, phase } }];

/** What a phone ends up with. */
const shown = (events: AgentEvent[]) => events.reduce((now, e) => (e.type === "text" ? now + e.text : e.type === "say" ? e.text : e.type === "restart" ? "" : now), "");

test("only what Codex means as the answer is kept", async () => {
  assert.equal(shown(await hear(message("1", "Let me see.", "commentary"), message("2", "It's open.", "final_answer"))), "It's open.");
  assert.equal(shown(await hear(message("1", "Let me see.", null), message("2", "It's open.", null))), "It's open.", "with no phase, the last one is the answer");
  assert.equal(shown(await hear(message("1", "It's open.", "partial_answer"), message("2", "Checking parking.", "commentary"), message("3", "Parking is free.", "final_answer"))), "It's open.\n\nParking is free.");
  // turn.ts may keep an opening that's set aside, so a part of the answer is never set aside and said again.
  assert.ok(!(await hear(message("1", "It's open.", "partial_answer"), message("2", "Adding that.", "commentary"), message("3", "Done.", "final_answer"))).some((e) => e.type === "restart"));
  const delta = (d: string): [string, object] => ["item/agentMessage/delta", { itemId: "1", delta: d }];
  assert.equal(shown(await hear(delta("It's "), delta("opne."), message("1", "It's open.", "final_answer"))), "It's open.", "the finished message is the true one");
});

test("an earlier turn's last words are left out", async () => {
  assert.deepEqual(await hear(["item/agentMessage/delta", { turnId: "before", itemId: "0", delta: "old" }], ["turn/completed", { turnId: "before", turn: { id: "before", status: "interrupted" } }], message("1", "New.", null)),
    [{ type: "say", text: "New." }]);
});

test("what it's doing, in Halfwild's words", () => {
  const tools = [{ name: "todo_add", status: "Adding a to-do", group: "To-dos" }] as any;
  const words = (item: object) => (stepFor(item, tools) as any)?.words;
  const command = (...types: string[]) => ({ type: "commandExecution", commandActions: types.map((type) => ({ type, path: "/garden/plan.md" })) });
  assert.deepEqual([
    { type: "webSearch", action: null }, { type: "webSearch", action: { type: "openPage" } }, command("read", "search"), command("read", "unknown"), command(),
    { type: "commandExecution", commandActions: [{ type: "read", path: "/garden/.agents/skills/invoices/SKILL.md" }] },
    { type: "dynamicToolCall", tool: "read_file", arguments: { path: ".agents/skills/invoices/SKILL.md" } }, { type: "dynamicToolCall", tool: "list_files", arguments: {} },
    { type: "fileChange" }, { type: "mcpToolCall", server: TOOL_SERVER, tool: "todo_add" }, { type: "mcpToolCall", server: "linear", tool: "x" },
    { type: "collabAgentToolCall", tool: "spawnAgent" }, { type: "collabAgentToolCall", tool: "wait" }, { type: "reasoning" }, { type: "userMessage" },
  ].map(words), ["Searching the web", "Reading a page", "Looking through files", "Running a command", "Running a command", "Using the invoices skill", "Using the invoices skill",
    "Looking through files", "Editing a file", "Adding a to-do", "Using Linear", "Handing part of it to a helper", undefined, undefined, undefined]);
});

test("every kind of trouble has its code", () => {
  const status = (httpStatusCode: number | null, kind = "responseStreamDisconnected") => ({ message: "", codexErrorInfo: { [kind]: { httpStatusCode } } });
  assert.deepEqual([401, 402, 403, 404, 429, 400, 500, null].map((s) => codeFor(status(s))), ["auth", "billing", "auth", "model", "rate_limit", "bad_request", "busy", "offline"]);
  for (const [info, code] of [["unauthorized", "auth"], ["projectSpendLimitExceeded", "billing"], ["cyberPolicy", "refused"], ["contextWindowExceeded", "too_long"]]) assert.equal(codeFor({ codexErrorInfo: info }), code);
  assert.deepEqual([undefined, null, {}, { codexErrorInfo: { somethingNew: true } }, { codexErrorInfo: { activeTurnNotSteerable: { turnKind: "review" } } }].map((e: any) => codeFor(e)), Array(5).fill("unknown"));
});

// MARK: Reading with look

test("look reads the folder: a list, a file and a search", async () => {
  const folder = newFolder();
  mkdirSync(join(folder, "beds"));
  writeFileSync(join(folder, "beds", "north.md"), "Garlic\nLeeks, planted in May\nKale");
  writeFileSync(join(folder, "photo.bin"), Buffer.from([1, 0, 2]));
  const read = async (name: string, args: object) => (await readTool(folder, name, args)).text;
  assert.equal(await read("list_files", {}), "beds/\nphoto.bin");
  assert.equal(await read("read_file", { path: "beds/north.md" }), "Garlic\nLeeks, planted in May\nKale");
  assert.equal(await read("read_file", { path: join(folder, "beds/north.md"), from_line: 3 }), "Kale", "a full path in the folder is fine");
  assert.equal(await read("search_files", { words: "LEEKS" }), "beds/north.md:2: Leeks, planted in May");
  assert.equal(await read("search_files", { words: "(a+)+$" }), "Nothing holds those words.", "never a pattern, which could hold the server up");
  writeFileSync(join(folder, "long.txt"), Array.from({ length: 1600 }, (_, i) => `line ${i + 1}`).join("\n"));
  assert.match(await read("read_file", { path: "long.txt" }), /line 1500\n\(100 more lines: read on with from_line 1501\)$/);
  assert.equal((await readTool(folder, "read_file", { path: "photo.bin" })).success, false);
  assert.equal((await readTool(folder, "write_file", { path: "x" })).success, false);
});

test("look never reads a key, anything outside the folder, or through a link that leads out", async () => {
  const outside = newFolder(), folder = newFolder();
  writeFileSync(join(outside, "secret.txt"), "the secret");
  for (const name of [".env", ".env.local", ".ENV", "server.PEM", "push.p8"]) writeFileSync(join(folder, name), "the secret");
  mkdirSync(join(folder, ".envs"));
  writeFileSync(join(folder, ".envs", "all.txt"), "the secret");
  symlinkSync(join(outside, "secret.txt"), join(folder, "notes.txt"));
  symlinkSync(outside, join(folder, "more"));
  symlinkSync(join(folder, ".env"), join(folder, "innocent.txt"));
  const paths = [".env", ".env.local", ".ENV", "server.PEM", "push.p8", ".envs/all.txt", "notes.txt", "more", "more/secret.txt", "innocent.txt", "..", `../${outside.split("/").pop()}/secret.txt`,
    join(outside, "secret.txt"), "/etc/passwd", folder + "x", ...halfwildFolders()];
  for (const path of paths) for (const name of ["read_file", "list_files", "search_files"]) {
    const { text, success } = await readTool(folder, name, { path, words: "secret" });
    assert.ok(!text.includes("the secret") && (!success || name !== "read_file"), `${name} ${path}: ${text}`);
  }
  assert.equal((await readTool(folder, "search_files", { words: "secret" })).text, "Nothing holds those words.");
  assert.doesNotMatch((await readTool(folder, "list_files", {})).text, /env|pem|p8/i);
});

test("Codex reaches those tools with look, only during its own turn, and never with full", async () => {
  const ask = { ask: { method: "item/tool/call", params: { threadId: "thr_1", turnId: "turn_1", callId: "c", namespace: null, tool: "read_file", arguments: { path: "plan.md" } } } };
  const asking = (lines: Line[]) => [...lines.flatMap((l) => (l.say?.method === "turn/started" ? [l, ask] : [l])), { wait: 100 }, ask];
  for (const access of ["look", "full"] as const) {
    const folder = newFolder();
    writeFileSync(join(folder, "plan.md"), "Plant garlic");
    const { agent, program } = open("append", folder, { access }, {}, (lines) => asking(access === "full" ? forFull(lines) : lines));
    await all(agent.run(turn(folder)));
    await sleep(250);
    const answers = program.heard().filter((m) => m.id > 9000);
    if (access === "look") assert.deepEqual(answers[0].result, { contentItems: [{ type: "inputText", text: "Plant garlic" }], success: true });
    else assert.ok(answers[0].error);
    assert.ok(answers[1].error, "after the turn there's nothing to read with");
    const { params } = program.heard().find((m) => m.method === "thread/start");
    assert.deepEqual(params.dynamicTools, access === "look" ? READ_TOOLS : undefined);
    agent.close!();
  }
});
