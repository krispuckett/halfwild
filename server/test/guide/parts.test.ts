// The guide's smaller parts: what it reads from a folder, a device list, Tailscale and Apple's
// errors, what it writes, and the old commands beside it.
import { serverDir, temp } from "../helpers.ts";
import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { lookIn, nameFrom, pastedFolder, shown, startMark, tomlServers } from "../../guide/a-folder.ts";
import { choices, keyFor } from "../../guide/choices.ts";
import { cleanName, schemeFor } from "../../guide/files.ts";
import { Agent, Needed, spoken } from "../../guide/front.ts";
import { parse } from "../../guide/main.ts";
import { buildProblem, whyItFailed } from "../../guide/phone-steps.ts";
import { atLeast, phoneFrom } from "../../guide/this-mac.ts";
import { bold, typed } from "../../guide/words.ts";
import { TRIED } from "../../agents/index.ts";
import { fakeMac } from "./fake-mac.ts";

function folder(files: Record<string, string>): string {
  const at = temp("halfwild folder");
  for (const [path, words] of Object.entries(files)) { mkdirSync(dirname(join(at, path)), { recursive: true }); writeFileSync(join(at, path), words); }
  return at;
}

test("a folder's files say whose it is, and each program sees only its own", () => {
  const at = folder({
    "CLAUDE.md": "x", "AGENTS.md": "x", ".claude/skills/one/SKILL.md": "x", ".claude/skills/not-one/readme.md": "x", ".agents/skills/two/SKILL.md": "x", ".agents/skills/three/SKILL.md": "x",
    ".mcp.json": JSON.stringify({ mcpServers: { linear: { command: "npx", args: ["-y", "linear"], env: { TOKEN: "${LINEAR_API_KEY}", MODE: "${MODE:-fast}" } } } }),
    ".claude/settings.local.json": JSON.stringify({ hooks: { Stop: [{ hooks: [{ type: "command", command: "say done" }] }] } }),
  });
  const nobody = folder({});
  assert.deepEqual(lookIn(at, undefined, nobody).fits, ["claude", "codex", "antigravity"]);
  assert.deepEqual(lookIn(at, "claude", nobody), { fits: ["claude", "codex", "antigravity"], files: ["CLAUDE.md"], skills: ["one"], hooks: [{ does: "say done" }], servers: [{ name: "linear", runs: "npx -y linear", needs: ["LINEAR_API_KEY", "MODE"] }] });
  const codex = lookIn(at, "codex", nobody);
  assert.deepEqual([codex.files, codex.skills.sort(), codex.hooks, codex.servers], [["AGENTS.md"], ["three", "two"], [], []]);
  assert.deepEqual(lookIn(folder({ "GEMINI.md": "x" })).fits, ["antigravity"]);
  // AGENTS.md is for both of the others. Something of their own settles it, and something of each doesn't.
  assert.deepEqual(lookIn(folder({ "AGENTS.md": "x" })).fits, ["codex", "antigravity"]);
  assert.deepEqual(lookIn(folder({ "AGENTS.md": "x", ".codex/config.toml": "" })).fits, ["codex"]);
  assert.deepEqual(lookIn(folder({ "AGENTS.md": "x", ".agents/mcp_config.json": "{}" })).fits, ["antigravity"]);
  assert.deepEqual(lookIn(folder({ "AGENTS.md": "x", ".codex/config.toml": "", ".agents/mcp_config.json": "{}" })).fits, ["codex", "antigravity"]);
  assert.deepEqual(lookIn(nobody).fits, []);
  assert.deepEqual(lookIn(folder({ ".mcp.json": "{ not json", ".claude/settings.json": "[]" }), "claude", nobody).servers, []);
});

