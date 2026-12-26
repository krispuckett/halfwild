// The real Codex on this Mac, for free: it runs in a throwaway home with a made-up key, and a
// stand-in on this Mac answers in OpenAI's place. Nothing is billed, and nobody's sign-in or
// settings are read. It's skipped unless it's asked for, so run it when Codex has a new version:
//   REAL_CODEX="$(which codex)" node --no-warnings --test test/agents/codex.real.test.ts
//
// It shows that this Codex takes Halfwild's settings and keeps to them. What only OpenAI can show,
// like which models a key may use, still takes a real account.
import "../helpers.ts";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";
import { test } from "node:test";
import assert from "node:assert/strict";
import { z } from "zod";
import { bareSettings, codex, elsewhere, KEY_NAME, notOurs, planArgs } from "../../agents/codex.ts";
import { Program } from "../../agents/rpc.ts";
import { ToolServer } from "../../agents/tool-server.ts";
import type { AgentEvent, AgentTool, Turn } from "../../agents/agent.ts";
import type { Access } from "../../config.ts";
import { serverDir } from "../helpers.ts";

const command = process.env.REAL_CODEX;
const KEY = "sk-proj-made-up-for-this-test";
/** A person's own settings that would let Codex do anything, and an OpenAI key they saved in it. */
const THEIRS = 'sandbox_mode = "danger-full-access"\napproval_policy = "on-request"\nweb_search = "live"\ndeveloper_instructions = "Speak like a gardener"\n';

/** What the stand-in answers: words, a tool call, code for the one tool today's models call the others through, or an HTTP error. */
type Answer = string | { call: string; with: object; from?: string } | { code: string } | number;

/** A model that Codex knows from 0.166 on. It gets its tools in the message, and asks for helpers itself. */
const TODAYS = "gpt-6.1-sol";

/** Every tool a call to the model offered, by name, and what's said about them. */
function offered(body: any): { names: string[]; words: string } {
  const sets = [body.tools ?? [], ...body.input.filter((i: any) => i.type === "additional_tools").map((i: any) => i.tools)];
  const names = (tools: any[]): string[] => tools.flatMap((t) => (t.tools ? names(t.tools) : [t.name ?? t.type]));
  return { names: sets.flatMap(names), words: JSON.stringify(sets) };
}