test("Codex's own settings, the person's and the folder's, name the keys its tools need", () => {
  const found = tomlServers(`
model = "gpt-6.2-sol"
[mcp_servers.linear]
url = "https://mcp.linear.app/mcp"
bearer_token_env_var = "LINEAR_API_KEY" # a comment
[mcp_servers."my notes"]
command = "npx"
args = [
  "-y",
  "notes-mcp",
]
env_vars = ["NOTES_KEY", { name = "FAR_KEY", source = "remote" }]
[mcp_servers.search.env_http_headers]
X-Key = "SEARCH_KEY"
[projects."/Users/sam"]
command = "never"
`);
  assert.deepEqual(found, [
    { name: "linear", at: "https://mcp.linear.app/mcp", needs: ["LINEAR_API_KEY"] },
    { name: "my notes", runs: "npx -y notes-mcp", needs: ["FAR_KEY", "NOTES_KEY"] },
    { name: "search", needs: ["SEARCH_KEY"] },
  ]);
  const home = folder({ ".codex/config.toml": '[mcp_servers.mail]\ncommand = "mail-mcp"\n' });
  assert.deepEqual(lookIn(folder({ "AGENTS.md": "x" }), "codex", home).servers.map((s) => s.name), ["mail"]);
});

test("the person's own servers, hooks and plugins count for all three programs, and none that's switched off", () => {
  const server = (name: string) => JSON.stringify({ mcpServers: { [name]: { command: name } } });
  const hook = (does: string) => ({ Stop: [{ matcher: "*", hooks: [{ type: "command", command: does }] }] });
  const says = (at: string, program: "claude" | "codex" | "antigravity", home: string) => {
    const { servers, hooks } = lookIn(at, program, home);
    return [...servers.map((s) => `${s.name}${s.mine ? " mine" : ""}`), ...hooks.map((h) => `${h.does}${h.mine ? " mine" : ""}`)];
  };

  const claude = folder({ ".git/HEAD": "x", ".mcp.json": server("shared"), "sub/CLAUDE.md": "x" });
  const plugin = folder({ ".mcp.json": server("notes"), "hooks/hooks.json": JSON.stringify({ hooks: hook("note it") }) });
  assert.deepEqual(says(join(claude, "sub"), "claude", folder({
    ".claude.json": JSON.stringify({ mcpServers: { mail: { type: "http", url: "https://mail.example/mcp" }, quiet: { command: "x" } }, projects: { [join(claude, "sub")]: { mcpServers: { local: { command: "x" } }, disabledMcpServers: ["quiet"] }, "/elsewhere": { mcpServers: { other: { command: "x" } } } } }),
    ".claude/settings.json": JSON.stringify({ hooks: hook("chime"), enabledPlugins: { "notes@shop": true, "old@shop": false } }),
    ".claude/plugins/installed_plugins.json": JSON.stringify({ version: 2, plugins: { "notes@shop": [{ scope: "user", installPath: plugin }], "old@shop": [{ installPath: claude }] } }),
  })), ["shared", "local mine", "mail mine", "notes mine", "chime mine", "note it mine"]);

  assert.deepEqual(says(folder({ ".codex/hooks.json": JSON.stringify({ hooks: hook("tidy") }), ".codex/config.toml": '[mcp_servers.linear]\nurl = "https://mcp.linear.app/mcp"\n' }), "codex", folder({
    ".codex/config.toml": '[mcp_servers.off]\ncommand = "x"\nenabled = false\n[[hooks.Stop]]\n[[hooks.Stop.hooks]]\ntype = "command"\ncommand = "ding"\n[plugins."notes@shop"]\nenabled = true\n[plugins."old@shop"]\nenabled = false\n',
    ".codex/plugins/cache/shop/notes/1.0.0/mcp.json": server("notes"), ".codex/plugins/cache/shop/old/1.0.0/mcp.json": server("old"),
  })), ["linear", "notes mine", "tidy", "ding mine"]);

  assert.deepEqual(says(folder({ ".agents/mcp_config.json": JSON.stringify({ mcpServers: { maps: { serverUrl: "https://maps.example/mcp" }, off: { command: "x", disabled: true } } }), ".agents/hooks.json": JSON.stringify({ lint: hook("lint"), old: { enabled: false, ...hook("never") }, begin: { SessionStart: [{ type: "command", command: "begin" }] } }) }), "antigravity", folder({
    ".gemini/config/mcp_config.json": server("mail"), ".gemini/config/hooks.json": JSON.stringify({ ding: hook("ding") }), ".gemini/config/plugins/notes/mcp_config.json": server("notes"),
  })), ["maps", "mail mine", "notes mine", "lint", "begin", "ding mine"]);
});

test("what's shown of a server holds no key, from its command or its address", () => {
  const { servers, hooks } = shown({ fits: [], files: [], skills: [], hooks: [{ does: "notify --token=abc123 done", mine: true }], servers: [
    { name: "a", runs: "npx a --api-key abc123 --port 80", needs: [] }, { name: "b", at: "https://user:abc123@b.example/abc123/mcp?key=abc123", needs: [] }, { name: "c", at: "${BASE}/mcp", needs: [] },
  ] });
  assert.deepEqual(servers, [{ name: "a", runs: "npx a --api-key [hidden] --port 80" }, { name: "b", at: "b.example" }, { name: "c", at: "an address in its settings" }]);
  assert.deepEqual(hooks, [{ runs: "notify --token=[hidden] done", yours: true }]);
});

test("the mark for what a folder starts changes when that does, and only then", () => {
  const found = lookIn(folder({ ".mcp.json": JSON.stringify({ mcpServers: { a: { command: "node", args: ["a.js"] } } }) }), "claude", folder({}));
  const mark = startMark("/x", found);
  assert.equal(startMark("/x", { ...found, files: ["CLAUDE.md"], skills: ["new"] }), mark);
  assert.notEqual(startMark("/y", found), mark);
  assert.notEqual(startMark("/x", { ...found, hooks: [{ does: "rm -rf ~" }] }), mark);
  assert.notEqual(startMark("/x", { ...found, servers: [{ name: "a", runs: "node b.js", needs: [] }] }), mark);
  assert.notEqual(startMark("/x", { ...found, servers: [...found.servers, { name: "a", at: "https://a.example/mcp", needs: [], mine: true }] }), mark);
});

test("a dragged folder is read however Terminal writes it", () => {
  for (const typed of ["/Users/sam/My\\ Agent/ ", "'/Users/sam/My Agent'", '"/Users/sam/My Agent"', "file:///Users/sam/My%20Agent/", "~/My\\ Agent"]) assert.equal(pastedFolder(typed, "/Users/sam"), "/Users/sam/My Agent");
  assert.equal(pastedFolder("/"), "/");
  assert.equal(nameFrom("/Users/sam/my-garden_agent"), "My garden agent");
});

test("names go in links and files safely", () => {
  assert.equal(cleanName('  Robin "the $(rm)"\n/bird  '), "Robin the (rm) bird");
  assert.equal(cleanName("x".repeat(80)).length, 80, "too long is asked about, never cut");
  assert.equal(schemeFor("René 2"), "rene");
  assert.equal(schemeFor("漢字"), "agent");
});

test("versions compare as numbers", () => {
  assert.ok(atLeast("26.10", "26.6"));
  assert.ok(atLeast("27", "26.6"));
  assert.ok(atLeast("27.0.1", "27"));
  assert.ok(!atLeast("26.5.9", "26.6"));
  assert.ok(!atLeast("9.9", "26"));
});

test("an iPhone is read from devicectl's new list and its older one", () => {
  const older = { hardwareProperties: { deviceType: "iPhone", reality: "physical", udid: "U" }, deviceProperties: { name: "Sam's iPhone", osVersionNumber: "27.2", developerModeStatus: "disabled" }, connectionProperties: { tunnelState: "disconnected", pairingState: "paired", transportType: "wired" } };
  assert.deepEqual(phoneFrom(older), { udid: "U", name: "Sam's iPhone", system: "27.2", developer: false, paired: true, wired: true });
  const newer = { properties: {
    hardware: { deviceType: "iPhone", reality: "physical", udid: "U" }, software: { osVersionNumber: { stringValue: "27.2" } }, state: { name: "Sam's iPhone", developerModeStatus: { enabled: { mode: 1 } } },
    connection: { pairingState: "paired", transportType: "localNetwork", state: "connected" },
  } };
  assert.deepEqual(phoneFrom(newer), { udid: "U", name: "Sam's iPhone", system: "27.2", developer: true, paired: true, wired: false });
  assert.equal(phoneFrom({ hardwareProperties: { deviceType: "iPad", reality: "physical" } }), undefined);
  assert.equal(phoneFrom({ ...older, connectionProperties: { tunnelState: "unavailable" } }), undefined);
});