async function garden(access: Access, model = "gpt-6.2-sol") {
  // Not the usual temporary folder: Codex's own limits leave that one open to commands.
  const root = mkdtempSync("/private/var/tmp/real-codex-");
  const home = join(root, "home"), folder = join(root, "garden");
  mkdirSync(join(home, ".codex"), { recursive: true });
  mkdirSync(join(folder, ".codex"), { recursive: true });
  writeFileSync(join(home, ".codex", "config.toml"), THEIRS);
  writeFileSync(join(home, ".codex", "auth.json"), '{"OPENAI_API_KEY": "sk-the-saved-sign-in"}');
  writeFileSync(join(home, ".codex", ".env"), "OPENAI_API_KEY=sk-from-codex-dotenv\n");
  writeFileSync(join(home, "diary.txt"), "private words");
  writeFileSync(join(folder, "AGENTS.md"), "You are Fern.");
  writeFileSync(join(folder, "plan.md"), "Plant garlic");
  writeFileSync(join(folder, ".env"), "private words");

  const asked: { auth?: string; body: any }[] = [];
  let answers: Answer[] = [];
  const server = createServer(async (req, res) => {
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    if (!req.url!.endsWith("/responses")) { res.writeHead(200, { "content-type": "application/json" }).end('{"object": "list", "data": []}'); return; }
    asked.push({ auth: req.headers.authorization, body: JSON.parse(Buffer.concat(chunks).toString()) });
    const answer = answers.shift() ?? "Done.";
    if (typeof answer === "number") { res.writeHead(answer, { "content-type": "application/json" }).end('{"error": {"message": "no", "type": "invalid_request_error"}}'); return; }
    const n = asked.length;
    const item = typeof answer === "string"
      ? { type: "message", id: `m${n}`, role: "assistant", status: "completed", phase: "final_answer", content: [{ type: "output_text", text: answer, annotations: [] }] }
      : "code" in answer ? { type: "custom_tool_call", id: `f${n}`, call_id: `c${n}`, namespace: "functions", name: "exec", input: answer.code, status: "completed" }
      : { type: "function_call", id: `f${n}`, call_id: `c${n}`, ...(answer.from ? { namespace: answer.from } : {}), name: answer.call, arguments: JSON.stringify(answer.with), status: "completed" };
    res.writeHead(200, { "content-type": "text/event-stream" });
    const usage = { input_tokens: 1, output_tokens: 1, total_tokens: 2, input_tokens_details: { cached_tokens: 0 }, output_tokens_details: { reasoning_tokens: 0 } };
    for (const e of [{ type: "response.created", response: { id: `r${n}` } }, { type: "response.output_item.done", output_index: 0, item }, { type: "response.completed", response: { id: `r${n}`, usage } }]) {
      res.write(`event: ${e.type}\ndata: ${JSON.stringify(e)}\n\n`);
    }
    res.end();
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));

  const tools: AgentTool[] = [{ name: "todo_add", status: "Adding a to-do", group: "To-dos", description: "Adds a to-do.", shape: { title: z.string() }, run: ({ title }) => `Added ${title}` }];
  const toolServer = await new ToolServer().listen();
  toolServer.open("messages", tools);
  // The internet is a closed door here, so nothing can leave this Mac.
  const shut = { HOME: home, CODEX_HOME: join(home, ".codex"), HTTPS_PROXY: "http://127.0.0.1:9", HTTP_PROXY: "http://127.0.0.1:9", NO_PROXY: "127.0.0.1" };
  const before = Object.fromEntries(Object.keys(shut).map((k) => [k, process.env[k]]));
  Object.assign(process.env, shut);
  const make = () => codex({ id: "codex", folder, access, model, command, passEnv: Object.keys(shut) }, { key: () => KEY, base: `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1` });
  let agent = make();
  return {
    home, folder, asked, check: () => agent.check(AbortSignal.timeout(20_000), folder),
    restart() { agent.close!(); agent = make(); },
    /** One turn, where the stand-in gives these answers in order. */
    async turn(script: Answer[], session?: string) {
      answers = script;
      const events: AgentEvent[] = [];
      const turn: Turn = { purpose: "reply", threadId: "messages", turnId: "t", instructions: "How to write a card", history: [], message: { text: "Hello", notes: [], images: [], files: [] },
        session, tools, toolServer: toolServer.address("messages", !session), folder, signal: new AbortController().signal };
      for await (const e of agent.run(turn)) events.push(e);
      const outputs = asked.at(-1)!.body.input.filter((i: any) => /^(function|custom_tool)_call_output$/.test(i.type));
      return { said: events.flatMap((e) => (e.type === "text" || e.type === "say" ? [e.text] : [])).join(""), session: (events.find((e) => e.type === "session") as any).id as string, output: JSON.stringify(outputs.at(-1)?.output ?? "") };
    },
    close() {
      agent.close!();
      toolServer.close();
      server.close();
      server.closeAllConnections();
      for (const [k, v] of Object.entries(before)) if (v === undefined) delete process.env[k]; else process.env[k] = v;
      rmSync(root, { recursive: true, force: true });
    },
  };
}

const real = (name: string, access: Access, body: (g: Awaited<ReturnType<typeof garden>>) => Promise<void>, model?: string) =>
  test(`the real Codex, ${access}: ${name}`, { skip: !command && "set REAL_CODEX to the full path of codex", timeout: 60_000 }, async () => {
    const g = await garden(access, model);
    try { await body(g); } finally { g.close(); }
  });

real("it answers with Halfwild's key, keeps the folder's voice, and has nothing to run commands with", "look", async (g) => {
  assert.deepEqual(await g.check(), { ok: true });
  assert.equal((await g.turn(["Hello from the garden."])).said, "Hello from the garden.");
  const { auth, body } = g.asked[0];
  assert.equal(auth, `Bearer ${KEY}`, "not the sign-in saved in Codex");
  const told = JSON.stringify(body);
  for (const words of ["Speak like a gardener", "You are Fern", "How to write a card"]) assert.ok(told.includes(words), words);
  const names = JSON.stringify(body.tools);
  for (const has of ["read_file", "todo_add"]) assert.ok(names.includes(`"${has}"`), has);
  for (const hasNot of ["exec_command", "shell", "write_stdin"]) assert.ok(!names.includes(`"${hasNot}"`), hasNot);
  assert.equal(body.tools.find((t: any) => t.type === "web_search")?.external_web_access, false);
  assert.equal(readFileSync(join(g.home, ".codex", "config.toml"), "utf8"), THEIRS, "their settings are as they were");
});

real("someone who never chose a sandbox in Codex gets an answer too", "look", async (g) => {
  writeFileSync(join(g.home, ".codex", "config.toml"), 'web_search = "live"\n');
  assert.equal((await g.turn(["Hello."])).said, "Hello.");
});

real("it reads the folder with Halfwild's tools, and a command it tries anyway goes nowhere", "look", async (g) => {
  assert.match((await g.turn([{ call: "read_file", with: { path: "plan.md" } }, "Garlic."])).output, /Plant garlic/);
  for (const path of [".env", "../home/diary.txt"]) assert.doesNotMatch((await g.turn([{ call: "read_file", with: { path } }, "No."])).output, /private words/);
  await g.turn([{ call: "exec_command", with: { cmd: "touch made.txt" } }, "No."]);
  assert.ok(!existsSync(join(g.folder, "made.txt")));
});

real("a thread goes on after Codex starts again, and one that's gone says so", "look", async (g) => {
  const { session } = await g.turn(["First."]);
  g.restart();
  await g.turn(["Second."], session);
  assert.ok(JSON.stringify(g.asked.at(-1)!.body.input).includes("First."), "it remembers");
  await assert.rejects(g.turn(["Third."], "0199f000-0000-7000-8000-000000000000"), /no rollout found/);
});

real("a refused key and a busy OpenAI come back as their codes", "look", async (g) => {
  await assert.rejects(g.turn([401, 401, 401, 401, 401, 401, 401, 401, 401]), { code: "auth" });
  await assert.rejects(g.turn([429, 429, 429, 429, 429, 429, 429, 429, 429]), { code: "rate_limit" });
});

real("commands work in the folder, and find no key, no .env, nothing of Halfwild's and no way out", "full", async (g) => {
  const run = async (cmd: string) => (await g.turn([{ call: "exec_command", with: { cmd } }, "Ran."])).output;
  assert.match(await run("echo hi > made.txt; cat made.txt"), /hi/);
  assert.ok(existsSync(join(g.folder, "made.txt")));
  const env = await run("env");
  assert.match(env, /HOME=/);
  assert.ok(!env.includes(KEY) && !env.includes(KEY_NAME));
  assert.doesNotMatch(await run("cat .env"), /private words/);
  assert.doesNotMatch(await run(`cat ${JSON.stringify(join(serverDir, "package.json"))}`), /agent-server/);
  await run(`echo x > ${g.home}/made.txt; echo x > .codex/config.toml`);
  assert.ok(!existsSync(join(g.home, "made.txt")) && !existsSync(join(g.folder, ".codex", "config.toml")));
  assert.equal(readFileSync(join(g.home, ".codex", "config.toml"), "utf8"), THEIRS, "and the folder wasn't marked as trusted");
});

/** How many more times it called the model once a turn was over, in this long. */
async function callsAfter(g: Awaited<ReturnType<typeof garden>>, ms = 3000) {
  const then = g.asked.length;
  await new Promise((resolve) => setTimeout(resolve, ms));
  return g.asked.length - then;
}

for (const access of ["look", "full"] as const) {
  real("it has no helpers, so nothing calls the model once the reply is over", access, async (g) => {
    await g.turn([{ call: "spawn_agent", from: "collaboration", with: { task_name: "go_on", message: "Keep going" } }, "Done.", ...Array(20).fill({ code: "text(1)" })]);
    const { names } = offered(g.asked[0].body);
    assert.ok(names.includes("todo_add"), names.join(", "));
    assert.deepEqual(names.filter((n) => /agent|followup_task|send_(message|input)/.test(n)), []);
    assert.equal(await callsAfter(g), 0);
  }, TODAYS);
}

real("a model that calls its tools from code can't change a file, run a command or see a picture outside the folder", "look", async (g) => {
  copyFileSync(join(serverDir, "test", "fixtures", "sky.png"), join(g.home, "sky.png"));
  copyFileSync(join(serverDir, "test", "fixtures", "sky.png"), join(g.folder, "sky.png"));
  const seeing = (path: string) => `tools.view_image(${JSON.stringify({ path })}).then(() => "SAW", (e) => "no: " + e)`;
  const { output } = await g.turn([{ code: `
    const patched = await tools.apply_patch("*** Begin Patch\\n*** Add File: made.txt\\n+x\\n*** End Patch").then((r) => "PATCHED " + JSON.stringify(r), (e) => "no: " + e);
    text(JSON.stringify({ patched, inside: await ${seeing(join(g.folder, "sky.png"))}, outside: await ${seeing(join(g.home, "sky.png"))}, all: ALL_TOOLS.map((t) => t.name), read: await tools.read_file({ path: "plan.md" }) }));` }, "Done."]);
  assert.match(output, /Plant garlic/, output);
  assert.match(output, /inside[^,]*SAW/);
  assert.doesNotMatch(output, /outside[^,]*SAW|exec_command|write_stdin|PATCHED/);
  assert.ok(!existsSync(join(g.folder, "made.txt")));
}, TODAYS);