test("Apple's own words say which of the few known problems a build has", () => {
  for (const [log, what] of [
    ["error: No Accounts: Add a new account in Accounts settings.", "account"],
    ["error: Personal development teams do not support the Push Notifications capability", "push"],
    ['error: The app identifier "com.x" cannot be registered to your development team because it is not available.', "taken"],
    ["This device has reached the maximum number of apps for free developer profiles", "apps"],
    ["error: Developer Mode disabled", "developer"],
    ["The device is locked", "locked"],
    ["Theme.swift:1:1: error: cannot find 'x' in scope", "other"],
  ]) assert.equal(buildProblem(log), what, log);
});

test("a failed build says why: its errors, or the last words of one that never started", () => {
  assert.deepEqual(whyItFailed("Compile A.swift\n  A.swift:1:2: error: cannot find 'x' in scope\n** BUILD FAILED **\n"), ["A.swift:1:2: error: cannot find 'x' in scope"]);
  assert.deepEqual(whyItFailed("Getting ready\nNo simulator matches HALFWILD_SIM=\"none\".\n\nNext: xcrun simctl list devices available\n"),
    ['No simulator matches HALFWILD_SIM="none".', "Next: xcrun simctl list devices available"]);
  assert.deepEqual(whyItFailed(""), []);
});

test("the menu has only what's been tried, and every way in uses the right key", () => {
  const before = process.env.HALFWILD_ALL_AGENTS;
  try {
    process.env.HALFWILD_ALL_AGENTS = "1";
    assert.deepEqual(choices(true).map((c) => c.id), ["claude", "key", "openai", "gemini", "practice", "folder", "local"]);
    assert.deepEqual(choices(false).map((c) => c.id), ["claude", "key", "openai", "gemini", "practice", "folder"]);
    assert.deepEqual(choices(false)[0].settings, { id: "claude", auth: "plan" }, "the first choice is the Claude they have");
    assert.ok(!choices(true).some((c) => /chatgpt/i.test(c.words)), "nothing promises ChatGPT until it ships");
    delete process.env.HALFWILD_ALL_AGENTS;
    assert.deepEqual(choices(true).filter((c) => c.tried.every((t) => !TRIED[t])), []);
    assert.deepEqual(choices(true).map((c) => c.id), ["claude", "practice", "folder"], "their own Claude comes first");
  } finally { if (before === undefined) delete process.env.HALFWILD_ALL_AGENTS; else process.env.HALFWILD_ALL_AGENTS = before; }
  assert.equal(keyFor({ id: "claude" })?.env, "ANTHROPIC_API_KEY");
  assert.equal(keyFor({ id: "codex", auth: "key" })?.env, "OPENAI_API_KEY");
  assert.equal(keyFor({ id: "api", provider: "gemini" })?.env, "GEMINI_API_KEY");
  for (const none of [{ id: "fake" }, { id: "claude", auth: "plan" }, { id: "api", provider: "local", auth: "none" }, { id: "antigravity", auth: "google" }] as const) assert.equal(keyFor(none), undefined);
});