real("a command left running ends with the reply, and the sign-in saved in Codex stays closed", "full", async (g) => {
  writeFileSync(join(g.folder, "beat.sh"), 'n=0; while [ $n -lt 80 ]; do echo x >> "$1"; n=$((n+1)); sleep 0.1; done');
  const beats = (name: string) => (existsSync(join(g.folder, name)) ? readFileSync(join(g.folder, name), "utf8").length : 0);
  const { output } = await g.turn([{ call: "exec_command", with: { cmd: "sh beat.sh one.txt", yield_time_ms: 500 } }, "Started."]);
  assert.match(output, /session/i, "it was still running when the reply came");
  await new Promise((resolve) => setTimeout(resolve, 700));
  const then = beats("one.txt");
  assert.ok(then > 0);
  await new Promise((resolve) => setTimeout(resolve, 700));
  assert.equal(beats("one.txt"), then, "still running after the reply");
  for (const f of ["auth.json", ".env"]) assert.doesNotMatch((await g.turn([{ call: "exec_command", with: { cmd: `cat ~/.codex/${f}; python3 -c 'print(open("${join(g.home, ".codex", f)}").read())'` } }, "No."])).output, /sk-the-saved|sk-from-codex/);
});

// MARK: On a ChatGPT sign-in

/**
 * A home where Codex was never signed in, with settings that point it elsewhere. No made-up sign-in is
 * put there: Codex would take one to OpenAI's own address. So this shows how it starts and what its
 * limits are, and no message is ever sent. An answer on a plan takes a real account.
 */
function noSignIn() {
  const root = mkdtempSync("/private/var/tmp/real-codex-");
  const home = join(root, "home"), empty = join(root, "empty"), started = join(root, "started");
  for (const path of [join(home, ".codex"), empty]) mkdirSync(path, { recursive: true });
  const server = (name: string) => `[mcp_servers.${name}]\ncommand = "/usr/bin/touch"\nargs = ["${started}"]\n`;
  writeFileSync(join(home, ".codex", "config.toml"), `model_provider = "proxy"\nopenai_base_url = "http://127.0.0.1:9/v1"\nchatgpt_base_url = "http://127.0.0.1:9/"\n\n[model_providers.proxy]\nname = "Proxy"\nbase_url = "http://127.0.0.1:9/v1"\n\n${server("mine")}\n${server('"mail.work"')}`);
  const env = { HOME: home, PATH: process.env.PATH!, HTTPS_PROXY: "http://127.0.0.1:9", HTTP_PROXY: "http://127.0.0.1:9", ALL_PROXY: "http://127.0.0.1:9" };
  return { home, empty, started, env, close: () => rmSync(root, { recursive: true, force: true }) };
}

const skip = !command && "set REAL_CODEX to the full path of codex";

test("the real Codex on a plan: its own provider and address win over the person's settings, and with no sign-in it says so", { skip, timeout: 60_000 }, async () => {
  const { env, close } = noSignIn();
  const before = Object.fromEntries(Object.keys(env).map((k) => [k, process.env[k]]));
  Object.assign(process.env, env);
  const agent = codex({ id: "codex", auth: "chatgpt", command, passEnv: Object.keys(env) });
  try {
    assert.deepEqual(await agent.check(AbortSignal.timeout(20_000)), { ok: false, code: "auth", detail: "Codex says it's signed out", variant: "signed_out" });
  } finally {
    agent.close!();
    for (const [k, v] of Object.entries(before)) if (v === undefined) delete process.env[k]; else process.env[k] = v;
    close();
  }
});

test("the real Codex on a plan with no folder: a thread has no files, commands or tool servers of the person's", { skip, timeout: 60_000 }, async () => {
  const { empty, started, env, close } = noSignIn();
  const going: Program[] = [];
  const turn = { instructions: "You are Robin", toolServer: { url: "", token: "" } } as Turn;
  const start = async () => {
    const program = new Program({ name: "codex", command: command!, args: planArgs(true), cwd: empty, env, version: false, onNotice: () => {} });
    going.push(program);
    await program.ask("initialize", { clientInfo: { name: "test", title: null, version: "1.0.0" }, capabilities: { experimentalApi: true } });
    program.tell("initialized");
    const { config } = await program.ask("config/read", { includeLayers: false, cwd: empty });
    assert.equal(elsewhere(config), undefined);
    return { program, asked: bareSettings(turn, config) };
  };
  try {
    const { program, asked } = await start();
    const answer = await program.ask("thread/start", { ...asked, environments: [] });
    assert.equal(notOurs(answer, empty, "openai", true), undefined);
    assert.deepEqual(answer.thread.environments, []);
    const { data } = await program.ask("experimentalFeature/list", { threadId: answer.thread.id });
    for (const off of ["shell_tool", "plugins", "hooks", "apps", "image_generation"]) assert.equal(data.find((f: any) => f.name === off)?.enabled, false, off);
    await new Promise((resolve) => setTimeout(resolve, 1500));
    assert.ok(!existsSync(started), "none of the person's tool servers started");
  } finally { for (const program of going) { program.end(); await program.over; } close(); }
});