test("with nobody at the keyboard an answer is used once, passed on until it's kept, and never asked for", async () => {
  const lines: string[] = [];
  const front = new Agent(new Map([["name", "Robin the bird"], ["hello", "yes"]]), Date.now(), (l) => lines.push(l));
  const ask = (flag: string, more: object = {}) => front.ask({ at: flag, flag, text: [bold(`What ${flag}?`), "", typed("Press Return.")], prompt: ">", ...more });
  assert.equal(await ask("name"), "Robin the bird");
  await ask("hello");
  front.tell("Your Mac's address works.");
  const need = await ask("you").catch((e: Needed) => e.need);
  assert.deepEqual(need, { at: "you", needs: "answer", say: "Your Mac's address works.\nWhat you?", then: './halfwild --name "Robin the bird" --hello --you "<their answer>"' });
  front.settled("name");
  const again = await ask("name", { choices: ["a", "b"] }).catch((e: Needed) => e.need);
  assert.equal((again as any).then, "./halfwild --hello --name <a|b>");
  // One that has a usual answer can be left, and says so. The command stays the one it was.
  const more = new Agent(new Map([["you", ""]]), Date.now(), () => {}, "agent");
  assert.equal(await more.ask({ at: "you", flag: "you", usual: "Sam", text: ["Your name?"], prompt: ">" }), "");
  const skip = await more.ask({ at: "about", flag: "about", usual: "", text: ["About you?"], prompt: ">" }).catch((e: Needed) => e.need);
  assert.deepEqual(skip, { at: "about", needs: "answer", say: "About you?\nYou can skip this.", usual: "", then: './halfwild agent --you "" --about "<their answer>"' });
  // Someone's own words go through a Terminal and come back the same.
  const about = 'I "teach"\n4 `grades` for $5 \\ a day';
  const kept = new Agent(new Map([["about", about]]), Date.now(), () => {});
  await kept.ask({ at: "about", flag: "about", text: ["About you?"], prompt: ">" });
  assert.equal(spawnSync("/bin/sh", ["-c", `printf %s ${kept.late().then!.replace("./halfwild --about ", "")}`], { encoding: "utf8" }).stdout, about);
  await front.end([bold("All done.")]);
  assert.deepEqual(JSON.parse(lines[0]), { at: "done", needs: null, say: "Your Mac's address works.\nAll done.", then: null });
  assert.equal(spoken(["  1  One", "", "  2  Two"]), "1. One\n2. Two");
});

test("flags take one value, or none for a yes", () => {
  const { flags, words } = parse(["~/robin", "--name", "Robin the bird", "--hello", "--agent=claude", "--public-name", "yes"]);
  assert.deepEqual([...flags], [["name", "Robin the bird"], ["hello", "yes"], ["agent", "claude"], ["public-name", "yes"]]);
  assert.deepEqual(words, ["~/robin"]);
  assert.deepEqual([...parse(["--about", "--you", "--hello"]).flags], [["about", ""], ["you", ""], ["hello", "yes"]], "someone's own words are never \"yes\"");
});

test("the product's name and the animal's each live in one place", () => {
  const guide = join(serverDir, "guide");
  for (const f of readdirSync(guide).filter((n) => n.endsWith(".ts") && n !== "words.ts")) {
    const code = readFileSync(join(guide, f), "utf8").split("\n").filter((l) => !/^\s*(\/\/|\/?\*)/.test(l)).join("\n").replace(/\/\/ .*$/gm, "");
    assert.doesNotMatch(code.replace(/import .*;/g, ""), /["'`][^"'`\n]*\bHalfwild\b/, `${f} says the name itself`);
    assert.doesNotMatch(code, /\bbird\b|sprite/i, `${f} knows which animal it is`);
  }
});

test("a job is never lost between ending and being looked at, and another program with its number isn't it", async () => {
  const mac = await fakeMac();
  try {
    const jobs = await import(join(mac.kit, "server/guide/jobs.ts"));
    for (let i = 0; i < 25; i++) {
      jobs.start("quick", ["/bin/sh", "-c", `sleep 0.0${i % 5}`]);
      let state = "running";
      while (state === "running") { state = jobs.look("quick").state; await new Promise((r) => setTimeout(r, 1)); }
      assert.equal(state, "done");
      jobs.forget("quick");
    }
    jobs.start("wrong", ["/bin/sh", "-c", "echo 45.5%; exit 3"]);
    while (jobs.look("wrong").state === "running") await new Promise((r) => setTimeout(r, 5));
    assert.deepEqual(jobs.look("wrong"), { state: "failed", log: "45.5%\n", code: 3 });
    writeFileSync(join(mac.kit, ".tools/jobs/old.pid"), String(process.pid));
    assert.equal(jobs.look("old").state, "none");
    assert.ok(!existsSync(join(mac.kit, ".tools/jobs/quick.log")));
  } finally { mac.end(); }
});

test("a look at a job that ps can't answer isn't taken for the job's end", async () => {
  const mac = await fakeMac();
  const path = process.env.PATH;
  try {
    const jobs = await import(join(mac.kit, "server/guide/jobs.ts"));
    jobs.start("long", ["/bin/sleep", "30"]);
    const bin = join(mac.root, "asked");
    mkdirSync(bin);
    const answers = (words: string) => {
      writeFileSync(join(bin, "ps"), `#!/bin/sh\n${words}\n`, { mode: 0o755 });
      process.env.PATH = `${bin}:${path}`;
      const { state } = jobs.look("long");
      process.env.PATH = path;
      return state;
    };
    // A terminal's Control-C and its closing reach every program in the window, so ps goes with the guide.
    assert.equal(answers("kill -INT $$"), "running");
    assert.equal(answers("kill -HUP $$"), "running");
    assert.equal(answers("echo '(sh)'"), "running", "what ps says of one that's still starting, on a busy Mac");
    assert.equal(answers("echo '<defunct>'"), "none");
    assert.equal(answers("echo /bin/sh -c other"), "none", "another program has its number now");
    assert.equal(answers("exit 1"), "none");
    assert.equal(jobs.look("long").state, "running");
    jobs.endMine();
    while (jobs.look("long").state === "running") await new Promise((r) => setTimeout(r, 5));
    assert.equal(jobs.look("long").state, "none", "ended with no answer");
  } finally { process.env.PATH = path; mac.end(); }
});

// MARK: The old commands

const setup = (home: string, ...flags: string[]) => execFileSync(process.execPath, ["--no-warnings", "setup.ts", ...flags], {
  cwd: serverDir, env: { ...process.env, HALFWILD_HOME: home, ANTHROPIC_API_KEY: "", HALFWILD_MODEL: "" }, stdio: ["ignore", "pipe", "pipe"], encoding: "utf8",
});
const saved = (home: string) => JSON.parse(readFileSync(join(home, "config.json"), "utf8"));

test("./halfwild setup changes one thing in a setup the guide made, and keeps its agent", () => {
  const home = temp("halfwild setup");
  const agent = { id: "api", auth: "key", provider: "openai" };
  writeFileSync(join(home, "config.json"), JSON.stringify({ name: "Robin", scheme: "robin", port: 8787, host: "a.example.com", macToken: "m".repeat(64), agent }));
  assert.match(setup(home, "--name", "Kestrel"), /Name: Kestrel/);
  assert.deepEqual(saved(home).agent, agent);
  setup(home, "--key", "sk-proj-abcdefghijklmnopqrstuvwxyz0123456789");
  assert.match(readFileSync(join(home, ".env"), "utf8"), /^OPENAI_API_KEY=sk-proj-/m, "the key goes to the agent that answers");
  assert.deepEqual(saved(home).agent, agent);
  setup(home, "--model", "gpt-6.2-terra");
  assert.equal(saved(home).agent.model, "gpt-6.2-terra");
  assert.match(setup(home, "--model", "fake"), /Model: fake \(free, no API key used\)/);
  assert.deepEqual(saved(home).agent, { id: "fake" });
  assert.equal(saved(home).model, undefined);
});

test("./halfwild doctor knows whose key each agent uses", { skip: process.platform !== "darwin" && "./halfwild reads config.json with a Mac's plutil" }, async () => {
  const mac = await fakeMac();
  try {
    writeFileSync(join(mac.kit, "server/persona.md"), "x");
    const facts = (agent: object | undefined, model?: string) => {
      writeFileSync(join(mac.kit, "server/config.json"), JSON.stringify({ name: "Robin", port: 8787, ...(agent ? { agent } : {}), ...(model ? { model } : {}) }));
      return spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; print -r -- "$(agent_id)|$(key_facts)|$(model)|$(api_key)"', "zsh", join(mac.kit, "halfwild")], { env: mac.env({ OPENAI_API_KEY: "from-the-shell" }), encoding: "utf8" }).stdout.trim();
    };
    writeFileSync(join(mac.kit, "server/.env"), 'ANTHROPIC_API_KEY=sk-ant-one\nGEMINI_API_KEY="AIza-two"\n');
    assert.equal(facts(undefined, "claude-sonnet-5-5"), "claude|ANTHROPIC_API_KEY Anthropic sk-ant-|claude-sonnet-5-5|sk-ant-one");
    assert.equal(facts(undefined, "fake"), "fake||fake|");
    assert.equal(facts({ id: "claude", auth: "key" }), "claude|ANTHROPIC_API_KEY Anthropic sk-ant-||sk-ant-one");
    assert.equal(facts({ id: "claude", auth: "plan" }), "claude|||", "a plan has no key, and a saved one isn't its");
    assert.equal(facts({ id: "codex", auth: "key" }), "codex|OPENAI_API_KEY OpenAI sk-||from-the-shell");
    assert.equal(facts({ id: "api", provider: "gemini", model: "gemini-helium" }), "api|GEMINI_API_KEY Google A|gemini-helium|AIza-two");
    assert.equal(facts({ id: "api", provider: "local", auth: "none" }), "api|||");
    assert.equal(facts({ id: "antigravity", auth: "google" }), "antigravity|||");
  } finally { mac.end(); }
});

test("a simulator that's already running is used only when it's on iOS 27 or later", { skip: process.platform !== "darwin" && "simulators are a Mac's" }, async () => {
  const mac = await fakeMac();
  try {
    const id = (n: number) => `${n}`.repeat(8) + "-2222-3333-4444-555555555555";
    const [older, first, second, newest] = [
      `-- iOS 26.4 --\n    iPhone 16 (${id(1)}) (Booted)`,
      `-- iOS 27.0 --\n    iPhone 17 (${id(2)}) (Booted)`,
      `-- iOS 27.0 --\n    iPhone 17 (${id(2)}) (Shutdown)`,
      `-- iOS 27.3 --\n    iPhone 18 (${id(3)}) (Shutdown)\n    iPad Pro (${id(4)}) (Booted)\n-- watchOS 27.0 --\n    Apple Watch with iPhone (${id(5)}) (Booted)`,
    ];
    const picked = (...sections: string[]) => {
      mac.set({ simulators: `== Devices ==\n${sections.join("\n")}\n` });
      return spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; pick_sim', "zsh", join(mac.kit, "halfwild")], { env: mac.env(), encoding: "utf8" }).stdout.trim();
    };
    assert.equal(picked(older, second, newest), id(3), "one on iOS 26 is another project's");
    assert.equal(picked(older, first, newest), id(2), "one that can run it is used");
    assert.equal(picked(second, `-- iOS 27.3 --\n    iPad Pro (${id(4)}) (Shutdown)`), id(2), "the newest iOS may have no iPhone yet");
    assert.equal(picked(older), "", "and without one there's nothing to use");
    const named = (HALFWILD_SIM: string) => spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; pick_sim', "zsh", join(mac.kit, "halfwild")], { env: mac.env({ HALFWILD_SIM }), encoding: "utf8" }).stdout.trim();
    mac.set({ simulators: `== Devices ==\n-- iOS 26.4 --\n    iPhone 17 (${id(1)}) (Shutdown)\n-- iOS 27.3 --\n    iPhone 17 Pro (${id(6)}) (Shutdown)\n    iPhone 17 (${id(7)}) (Shutdown)\n` });
    assert.equal(named("iPhone 17"), id(7), "a whole name comes before one that starts with it, on the newest iOS");
    assert.equal(named("17 Pro"), id(6));
    assert.equal(named(id(6)), id(6));
  } finally { mac.end(); }
});

test("setup leaves the simulators alone", { skip: process.platform !== "darwin" && "simulators are a Mac's" }, async () => {
  const mac = await fakeMac({ ready: true });
  try {
    const { status, stdout, stderr } = spawnSync("/bin/zsh", ["-f", join(mac.kit, "halfwild"), "setup", "--name", "Robin", "--host", "localhost", "--model", "fake"], { env: mac.env(), encoding: "utf8" });
    assert.equal(status, 0, stdout + stderr);
    assert.ok(existsSync(join(mac.kit, "server/tls/ca.crt")), "the certificate is made");
    assert.deepEqual(mac.calls().filter((c) => c.includes("simctl keychain")), [], "sim --live and pair --sim have it trusted, on the one they use");
  } finally { mac.end(); }
});
