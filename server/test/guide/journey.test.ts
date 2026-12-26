// The guide from end to end on a pretend Mac (fake-mac.ts): the real ./halfwild, the real server and
// the real pages, with every program, the internet and the iPhone standing in. Free, and nothing
// leaves this Mac.
//
// journeys/ holds two whole runs word for word. After changing the guide's words, read the
// difference, then write them again:
//   HALFWILD_WRITE_JOURNEYS=1 node --test test/guide/journey.test.ts
import { PRODUCT } from "../../guide/words.ts";
import { serverDir, sleep, temp } from "../helpers.ts";
import { PLAN, standInClaude } from "../agents/claude-stand-in.ts";
import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { createServer } from "node:http";
import { userInfo } from "node:os";
import { join } from "node:path";
import { coder, fakeMac, iphone, person, team, type Mac } from "./fake-mac.ts";

/** Every test here has a Mac and ports of its own, so they go side by side, four at a time. They start at the end of this file. */
const journeys: Parameters<typeof it>[] = [];
const test = (what: string, options: { skip: string | false }, body: () => Promise<void>) => { journeys.push([what, options, body]); };

const onMac = { skip: process.platform !== "darwin" && "the guide runs on a Mac" };
const KEY = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz4f2a";
const config = (mac: Mac) => JSON.parse(mac.read("server/config.json"));
const plain = (mac: Mac, text: string) => text.replaceAll(mac.root, "/Mac");

/** What a first timer with an API key says at each prompt. Prompts that don't come are passed over. */
const FIRST: [RegExp, string][] = [
  [/for a pretend iPhone: $/, ""], [/on its way: $/, ""], [/Type a number and press Return: $/, "key"], [/^Key: $/m, KEY],
  [/for Halfwild: $/, "Robin"], [/for Sam: $/, ""], [/About you: $/, "I teach fourth grade"], [/when you're ready: $/, ""], [/to go on: $/, ""], [/type n: $/, ""],
];

/** Runs it with `use`, and always takes the Mac down. */
async function on(made: Promise<Mac>, use: (mac: Mac) => Promise<void>) { const mac = await made; try { await use(mac); } finally { mac.end(); } }

/** How long the stand-in's answer took is up to how busy this Mac is. */
const ANSWERED = /answered in (1 second|(?!1 )\d+ seconds)\./g;

function same(name: string, words: string) {
  const path = join(serverDir, "test/guide/journeys", `${name}.txt`);
  words = words.replace(ANSWERED, "answered in 1 second.");
  const text = words.replace(/[ \t]+$/gm, "").replace(/\n{3,}/g, "\n\n").trim() + "\n";
  if (process.env.HALFWILD_WRITE_JOURNEYS === "1") writeFileSync(path, text);
  assert.equal(text, readFileSync(path, "utf8"), `journeys/${name}.txt says it differently. Read the difference, then HALFWILD_WRITE_JOURNEYS=1.`);
  assert.ok(!/[—–]/.test(text), "no em dashes");
}

const DEVELOPER = {
  "AGENTS.md": "# Robin", ".agents/skills/invoices/SKILL.md": "x", ".agents/skills/trips/SKILL.md": "x",
  ".codex/config.toml": '[mcp_servers.linear]\nurl = "https://mcp.linear.app/mcp"\nbearer_token_env_var = "LINEAR_API_KEY"\n\n[mcp_servers.calendar]\ncommand = "npx"\nargs = ["calendar-mcp"]\n',
};

test("a first timer with a Claude plan goes from nothing to a hello on their iPhone, word for word", onMac, () => on(fakeMac(), async (mac) => {
  const program = withClaude(mac);
  const { code, out } = await person(mac, [], [...FIRST.slice(0, 2), [/for 1: $/, ""], ...FIRST.slice(4)]);
  assert.equal(code, 0, out);
  same("first-time", plain(mac, out));

  const c = config(mac);
  assert.deepEqual([c.name, c.scheme, c.host, c.agent], ["Robin", "robin", "sams-macbook-air.tail1234.ts.net", { id: "claude", auth: "plan" }]);
  assert.match(mac.read("server/persona.md"), /You are Robin, Sam's personal agent[\s\S]*I teach fourth grade/);
  assert.match(mac.read("app/Brand.xcconfig"), new RegExp(`BRAND_NAME = Robin\nBRAND_BUNDLE_PREFIX = com\\.${userInfo().username.toLowerCase().replace(/[^a-z0-9]/g, "")}\\.robin\nBRAND_TEAM = TEAM123456\nBRAND_URL_SCHEME = robin\nBRAND_PUSH = NO`));
  assert.ok(!mac.calls().some((l) => /sudo|brew|funnel/.test(l)));
  assert.ok(!mac.calls().some((l) => /^npm .*ci|^open .*https?:\/\/\S*(claude|anthropic)/.test(l)), "no Claude parts, and no page of Claude's was opened");
  assert.ok(!mac.read("server/.env").includes("ANTHROPIC"));
  assert.equal(program.turns().length, 2, "one hello to this Mac, and one to the phone");
  assert.match(readFileSync(join(mac.root, "heard"), "utf8"), /event: done\ndata: .*"first":true/);

  // Later: how it's doing, with nothing asked and none of the plan used.
  const later = await person(mac, [], []);
  assert.equal(later.code, 0);
  assert.match(later.out, /^Robin is ready\.\n\n {2}Agent {5}Claude with your plan, sonnet\n {2}Phone {5}Sam's iPhone, seen just now\n {2}Address {3}sams-macbook-air\.tail1234\.ts\.net\n {2}Running {3}by itself, and it starts when you log in\n {2}Today {5}2 of 200 replies\n/);
  assert.equal(program.turns().length, 2);
}));

test("someone without a plan types key, and Claude answers on their API key", onMac, () => on(fakeMac(), async (mac) => {
  const { code, out } = await person(mac, [], FIRST);
  assert.equal(code, 0, out);
  assert.match(out, /No plan\? Type key for Claude with an API key, or openai for OpenAI with one\. Both are untested, and bill each reply\./);
  assert.deepEqual(config(mac).agent, { id: "claude", auth: "key" });
  assert.equal(statSync(join(mac.kit, "server/.env")).mode & 0o777, 0o600);
  assert.ok(!out.includes(KEY) && !mac.calls().some((l) => l.includes(KEY)), "the key is in no output and on no command line");
  assert.equal(mac.calls().filter((l) => l === "open https://platform.claude.com/settings/keys").length, 1);
  assert.match((await person(mac, [], [])).out, /^Robin is ready\.\n\n {2}Agent {5}Claude with an API key, claude-sonnet-5-5\n/);
}));

test("a developer brings an agent in a folder, word for word", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("codex");
  mac.folder("robin", DEVELOPER);
  const { code, out } = await person(mac, ["./robin"], [
    [/for a pretend iPhone: $/, ""], [/press Return for 1: $/, "key"], [/type n: $/, ""], [/paste another: $/, ""], [/for Robin: $/, ""], [/when you're ready: $/, ""], [/type n: $/, ""],
  ], { env: { OPENAI_API_KEY: "sk-proj-abcdefghijklmnopqrstuvwxyz9c1d", LINEAR_API_KEY: "lin-api-0123456789" } });
  assert.equal(code, 0, out);
  same("developer", plain(mac, out));
  const { agent } = config(mac);
  assert.deepEqual({ ...agent, folder: "", command: "" }, { id: "codex", auth: "key", folder: "", access: "look", command: "", passEnv: ["LINEAR_API_KEY"] });
  assert.equal(agent.folder, join(mac.home, "robin"));
  assert.match(mac.read("server/.env"), /^OPENAI_API_KEY=sk-proj-.*9c1d$/m, "kept for the server that runs by itself");
  assert.match(mac.read("server/.env"), /^LINEAR_API_KEY=lin-api-0123456789$/m);
  assert.ok(!mac.read("server/config.json").includes("lin-api"));
}));

test("a window closed at any moment: the next run goes on from there, and pays for no second proof", onMac, () => on(fakeMac(), async (mac) => {
  const moments = [
    /for a pretend iPhone: $/, /on its way: $/, /press Return: $/, /^Key: $/m, /for Halfwild: $/, /for Sam: $/, /About you: $/, /when you're ready: $/, /Tailscale makes one/, /isn't connected yet/,
    /to go on: $/, /One page to approve/, /needs you once/, /iPhone part/, /last part of Xcode/, /Plug your iPhone/, /Developer Mode, near/, /Building Robin/, /type n: $/,
  ];
  for (const moment of moments) {
    const signal = moments.indexOf(moment) % 2 ? "SIGHUP" : "SIGINT";
    const { code, out } = await person(mac, [], FIRST, { until: [moment, signal], env: { SLOW: "1" } });
    assert.ok([129, 130].includes(code!), `${moment} ended with ${code}:\n${out}`);
    if (signal === "SIGINT") assert.match(out, /Stopped\. (The download goes on\. )?Run ~\/halfwild\/halfwild and it picks up where it left off\.\n$/);
  }
  const answered = await person(mac, [], FIRST);
  assert.equal(answered.code, 0, answered.out);
  assert.match(answered.out, /Robin is on your iPhone\. Say something to it\./);
  assert.ok(!/Which AI|first name|Tailscale makes/.test(answered.out), "nothing that's done is asked again");
  assert.match(mac.read("server/persona.md"), /You are Robin/);
  const proofs = mac.read("server/logs/server.log").match(/connect\/proof/g)!.length;
  assert.equal(proofs, 1);
}));

test("Control-C stops the server, and an 8 GB download goes on by itself", onMac, () => on(fakeMac(), async (mac) => {
  const { out } = await person(mac, [], FIRST, { until: [/iPhone part/, "SIGINT"], env: { SLOW: "3" } });
  assert.match(out, /Stopped\. The download goes on\. Run ~\/halfwild\/halfwild and it picks up where it left off\./);
  const { port } = config(mac);
  await assert.rejects(fetch(`http://127.0.0.1:${port}/app/v1/health`));
  assert.ok(!mac.has("ios"));
  const next = await person(mac, [], FIRST);
  assert.equal(next.code, 0, next.out);
  assert.equal(mac.calls().filter((l) => /downloadPlatform/.test(l)).length, 1, "it was never started again");
}));

// MARK: When something's wrong

const TO_KEY = FIRST.slice(0, 3);

test("a key that's refused, half pasted or of the wrong kind is asked for again, in words", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const { code, out } = await person(mac, [], [FIRST[0], FIRST[2], [/^Key: $/m, "sk-ant-bad-abcdefghijklmnopqrstu"], [/^Key: $/m, "hello"], [/^Key: $/m, ""], [/^Key: $/m, KEY], ...FIRST.slice(4, 8), FIRST[9]]);
  assert.equal(code, 0, out);
  assert.match(out, /Anthropic didn't accept that key\. Copy it again, or make a new one\./);
  assert.match(out, /That doesn't look like an Anthropic key\. Copy the whole thing and paste it again\./);
  assert.match(out, /Nothing came through\. Copy the key again, then paste it with Command-V\./);
  assert.ok(!mac.read("server/.env").includes("bad"));
}));

test("no internet and no credit each say so, and go on with Return", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ offline: "", "no-credit": "" });
  const { code, out } = await person(mac, [], [FIRST[0], ...FIRST.slice(2, 4), [/to try again: $/, ""], ...FIRST.slice(4, 8), [/when it's added: $/, ""], FIRST[9]]);
  assert.equal(code, 0, out);
  assert.match(out, /This Mac couldn't reach Anthropic\.\n\nCheck its internet connection\./);
  assert.match(out, /The key works, and the account has no credit\.\n\nI've opened its billing page: platform\.claude\.com\/spending\/billing\. Add a little there\./);
  assert.equal(mac.calls().filter((l) => /open .*billing/.test(l)).length, 1);
}));

test("a Mac that's too old or too full is told before anything downloads", onMac, async () => {
  await on(fakeMac(), async (mac) => {
    mac.set({ macos: "26.1\n" });
    const { code, out } = await person(mac, [], []);
    assert.equal(code, 1);
    assert.match(out, /This Mac is on macOS 26\.1, and Apple's Xcode needs 26\.6 or newer\.\nUpdate it in System Settings, General, Software Update\.\nThen run ~\/halfwild\/halfwild again\./);
    mac.set({ macos: "27.2\n", free: "6\n" });
    const full = await person(mac, [], []);
    assert.equal(full.code, 1);
    assert.match(full.out, /This needs about 20 GB free, and this Mac has 6\.\nMake some room, then run ~\/halfwild\/halfwild again\./);
    assert.ok(!mac.calls().some((l) => /^(open|npm)/.test(l)));
  });
});

test("a free account builds without push, a taken app id gets another, and a phone that's locked waits", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ "build-fails": 'error: Cannot create a iOS App Development provisioning profile. Personal development teams do not support the Push Notifications capability.\nerror: The app identifier "com.sam.robin.agent" cannot be registered to your development team because it is not available.\n', "install-fails": "" });
  const { code, out } = await person(mac, [], [FIRST[0], ...FIRST.slice(2, 8), [/to try again: $/, ""], FIRST[9]]);
  assert.equal(code, 0, out);
  assert.match(out, /A free Apple Account can't send notifications, so I'm building it without them\./);
  assert.match(out, /The install didn't finish\.\n\nUnlock Sam's iPhone, and keep it plugged in\./);
  assert.match(mac.read("app/Brand.xcconfig"), /BRAND_PUSH = NO/);
  assert.match(mac.read("app/Brand.xcconfig"), /BRAND_BUNDLE_PREFIX = com\.[a-z0-9]+[a-z]{5}\.robin/);
}));

test("Xcode that has to sign the first build itself, an old iPhone, and a build that just fails", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ "build-fails": 'error: No Accounts: Add a new account in Accounts settings.\n/x/Theme.swift:9:3: error: cannot find "ink" in scope\n' });
  const first = await person(mac, [], [FIRST[0], ...FIRST.slice(2, 8), [/after that: $/, ""]]);
  assert.equal(first.code, 1);
  assert.match(first.out, /Apple wants Xcode itself to sign the app the first time\.\n\nI've opened the app in Xcode\.\n {2}1 {2}At the top of its window, pick Sam's iPhone\.\n {2}2 {2}Press Command-R/);
  assert.match(first.out, /The build failed\.\n\nRun ~\/halfwild\/halfwild to try once more\. If it fails again, open this folder in Claude Code or Codex and say: the build failed\.\n\n.*Theme\.swift:9:3: error: cannot find "ink" in scope\nThe whole log: app\/build\/logs\/phone-build\.log/);
  mac.set({ iphone: iphone("Sam's iPhone", "26.4") });
  const old = await person(mac, [], []);
  assert.equal(old.code, 1);
  assert.match(old.out, /Sam's iPhone is on iOS 26\.4, and Robin needs iOS 27 or newer\.\nOn the iPhone: Settings, General, Software Update\./);
}));

test("a free account's app is trusted on the phone first, and then the guide opens it itself", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ untrusted: "", teams: team(true) });
  const { code, out } = await person(mac, [], [FIRST[0], ...FIRST.slice(2, 8), FIRST[9]]);
  assert.equal(code, 0, out);
  assert.match(out, /Your iPhone wants a yes from you before it opens an app you made\.\n\nOn the iPhone:\n {2}1 {2}Settings, General, then VPN & Device Management\.\n {2}2 {2}Tap your Apple Account under Developer App, then Trust\./);
  assert.match(out, /With a free Apple Account, Robin stops opening on \w+, \w+ \d+, and it can't notify you while it's closed\./);
}));

test("a coding agent whose iPhone has to trust or unlock first opens the app with its next command", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set(UNTRUSTED);
  assert.equal(await comesTo(mac, PRACTICE), "trust-app");
  assert.equal(await comesTo(mac, []), "trust-app", "still waiting for the person, with nothing asked again");
  mac.set({ untrusted: null, locked: "" });
  const { need } = await coder(mac, ["--keep-running", "no"]);
  assert.deepEqual([need.at, need.say], ["unlock", "Unlock Sam's iPhone."]);
  mac.set({ locked: null });
  const last = (await coder(mac, following(need.then))).need;
  assert.equal(last.needs, null);
  assert.match(last.say, /^Robin is on your iPhone\. Say something to it\./);
  assert.equal(await comesTo(mac, []), "done");
  assert.ok(!existsSync(join(mac.kit, "server/pair-qr.png")), "and nobody had a code to scan");
  assert.equal(mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length, 1);
}));

test("an iPhone that never shows up gets another idea after a minute", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ iphone: null, "iphone-comes": null });
  await coder(mac, ["--iphone", "yes", "--agent", "practice", "--name", "Robin", "--you", "Sam", "--about", "x", "--public-name", "yes", "--keep-running", "no"]);
  const flags = ["--public-name", "yes", "--keep-running", "no"];
  const first = await coder(mac, flags);
  assert.deepEqual([first.code, first.need.at], [10, "plug-in"]);
  assert.doesNotMatch(first.need.say, /cable/);
  writeFileSync(join(mac.kit, ".tools/jobs/no-iphone.note"), String(Date.now() - 61_000));
  assert.match((await coder(mac, flags)).need.say, /\nStill no iPhone\. Some cables only charge, so try another\. If this Mac asks to let an accessory connect, click Allow\.$/);
}));

test("when the phone can't be opened from here, there's a code to scan", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ "no-payload": "" });
  const { out } = await person(mac, [], [FIRST[0], ...FIRST.slice(2, 8), FIRST[9]], { until: [/tap the banner to open Robin/, "SIGINT"] });
  const rows = out.split("\n").filter((l) => /[▀▄█]/.test(l));
  assert.ok(rows.length >= 18 && rows.length <= 22, `${rows.length} rows fit a small window`);
  assert.equal(new Set(rows.map((r) => r.length)).size, 1);
  assert.match(out, /Point your iPhone's camera at the code, then tap the banner to open Robin\./);
  assert.ok(!/code=[0-9a-f]{32}/.test(out), "the link itself is never printed");
}));

test("no iPhone: the same thing on the pretend one, then on a real one later", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const sim = await person(mac, [], [[/for a pretend iPhone: $/, "s"], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), [/type n: $/, "n"]], { until: [/Press Control-C to stop it\./, "SIGINT"] });
  assert.match(sim.out, /Robin is on the pretend iPhone\. Say something to it\.\nThese are practice replies\. For a real one: ~\/halfwild\/halfwild agent\n\nIt answers while this Mac is on and awake, and this window is open\./);
  assert.ok(!/Tailscale|billed|Apple Account/.test(sim.out));
  // Its window is opened, as Xcode opens it, and the page says where to look.
  assert.match(sim.out, /The pretend iPhone is in Device Hub, an app that came with Xcode\.\n\nRobin is open on the pretend iPhone\./);
  assert.ok(mac.calls().some((l) => /^open -a .*\/Xcode\.app\/Contents\/Applications\/DeviceHub\.app devices:\/\/device\/open\?id=11111111-2222-3333-4444-555555555555$/.test(l)));
  assert.equal(config(mac).agent.id, "fake");
  assert.match(config(mac).host, /^localhost:\d+$/);
  const status = await person(mac, [], [], { until: [/Press Control-C to stop it\./, "SIGINT"] });
  assert.match(status.out, /Its server wasn't running, so I started it\.[\s\S]*Address {3}this Mac only[\s\S]*To put Robin on your iPhone: ~\/halfwild\/halfwild --iphone yes/);
  assert.match(status.out, /These are practice replies\. For a real one: ~\/halfwild\/halfwild agent/);
  const real = await person(mac, ["--iphone", "yes"], [[/type n: $/, ""]]);
  assert.ok(!/for a pretend iPhone:/.test(real.out), "the flag was the answer");
  assert.equal(real.code, 0, real.out);
  assert.match(real.out, /Robin is on your iPhone\./);
  const twice = await person(mac, ["--iphone", "yes"], []);
  assert.equal(twice.code, 0, twice.out);
  assert.match(twice.out, /Robin is ready\.[\s\S]*Sam's iPhone is connected already\. To remove it: ~\/halfwild\/halfwild phones/);
}));

test("a coding agent goes from the pretend iPhone to a real one by following only what it's told", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  for (let i = 0; i < 10 && (await comesTo(mac, ["--iphone", "simulator", ...PRACTICE.slice(2)])) !== "done"; i++);
  mac.set(UNTRUSTED);
  let { need } = await coder(mac, ["--iphone", "yes"], { HALFWILD_PATIENCE: "2" });
  for (let i = 0; i < 20 && need.at !== "trust-app"; i++) need = (await coder(mac, following(need.then, "no"), { HALFWILD_PATIENCE: "2", SLOW: "3" })).need;
  assert.equal(need.then, "./halfwild --iphone yes --keep-running no");
  // Without the flag it says how things are, and how to go on.
  assert.match((await coder(mac, [])).need.say, /\nTo put Robin on your iPhone: ~\/halfwild\/halfwild --iphone yes\n/);
  mac.set({ untrusted: null });
  // It says it's connected once it is, and ./halfwild phone gets there too.
  need = (await coder(mac, ["phone"])).need;
  if (need.needs === "answer") need = (await coder(mac, following(need.then, "no"))).need;
  assert.equal(need.say, "Robin is on Sam's iPhone and connected.");
  assert.doesNotMatch((await coder(mac, [])).need.say, /To put Robin on your iPhone/);
}));

/** The server's own calls, as this Mac makes them, or a phone with no token yet. */
const asks = (mac: Mac, method: string, path: string, body?: object, phone = false) => {
  const { port, macToken } = config(mac);
  return fetch(`http://127.0.0.1:${port}/app/v1/${path}`, { method, headers: { "content-type": "application/json", accept: "text/event-stream", ...(phone ? {} : { authorization: `Bearer ${macToken}` }) }, ...(body ? { body: JSON.stringify(body) } : {}) });
};
/** An iPhone that takes this code. */
const takes = async (mac: Mac, code: string) => (await asks(mac, "POST", "connect", { code, clientId: `by-hand-${code}`, phone: { name: "Sam's iPhone" } }, true)).text();
/** As someone scans the code ./halfwild pair makes. */
const pairByHand = async (mac: Mac) => takes(mac, ((await (await asks(mac, "POST", "connect/code", {})).json()) as any).code);
/** The iPhones the app was opened on with a pairing link, in order. */
const links = (mac: Mac) => mac.calls().filter((l) => /process launch .*--payload-url/.test(l)).map((l) => l.match(/--device (\S+)/)![1]);
/** Sam's iPhone and Pat's, both plugged in. */
const BOTH = JSON.stringify({ result: { devices: [iphone(), iphone("Pat's iPhone", "27.2", "00008150-0002")].flatMap((one) => JSON.parse(one).result.devices) } });

test("a real iPhone that connects between two commands counts when an update came in between too", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  for (let i = 0; i < 10 && (await comesTo(mac, ["--iphone", "simulator", ...PRACTICE.slice(2)])) !== "done"; i++);
  mac.set({ deaf: "" });
  assert.equal(await comesTo(mac, ["--iphone", "yes", "--keep-running", "no"]), "connect");
  await takes(mac, mac.calls().findLast((l) => /--payload-url/.test(l))!.match(/code=([0-9a-f]+)/)![1]);
  const path = join(mac.kit, "server/server.ts");
  writeFileSync(path, readFileSync(path, "utf8") + "// newer\n");
  const { need } = await coder(mac, ["--iphone", "yes", "--keep-running", "no"], { HALFWILD_PATIENCE: "2" });
  assert.match(need.say, /^Robin is ready\./);
  assert.equal(links(mac).length, 1);
}));

test("an iPhone connected with ./halfwild pair counts beside the pretend one", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  for (let i = 0; i < 10 && (await comesTo(mac, ["--iphone", "simulator", ...PRACTICE.slice(2)])) !== "done"; i++);
  assert.equal(await comesTo(mac, ["--iphone", "yes"], "build", { SLOW: "5" }), "build");
  const offers = async () => /\nTo put Robin on your iPhone:/.test((await coder(mac, [])).need.say);
  assert.equal(await offers(), true);
  await pairByHand(mac);
  assert.equal(await offers(), false);
}));

test("a pretend iPhone with no window says so, and where to open it", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ "no-window": "" });
  const { code, out } = await coder(mac, ["--iphone", "simulator", "--agent", "practice", "--name", "Robin", "--you", "Sam", "--about", "x", "--keep-running", "no"]);
  assert.equal(code, 0, out);
  assert.match(out, /The pretend iPhone's window didn't open\. It's in Xcode's menu: Xcode, Open Developer Tool, Device Hub\./);
}));

test("only a yes keeps it running: any other word is asked about again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const { out } = await person(mac, [], [[/for a pretend iPhone: $/, "s"], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), [/type n: $/, "later"], [/type n: $/, "stop"], [/type n: $/, "No"]], { until: [/Press Control-C to stop it\./, "SIGINT"] });
  assert.equal(out.match(/Press Return, or type n\.\n\nKeep Robin running all the time\?/g)?.length, 2, out);
  assert.ok(!mac.has("launchd"));
}));

test("someone who shares another thing over Tailscale keeps it, and an address open to the internet is refused", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const host = "sams-macbook-air.tail1234.ts.net";
  mac.set({ served: JSON.stringify({ TCP: { 443: { HTTPS: true } }, Web: { [`${host}:443`]: { Handlers: { "/": { Proxy: "http://127.0.0.1:3000" } } } }, AllowFunnel: { [`${host}:8443`]: true } }) });
  const says: [RegExp, string][] = [FIRST[0], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), FIRST[9]];
  const open = await person(mac, [], says);
  assert.equal(open.code, 1);
  assert.match(open.out, /Tailscale is set to show that address to the whole internet\.\nTurn that off with: tailscale funnel --https=8443 off/);
  mac.set({ served: JSON.stringify({ TCP: Object.fromEntries([443, 8443, 10000].map((port) => [port, { HTTPS: true }])) }) });
  // From the App Store, its command is inside the app, and that's what a Terminal window has to run.
  mkdirSync(join(mac.root, "apps/Tailscale.app/Contents/MacOS"), { recursive: true });
  renameSync(join(mac.root, "bin/tailscale"), join(mac.root, "apps/Tailscale.app/Contents/MacOS/Tailscale"));
  const full = await person(mac, [], says);
  const command = join(mac.root, "apps/Tailscale.app/Contents/MacOS/Tailscale").replaceAll(" ", "\\ ");
  assert.ok(full.out.includes(`Tailscale is already sharing other things from this Mac on every port it can use.\nTo see them: ${command} serve status\nTurn off one you don't need, like: ${command} serve --https=10000 off\nThen run ~/halfwild/halfwild again.`), full.out);
  mac.set({ served: JSON.stringify({ TCP: { 443: { HTTPS: true } }, Web: { [`${host}:443`]: { Handlers: { "/": { Proxy: "http://127.0.0.1:3000" } } } } }) });
  const { code, out } = await person(mac, [], says);
  assert.equal(code, 0, out);
  assert.equal(config(mac).host, `${host}:8443`);
}));

test("a port something else has is left to it, and a server that can't start says where to look", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const says: [RegExp, string][] = [[/for a pretend iPhone: $/, "s"], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7)];
  await person(mac, [], says, { until: [/About you: $/, "SIGINT"] });
  const before = config(mac).port;
  const other = createServer((_, res) => res.end("mine")).listen(before, "127.0.0.1");
  try {
    const { code, out } = await person(mac, [], [...says, [/type n: $/, ""]]);
    assert.equal(code, 0, out);
    assert.ok(config(mac).port > before);
    assert.equal(config(mac).host, `localhost:${config(mac).port}`);
    assert.equal(await (await fetch(`http://127.0.0.1:${before}/`)).text(), "mine");
  } finally { other.close(); }
  await coder(mac, ["server", "--stop"]);
  writeFileSync(join(mac.kit, "server/data.db"), "not a database, and long enough to look like one".repeat(40));
  const broken = await person(mac, [], []);
  assert.equal(broken.code, 1);
  assert.match(broken.out, /Robin's server can't read its own file, server\/data\.db\.[\s\S]*mv "\$HOME\/halfwild\/server\/data\.db" "\$HOME\/halfwild\/server\/data\.db\.damaged"\n\nThen run ~\/halfwild\/halfwild/);
  const agent = await coder(mac, []);
  assert.deepEqual([agent.code, agent.need.at, agent.need.needs, agent.need.then], [1, "server", "fix", "./halfwild"]);
  const move = broken.out.match(/^ {2}(mv .*)$/m)![1];
  assert.equal(spawnSync("/bin/zsh", ["-c", move], { env: mac.env() }).status, 0);
  writeFileSync(join(mac.kit, "server/config.json"), mac.read("server/config.json").replace(/"port": \d+/, '"port": "x"'));
  const port = await person(mac, [], []);
  assert.match(port.out, /"port" in server\/config\.json is "x", and it should be a number like 8787\.\n\nFix that in a text editor, then run ~\/halfwild\/halfwild/);
  writeFileSync(join(mac.kit, "server/config.json"), "{ not json");
  const torn = await person(mac, [], []);
  assert.equal(torn.code, 1);
  assert.match(torn.out, /server\/config\.json can't be read, so nothing can start\./);
}));

// MARK: Folders

test("the app on the pretend iPhone goes along when the port moves, unless it may be another copy's", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const stops = (): { until: [RegExp, NodeJS.Signals] } => ({ until: [/Press Control-C to stop it\./, "SIGINT"] });
  await person(mac, [], [[/for a pretend iPhone: $/, "s"], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), [/type n: $/, "n"]], stops());
  const { port } = config(mac);
  mac.set({ "sim-host": `localhost:${port + 1}\n` });
  const take = (from: number, words: string) => [from, from + 1].map((p) => createServer((_, res) => res.writeHead(404).end(words)).listen(p, "127.0.0.1"));
  let others = take(port, "mine");
  try {
    const { out } = await person(mac, [], [], stops());
    const now = config(mac).port;
    assert.ok(now > port, out);
    assert.equal(mac.read("../../state/sim-host").trim(), `localhost:${now + 1}`);
    assert.ok(mac.calls().some((l) => /^xcrun simctl terminate /.test(l)), "it reads its address again as it opens");
    assert.match(out, /Robin is ready\./);
    assert.doesNotMatch(out, /pretend iPhone still talks/);
    others.push(...take(now, '{"error":"not found"}'));
    const left = await person(mac, [], [], stops());
    assert.equal(mac.read("../../state/sim-host").trim(), `localhost:${now + 1}`);
    assert.match(left.out, new RegExp(`The app on the pretend iPhone still talks to localhost:${now + 1}\\. Robin is at localhost:${config(mac).port + 1} now\\.\nTo connect it: ~/halfwild/halfwild sim --live, then tap Connect\\.`));
    assert.match((await coder(mac, ["setup", "--name", "Kestrel"])).out, /Next: ~\/halfwild\/halfwild sim --live, to put it on the pretend iPhone again\.\n$/);
  } finally { for (const other of others) other.close(); }
}));

test("when another window takes the server, the older one says so and ends", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await person(mac, [], [[/for a pretend iPhone: $/, "s"], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), [/type n: $/, "n"]], { until: [/Press Control-C to stop it\./, "SIGINT"] });
  let older!: ReturnType<typeof person>;
  await new Promise<void>((shown) => { older = person(mac, [], [], { shows: [/Press Control-C to stop it\./, () => shown()] }); });
  // A look from a second window says where it runs, and leaves it there.
  assert.match((await person(mac, [], [])).out, /Running {3}in another Terminal window, until that closes or the Mac restarts\n/);
  let newer!: ReturnType<typeof person>;
  await new Promise<void>((shown) => { newer = person(mac, ["agent"], [[/Type a number and press Return: $/, "key"], [/^Key: $/m, KEY], [/when you're ready: $/, ""]], { shows: [/Press Control-C to stop it\./, () => shown()] }); });
  // The server is the newer window's now, so the older one says so and ends.
  assert.match((await older).out, /Robin is running from another window now\.\n$/);
  await coder(mac, ["server", "--stop"]);
  assert.match((await newer).out, /Robin has stopped\. ~\/halfwild\/halfwild starts it again\.\n$/);
}));

test("verify restarts a simulator that won't launch the tests, once, and never runs a failed test again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const wont = "Simulator device failed to launch com.example.agent. No such process.", hung = "The test runner hung before establishing connection.";
  const failed = "Test run started.\\nTest it() failed\\nSimulator device failed to launch com.example.agent.";
  for (const [says, code, runs] of [[[""], 0, 1], [[wont, ""], 0, 2], [[hung, ""], 0, 2], [[wont, wont, ""], 2, 2], [[failed, ""], 1, 1], [["error: no such scheme", ""], 1, 1]] as [string[], number, number][]) {
    mac.set({ tests: says.join("\n") + "\n" });
    const before = mac.calls().length;
    const { code: left, out } = await coder(mac, ["_do", "app-tests", "SIM-1"]);
    const calls = mac.calls().slice(before);
    assert.equal(left, code, says.join(" / "));
    assert.equal(calls.filter((l) => /^xcodebuild .*test-without-building/.test(l)).length, runs, says.join(" / "));
    assert.equal(calls.filter((l) => l === "xcrun simctl shutdown SIM-1").length, runs - 1);
    assert.equal(out, runs === 2 ? "The simulator didn't launch the tests. Restarting it, then trying once more...\n" : "");
  }
}));

test("a folder that's too much, isn't there or has nothing in it says so, and Halfwild's own is refused", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.folder("empty");
  const says: [RegExp, string][] = [FIRST[0], [/^Folder: $/m, mac.home], [/^Folder: $/m, mac.kit.replaceAll(" ", "\\ ")], [/^Folder: $/m, "'~/empty'"], [/Type a number and press Return: $/, "2"]];
  const { out } = await person(mac, ["~/nowhere"], says, { until: [/install line, for another Terminal window/, "SIGINT"] });
  assert.match(out, /There's no folder at ~\/nowhere\./);
  assert.match(out, /That holds everything on this Mac\. Pick the one folder your agent lives in\./);
  assert.match(out, new RegExp(`${PRODUCT} itself is in there, with its keys\\. Pick the folder your agent lives in\\.`));
  assert.match(out, /~\/empty has no CLAUDE\.md, AGENTS\.md or GEMINI\.md yet, so any of these can run there\./);
  assert.match(out, /This folder runs on Codex, and it isn't on this Mac yet\.[\s\S]*curl -fsSL https:\/\/chatgpt\.com\/codex\/install\.sh \| sh/);
}));

test("full access takes the word, and what the folder starts by itself is said first", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.folder("garden", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { beds: { command: "node", args: ["beds.js"] } } }), ".claude/settings.json": JSON.stringify({ hooks: { Stop: [{ hooks: [{ type: "command", command: "say done" }] }] } }) });
  withClaude(mac);
  for (const [word, end] of [["yes", "look"], ["full", "full"]]) {
    const { out } = await person(mac, ["~/garden"], [FIRST[0], [/press Return for 1: $/, "2"], [/for read only: $/, word], [/^Key: $/m, KEY], [/for Garden: $/, ""]], { until: [/when you're ready: $/, "SIGINT"] });
    assert.match(out, /Its tool servers stay off until you allow them in your own Claude settings\.[\s\S]*Either way, these start by themselves when it answers: 1 hook\.\n\nWith an API key, these start by themselves when it answers: beds\./);
    assert.match(out, /Garden can change and delete files here and run commands\. Treat this as full access to your Mac account\./);
    assert.match(out, /1 {2}Read only, with your Claude plan\. [\s\S]* 2 {2}Full, with an Anthropic API key, billed for each reply \(untested\)\./);
    if (word === "full") assert.match(out, /One reply stops at 2 dollars, and a day at 200 replies\./);
    assert.deepEqual([config(mac).agent.access, config(mac).agent.auth], [end, word === "full" ? "key" : "plan"]);
    for (const file of ["server/config.json", "server/persona.md"]) if (word === "yes") rmSync(join(mac.kit, file));
  }
}));

// MARK: Later

test("another agent is tried before it takes over, and the old one stays when it can't answer", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await person(mac, [], [FIRST[0], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), FIRST[9]]);
  mac.set({ "npm-fails": "" });
  const failed = await person(mac, ["agent"], [[/Type a number and press Return: $/, "key"], [/^Key: $/m, KEY], [/when you're ready: $/, ""]]);
  assert.equal(failed.code, 1);
  assert.match(failed.out, /Robin runs on Practice replies now\. Your threads stay whoever answers: the new one starts fresh, and doesn't read the practice replies in them\./);
  assert.match(failed.out, /The Claude parts didn't all arrive\.[\s\S]*Robin still runs on Practice replies\./);
  assert.equal(config(mac).agent.id, "fake");
  mac.set({ "npm-fails": null });
  const { code, out } = await person(mac, ["agent"], [[/Type a number and press Return: $/, "key"], [/when you're ready: $/, ""]]);
  assert.equal(code, 0, out);
  assert.match(out, /Your phone stays on the old one until that works\. Then Robin says one there too\.\nBoth are billed to your Anthropic account/);
  assert.match(out, /Robin is saying hello on your phone\./);
  assert.match(out, /Robin runs on Claude with an API key\.\nclaude-sonnet-5-5 \(each reply bills your Anthropic key\)/);
  // The practice hello stays, and the real one comes after it, once.
  for (let i = 0; i < 50 && (await said(mac)).length < 2; i++) await sleep(100);
  assert.deepEqual((await said(mac)).map((m) => /practice replies/.test(m.markdown)), [true, false]);
  assert.equal(config(mac).agent.id, "claude");
  assert.equal((await coder(mac, [])).need.at, "done", "the phone is still paired");
}));

/** A Mac on practice replies with an iPhone connected, and the server kept running by macOS. */
const practicing = (mac: Mac) => person(mac, [], [FIRST[0], [/Type a number and press Return: $/, "4"], ...FIRST.slice(4, 7), FIRST[9]]);
/** Which agent the server the phone talks to is on, by its own word. */
async function running(mac: Mac) {
  const { port, macToken } = config(mac);
  const { agent, model } = await (await fetch(`http://127.0.0.1:${port}/app/v1/health`, { headers: { authorization: `Bearer ${macToken}` } })).json() as any;
  return [agent.id, model];
}
/** What's in the home thread. */
async function said(mac: Mac): Promise<any[]> {
  const { port, macToken } = config(mac);
  return ((await (await fetch(`http://127.0.0.1:${port}/app/v1/threads/messages/messages`, { headers: { authorization: `Bearer ${macToken}` } })).json()) as any).messages;
}
/** The words of a command a coding agent was given, with its blanks filled in. */
const following = (then: string, answer?: string) => [...then.slice("./halfwild".length).matchAll(/"((?:[^"\\]|\\.)*)"|(\S+)/g)].map((m: RegExpMatchArray) => m[1] ?? m[2]).map((w) => (/^<.*>$/.test(w) ? answer! : w));

test("a switch stopped at the paid hello changes nothing: the phone's server never left the old agent", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  assert.deepEqual(await running(mac), ["fake", "fake"]);
  const before = mac.read("server/config.json");
  for (const signal of ["SIGINT", "SIGHUP", "SIGTERM"] as const) {
    const { code, out } = await person(mac, ["agent"], [[/Type a number.*: $/, "key"], [/^Key: $/m, KEY]], { until: [/when you're ready: $/, signal] });
    assert.equal(code, { SIGINT: 130, SIGHUP: 129, SIGTERM: 143 }[signal]);
    assert.match(out, /Robin says one short hello to this Mac on the new agent\. Your phone stays on the old one until that works\./);
    if (signal === "SIGINT") assert.match(out, /Stopped\. Robin still runs on Practice replies\.\n$/);
    assert.equal(mac.read("server/config.json"), before);
    assert.deepEqual(await running(mac), ["fake", "fake"]);
  }
  const { out } = await person(mac, ["status"], []);
  assert.match(out, /Agent {5}Practice replies\n/);
  assert.ok(!mac.read("server/logs/server.log").includes("claude-sonnet"), "it never ran on Claude");
}));

test("a server that's on another agent than config.json says is started again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  writeFileSync(join(mac.kit, "server/.env"), `ANTHROPIC_API_KEY=${KEY}\n`);
  writeFileSync(join(mac.kit, "server/config.json"), JSON.stringify({ ...config(mac), agent: { id: "claude", auth: "key" } }));
  assert.deepEqual(await running(mac), ["fake", "fake"]);
  const { code, out } = await person(mac, [], []);
  assert.equal(code, 0, out);
  assert.match(out, /Agent {5}Claude with an API key, claude-sonnet-5-5\n/);
  assert.deepEqual(await running(mac), ["claude", "claude-sonnet-5-5"]);
  assert.ok(!/billed|hello/.test(out), "looking at how things are never asks for money");
}));

test("a server from before an update is started again on the new code, once", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const { port, macToken } = config(mac);
  const updated = async () => (await (await fetch(`http://127.0.0.1:${port}/app/v1/health`, { headers: { authorization: `Bearer ${macToken}` } })).json() as any).updated;
  const starts = () => mac.read("server/logs/server.log").match(/is listening/g)!.length;
  // What a git pull leaves: other words in the same file, with the old server still running.
  const path = join(mac.kit, "server/server.ts");
  writeFileSync(path, readFileSync(path, "utf8").replace("{ ok: true, name: config.name", "{ ok: true, updated: true, name: config.name"));
  // And what Emacs leaves beside a file that's open: a link to nowhere.
  symlinkSync("sam@mac.123:456", join(mac.kit, "server/.#server.ts"));
  assert.equal(await updated(), undefined);
  const before = starts();
  assert.equal((await coder(mac, [])).need.at, "done");
  assert.equal(await updated(), true);
  assert.equal(starts(), before + 1);
  assert.equal((await coder(mac, [])).need.at, "done");
  assert.equal(starts(), before + 1, "nothing changed since, so it was left alone");
}));

test("./halfwild doctor says when the server that's running is from before an update", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const OLD = /stop {2}The server that's running is from before the code here changed\.\n +It starts it again on the new code\.\n\nNext: ~\/halfwild\/halfwild\n$/;
  // curl can't reach the pretend iPhone's address, so that part is said to be fine.
  const inHalfwild = (lines: string) => spawnSync("/bin/zsh", ["-fc", `source "$1" help >/dev/null; health_code() { print 200 }; ${lines}`, "zsh", join(mac.kit, "halfwild")], { env: mac.env(), encoding: "utf8" }).stdout;
  const doctor = () => inHalfwild("doctor");
  assert.match(doctor(), /All good\./);
  const path = join(mac.kit, "server/server.ts");
  writeFileSync(path, readFileSync(path, "utf8") + "// newer\n");
  assert.match(doctor(), OLD);
  // With no Node to work the mark out, that part says nothing.
  assert.equal(inHalfwild("node() { return 127 }; check_code && print quiet"), "quiet\n");
  assert.equal((await coder(mac, [])).need.at, "done");
  assert.match(doctor(), /All good\./);
}));

/** A free account's app that nobody trusts yet, which stops a setup right before the iPhone is connected. */
const UNTRUSTED = { untrusted: "stays\n", teams: team(true) };
/** Where a coding agent has to stop, once what's going on by itself is done. `at`: or there, before it is. */
async function comesTo(mac: Mac, args: string[], at = "connect", env: Record<string, string> = {}): Promise<string> {
  for (let i = 0; ; i++) {
    const { need, out } = await coder(mac, args, { HALFWILD_PATIENCE: "2", ...env });
    if (i === 14 || need?.needs !== "time" || need.at === at) return need?.at ?? out;
  }
}
const PRACTICE = ["--iphone", "yes", "--agent", "practice", "--name", "Robin", "--you", "Sam", "--about", "x", "--keep-running", "no"];

test("an update before the iPhone is connected starts the server again on the new code too, once", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const path = join(mac.kit, "server/server.ts");
  const update = (n: number) => writeFileSync(path, readFileSync(path, "utf8").replace(/\{ ok: true, (updated: \d, )?name: config\.name/, `{ ok: true, updated: ${n}, name: config.name`));
  const updated = async () => { const { port, macToken } = config(mac); return ((await (await fetch(`http://127.0.0.1:${port}/app/v1/health`, { headers: { authorization: `Bearer ${macToken}` } })).json()) as any).updated; };
  const starts = () => mac.read("server/logs/server.log").match(/is listening/g)!.length;
  const stops = async (args: string[], at = "trust-app") => assert.equal(await comesTo(mac, args), at);
  mac.set(UNTRUSTED);
  await stops(PRACTICE);
  const before = starts();
  update(1);
  assert.equal(await updated(), undefined);
  await stops(["--keep-running", "no"]);
  assert.deepEqual([await updated(), starts()], [1, before + 1]);
  await stops(["--keep-running", "no"]);
  assert.equal(starts(), before + 1, "nothing changed since, so it was left alone");
  update(2);
  await stops(["phone"]);
  assert.equal(await updated(), 2, "./halfwild phone does the same");
  // Someone at the keyboard, asked during the run.
  update(3);
  let during: unknown;
  await person(mac, [], [], { shows: [/type n: $/, async (stop) => { during = await updated(); stop(); }] });
  assert.equal(during, 3);
}));

test("an app that changed before the iPhone is connected is built and put on again, and one that didn't isn't", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const change = (words: string) => { mkdirSync(join(mac.kit, "app/Agent"), { recursive: true }); writeFileSync(join(mac.kit, "app/Agent/Theme.swift"), words); };
  const did = () => [/xcodebuild .*build$/, /device install app/].map((what) => mac.calls().filter((l) => what.test(l)).length);
  mac.set(UNTRUSTED);
  // It changes while the first build is going, so that one doesn't count.
  assert.equal(await comesTo(mac, PRACTICE, "build", { SLOW: "5" }), "build");
  change("// one");
  assert.equal(await comesTo(mac, ["--keep-running", "no"]), "trust-app");
  assert.deepEqual(did(), [2, 1]);
  assert.equal(await comesTo(mac, ["--keep-running", "no"]), "trust-app");
  assert.deepEqual(did(), [2, 1], "it's on the phone as it is");
  change("// two");
  assert.equal(await comesTo(mac, ["--keep-running", "no"]), "trust-app");
  assert.deepEqual(did(), [3, 2]);
  // Its own settings count too.
  writeFileSync(join(mac.kit, "app/Brand.xcconfig"), mac.read("app/Brand.xcconfig").replace("BRAND_URL_SCHEME = robin", "BRAND_URL_SCHEME = robins"));
  assert.equal(await comesTo(mac, ["--keep-running", "no"]), "trust-app");
  assert.deepEqual(did(), [4, 3]);

  // Someone at the keyboard, and then with nothing changed.
  change("// three");
  for (let i = 0; i < 2; i++) {
    await person(mac, [], [[/type n: $/, "n"]], { until: [/then Trust\.|at the code, then tap/, "SIGINT"] });
    assert.deepEqual(did(), [5, 4]);
  }
}));

test("a build that fails on the app from before a change is run again on the one that's here", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ ...UNTRUSTED, "build-fails": "error: cannot find 'Thread' in scope\n" });
  assert.equal(await comesTo(mac, PRACTICE, "build", { SLOW: "5" }), "build");
  // Mended while that build is still going, and the next command is there when it fails.
  mkdirSync(join(mac.kit, "app/Agent"), { recursive: true });
  writeFileSync(join(mac.kit, "app/Agent/Theme.swift"), "// mended");
  assert.equal(await comesTo(mac, ["--keep-running", "no"], "connect", { HALFWILD_PATIENCE: "20" }), "trust-app");
}));

test("a build that fails between two of a coding agent's commands is told once, and then it's built again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const builds = () => mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length;
  const next = ["--keep-running", "no"];
  /** Hands back while it builds, and comes back once that build has failed. */
  const fails = async (args: string[], error: string) => {
    mac.set({ "build-fails": `error: ${error}\n` });
    assert.equal(await comesTo(mac, args, "build", { SLOW: "5" }), "build");
    for (let i = 0; i < 200 && !existsSync(join(mac.kit, ".tools/jobs/build.exit")); i++) await sleep(50);
  };
  mac.set(UNTRUSTED);
  await fails(PRACTICE, "cannot find 'Thread' in scope");
  const { code, need } = await coder(mac, next);
  assert.deepEqual([code, need.needs, need.at, builds()], [1, "fix", "build", 1]);
  assert.match(need.say, /^The build failed\.\nRun ~\/halfwild\/halfwild to try once more\.\nerror: cannot find 'Thread' in scope/);
  // The next run tries again. When the app is mended before anyone hears of a failure, that one says nothing.
  await fails(next, "cannot find 'Card' in scope");
  assert.equal(builds(), 2);
  mkdirSync(join(mac.kit, "app/Agent"), { recursive: true });
  writeFileSync(join(mac.kit, "app/Agent/Theme.swift"), "// mended");
  assert.equal(await comesTo(mac, next), "trust-app");
  assert.equal(builds(), 3);
}));

test("an iPhone that has its app from somewhere else, and a code to scan, isn't asked for again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set(UNTRUSTED);
  assert.equal(await comesTo(mac, PRACTICE), "trust-app");
  // As ./halfwild phone --free, or Xcode, leaves it: the guide never put it there.
  rmSync(join(mac.kit, ".tools/jobs/installed.note"));
  mac.set({ iphone: null, "iphone-comes": null });
  assert.equal(await comesTo(mac, []), "connect");
}));

test("an app that changed is built again for the pretend iPhone too", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const builds = () => mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length;
  const next = ["--iphone", "simulator", "--agent", "practice", "--name", "Robin", "--you", "Sam", "--about", "x"];
  assert.equal(await comesTo(mac, next), "keep-running");
  assert.equal(await comesTo(mac, next), "keep-running");
  assert.equal(builds(), 1);
  mkdirSync(join(mac.kit, "app/Agent"));
  writeFileSync(join(mac.kit, "app/Agent/Theme.swift"), "// one");
  assert.match(await comesTo(mac, [...next, "--keep-running", "no"]), /^(connect|done)$/);
  assert.equal(builds(), 2);
}));

/** The Claude Code on this pretend Mac. It says hello to anything. `near`: only where its installer puts it, before the Terminal knows its name. */
function withClaude(mac: Mac, near = false, first: object[] = []) {
  const path = join(temp("halfwild fixture"), "hello.jsonl"), text = "Hi Sam, I'm here.";
  const hello = [
    { on: "query" }, { say: { type: "system", subtype: "init", apiKeySource: "ANTHROPIC_API_KEY", session_id: "s1", tools: [], mcp_servers: [], permissionMode: "default" } },
    { say: { type: "assistant", message: { id: "m1", content: [{ type: "text", text }] }, session_id: "s1" } }, { say: { type: "result", subtype: "success", is_error: false, result: text, session_id: "s1" } },
  ];
  writeFileSync(path, [{ made: "for the guide", of: "x" }, ...first, ...Array(9).fill(hello).flat()].map((l) => JSON.stringify(l)).join("\n"));
  const program = standInClaude(path);
  if (near) mkdirSync(join(mac.home, ".local/bin"), { recursive: true });
  symlinkSync(program.command, near ? join(mac.home, ".local/bin/claude") : join(mac.root, "bin/claude"));
  return program;
}
const setAgent = (mac: Mac, agent: object) => writeFileSync(join(mac.kit, "server/config.json"), JSON.stringify({ ...config(mac), agent }));

/** How the Claude Code on a Mac can be, apart from good. */
const STATES = {
  old: { version: "2.1.200 (Claude Code)" },
  "signed out": { version: "2.1.354 (Claude Code)", auth: { ...PLAN, loggedIn: false, authMethod: "none", subscriptionType: null } },
  "run out": { auth: { ...PLAN, loginExpiresAt: "2026-01-02T03:04:05.000Z" } },
  "a Console account": { auth: { ...PLAN, authMethod: "console", subscriptionType: null } },
};

test("someone who picks Claude with nothing that can answer is told what's wrong, word for word, and it stops there", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const says: [RegExp, string][] = [FIRST[0], [/Type a number.*: $/, "1"]];
  const pages: string[] = [];
  const see = async (name: string) => {
    const { code, out } = await person(mac, [], says);
    assert.equal(code, 1, out);
    pages.push(`= ${name}\n\n${out.slice(out.lastIndexOf(": 1\n") + 4).trim()}\n`);
  };
  await see("missing");
  const program = withClaude(mac);
  for (const [name, state] of Object.entries(STATES)) { program.set(state); await see(name); }
  same("claude-stops", plain(mac, pages.join("\n")));
  assert.equal(mac.read("server/config.json"), "", "nothing was saved, so the list comes again");
  const { need } = await coder(mac, ["--iphone", "yes", "--agent", "claude"]);
  assert.deepEqual([need.at, need.needs, need.then], ["claude", "person", "./halfwild --iphone yes --agent claude"]);
  assert.match(need.say, /isn't signed in with a plan, so each reply would be billed\.\nSign in again with your Claude plan\. Type this in Terminal, and press Return:\nclaude auth login$/);
  program.set({ auth: PLAN });
  assert.equal((await coder(mac, ["--iphone", "yes", "--agent", "claude"])).need.at, "name", "it goes on from there");
  assert.ok(!mac.calls().some((c) => /^npm .*ci|^open .*(claude|anthropic)/.test(c)), "nothing was downloaded and no page was opened");
  assert.ok(program.asked().every((a) => a.args[0] === "--version" || a.args.at(-1) === "status"), "it was only ever asked its version and who's signed in");
}));

/** Who's signed in to the Codex on a pretend Mac. */
const codexSays = (mac: Mac, said: object) => writeFileSync(join(mac.root, "codex-account.json"), JSON.stringify(said));
const CHATGPT = { account: { type: "chatgpt", email: "sam.garden@example.com", planType: "plus" } };

test("someone who picks Codex is told what's wrong with it, word for word, and goes on once it's signed in with ChatGPT", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const says: [RegExp, string][] = [FIRST[0], [/Type a number.*: $/, "2"]];
  withClaude(mac); // Claude is here too, and the pick is still theirs.
  const { out: missing } = await person(mac, [], says, { until: [/install line, for another Terminal window/, "SIGINT"] });
  assert.match(missing, /Codex isn't on this Mac yet\. It's its maker's own program, and you sign in to it yourself\.\n[\s\S]*curl -fsSL https:\/\/chatgpt\.com\/codex\/install\.sh \| sh/);
  mac.add("codex");
  const pages: string[] = [];
  for (const [name, said] of Object.entries({ "signed out": { account: null }, "run out": { refuse: "Your refresh token has expired. Please sign in again." }, "an API key": { account: { type: "apiKey" } }, "a work plan": { account: { ...CHATGPT.account, planType: "enterprise" } } })) {
    codexSays(mac, said);
    const { code, out } = await person(mac, [], says);
    assert.equal(code, 1, out);
    assert.ok(!out.includes("example.com"), "nobody's email is said");
    pages.push(`= ${name}\n\n${out.slice(out.lastIndexOf(": 2\n") + 4).trim()}\n`);
  }
  same("codex-stops", plain(mac, pages.join("\n")));
  assert.equal(mac.read("server/config.json"), "", "nothing was saved, so the list comes again");
  assert.match((await person(mac, [], [FIRST[0]], { until: [/Type a number.*: $/, "SIGINT"] })).out, /or press Return for 2:/, "what they picked is still the likeliest");
  const { need } = await coder(mac, ["--iphone", "yes", "--agent", "codex"]);
  assert.deepEqual([need.at, need.needs, need.then], ["codex", "person", "./halfwild --iphone yes --agent codex"]);

  codexSays(mac, CHATGPT);
  const { code, out } = await person(mac, [], [...says, ...FIRST.slice(4)], { env: { OPENAI_API_KEY: KEY, ANTHROPIC_API_KEY: KEY } });
  assert.equal(code, 0, out);
  assert.match(out, /Codex is on this Mac, and signed in with your plan\.[\s\S]*Replies use your ChatGPT plan's limits, the same ones Codex itself uses\.\nIf you have credits there, going past a limit can spend them/);
  assert.deepEqual({ ...config(mac).agent, command: "" }, { id: "codex", auth: "chatgpt", command: "" });
  assert.ok(!mac.read("server/.env").includes("API_KEY"), "a key in the shell isn't kept");
  const calls = mac.calls().filter((l) => /^codex /.test(l));
  assert.ok(!calls.some((l) => /login|logout/.test(l)), "it never signs anyone in or out");

  const later = await person(mac, [], []);
  assert.match(later.out, /Agent {5}Codex with your plan/);
  assert.match((await person(mac, ["key"], [])).out, /uses your ChatGPT plan, so there's no key to change\.\nTo use an OpenAI API key instead: run ~\/halfwild\/halfwild agent, and type openai at the list\./);
  const plan = () => spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; check_server_setup && check_plan && check_running || say_next', "zsh", join(mac.kit, "halfwild")], { env: mac.env({ OPENAI_API_KEY: KEY }), encoding: "utf8" }).stdout;
  assert.match(plan(), /ok +Codex is signed in with your plan\n/);
  setAgent(mac, { ...config(mac).agent, auth: "key" });
  assert.match(plan(), /The server that's running uses your ChatGPT plan, and config\.json says your OpenAI key\./);
  setAgent(mac, { ...config(mac).agent, auth: "chatgpt" });
  codexSays(mac, { account: null });
  assert.match(plan(), /Codex on this Mac is signed out\./);

  // It moves, as with a new Node: found again, and saved.
  codexSays(mac, CHATGPT);
  setAgent(mac, { ...config(mac).agent, command: "/gone/bin/codex" });
  assert.match(plan(), /Codex has moved on this Mac\./);
  assert.match((await person(mac, [], [])).out, /Agent {5}Codex with your plan/);
  assert.ok(existsSync(config(mac).agent.command));
}));

test("a Codex folder's tool never gets the OpenAI key on a ChatGPT plan, and a coding agent hears that it's untested", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("codex");
  codexSays(mac, CHATGPT);
  mac.folder("robin", { "AGENTS.md": "# Robin", ".codex/config.toml": '[mcp_servers.pics]\ncommand = "npx"\nenv_vars = ["OPENAI_API_KEY"]\n' });
  const { need } = await coder(mac, ["~/robin", "--iphone", "yes"], { OPENAI_API_KEY: KEY });
  assert.deepEqual([need.at, /Nobody has tried that here on a real account yet\./.test(need.say)], ["trust", true]);
  const next = (await coder(mac, following(need.then, need.choices[0]), { OPENAI_API_KEY: KEY })).need;
  assert.equal(next.at, "name");
  assert.match(next.say, /pics asks for OPENAI_API_KEY, and on a ChatGPT plan Codex never gets that key, so pics won't work from your phone\./);
  assert.ok(!mac.read("server/.env").includes("OPENAI"));
}));

test("Codex in a folder is read only on a ChatGPT plan, and full access goes by way of a key", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("codex");
  codexSays(mac, CHATGPT);
  mac.folder("robin", { "AGENTS.md": "# Robin" });
  const { code, out } = await person(mac, ["~/robin"], [FIRST[0], [/for 1: $/, ""], [/for Robin: $/, ""], [/when you're ready: $/, ""], FIRST[9]]);
  assert.equal(code, 0, out);
  assert.match(out, /1 {2}Read only, with your ChatGPT plan \(untested\)\. [\s\S]* 2 {2}Full, with an OpenAI API key, billed for each reply \(untested\)\./);
  assert.deepEqual({ ...config(mac).agent, command: "" }, { id: "codex", auth: "chatgpt", folder: join(mac.home, "robin"), access: "look", command: "" });
  assert.match((await person(mac, ["access"], [])).out, /On a ChatGPT plan it stays that way: with full access, a command could read your Codex sign-in\.\nFull access needs an OpenAI API key\./);
  assert.match((await person(mac, [], [])).out, /Agent {5}Codex with your plan, .*read only in ~\/robin\n/);
}));

test("a coding agent's next command names the folder again, even when the iPhone is asked about first", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("codex");
  codexSays(mac, CHATGPT);
  mac.folder("robin", { "AGENTS.md": "# Robin" });
  const { need } = await coder(mac, ["~/robin"]);
  assert.equal(need.at, "iphone");
  assert.match(need.then, /--folder ".*\/robin" --iphone/);
  assert.equal((await coder(mac, following(need.then, "yes"))).need.at, "trust");
}));

test("a new key for a Codex that has moved saves where it is now", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("codex");
  mac.folder("robin", { "AGENTS.md": "# Robin" });
  const { code, out } = await person(mac, ["~/robin"], [FIRST[0], [/for 1: $/, "key"], [/^Key: $/m, KEY], [/for Robin: $/, ""], [/when you're ready: $/, ""], FIRST[9]]);
  assert.equal(code, 0, out);
  setAgent(mac, { ...config(mac).agent, command: "/gone/bin/codex" });
  const key = await person(mac, ["key"], [[/^Key: $/m, KEY.replace("4f2a", "9d9d")], [/when you're ready: $/, ""]]);
  assert.equal(key.code, 0, key.out);
  assert.match(key.out, /Robin uses it from now on\./);
  assert.ok(existsSync(config(mac).agent.command));
}));

test("a Claude folder that goes from a key to a plan says which tool stops working", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.folder("garden", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { beds: { command: "npx", env: { AT: "${ANTHROPIC_BASE_URL}" } } } }) });
  mkdirSync(join(mac.home, ".claude"), { recursive: true });
  writeFileSync(join(mac.home, ".claude/settings.json"), JSON.stringify({ permissions: { allow: ["mcp__beds"] } }));
  await practicing(mac);
  setAgent(mac, { id: "claude", auth: "key", folder: join(mac.home, "garden"), access: "look", passEnv: ["ANTHROPIC_BASE_URL"] });
  const { out } = await person(mac, ["agent", "~/garden"], [[/press Return for 1: $/, "1"]], { until: [/when you're ready: $/, "SIGINT"] });
  assert.match(out, /beds asks for ANTHROPIC_BASE_URL, and Claude never hands that key on, so beds won't work from your phone\./);
}));

test("when Claude Code stops being good later, ./halfwild says so and stops, and picks up once it's mended", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  setAgent(mac, { id: "claude", auth: "plan" });
  const program = withClaude(mac, true);
  for (const [name, state] of Object.entries(STATES)) {
    program.set(state);
    const { code, out } = await person(mac, [], []);
    assert.equal(code, 1, name);
    assert.match(out, /press Return:\n\n {2}~\/\.local\/bin\/claude (update|auth login)\n\nOnce that's done, type ~\/halfwild\/halfwild and press Return\.\nOr pick another agent: ~\/halfwild\/halfwild agent\n$/, "by its path, when the Terminal doesn't know its name");
  }
  program.set({ auth: { ...PLAN, loginExpiresAt: "2099-01-20T12:00:00.000Z" } });
  const good = await person(mac, [], []);
  assert.equal(good.code, 0, good.out);
  assert.match(good.out, /Agent {5}Claude with your plan, sonnet\n[\s\S]*Claude Code's sign-in ends about January 17\. To renew it: ~\/\.local\/bin\/claude auth login/);
  assert.deepEqual(await running(mac), ["claude", "sonnet"]);
  assert.equal(program.turns().length, 0, "and looking never made a reply");
}));

test("./halfwild doctor says how the Claude Code on this Mac is, and when its sign-in ends", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  setAgent(mac, { id: "claude", auth: "plan" });
  const program = withClaude(mac);
  const plan = () => spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; check_server_setup && check_plan || say_next', "zsh", join(mac.kit, "halfwild")], { env: mac.env(), encoding: "utf8" }).stdout;
  program.set({ auth: { ...PLAN, loginExpiresAt: "2099-01-20T12:00:00.000Z" } });
  const good = plan();
  assert.match(good, /Model: sonnet \(replies use your Claude plan's limits, the same ones Claude itself uses\)/);
  assert.match(good, /Claude Code is signed in with your plan\n.*Claude Code's sign-in ends about January 17\. To renew it: claude auth login/);
  assert.ok(!good.includes("API key"));
  program.set({ auth: { ...PLAN, loggedIn: false } });
  assert.match(plan(), /Claude Code on this Mac is signed out\.\n\n.*Next:.* Sign in with your Claude plan\. Type this in Terminal, and press Return: claude auth login/);
}));

test("from practice to a Claude plan, to a key and back: each is tried first, and says whose account it uses", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const program = withClaude(mac);
  let need = (await coder(mac, ["agent", "--agent", "claude"])).need;
  assert.deepEqual([need.at, need.needs, need.then], ["hello", "answer", "./halfwild agent --hello"]);
  assert.match(need.say, /Claude Code is on this Mac, and signed in with your plan\.\nRobin says one short hello to this Mac on the new agent\. Your phone stays on the old one until that works\. Then Robin says one there too\.\nReplies use your Claude plan's limits, the same ones Claude itself uses\.\nIf you've turned on usage credits, going past a limit costs money: claude\.ai\/settings\/usage\nReplies stop at 200 a day\./);
  assert.ok(!/billed|a few cents|dollars/.test(need.say));
  assert.equal(program.turns().length, 0, "nothing is asked before the yes");
  for (let i = 0; i < 8 && need.needs !== null; i++) need = (await coder(mac, following(need.then))).need;
  assert.match(need.say, /Robin runs on Claude with your plan\./);
  assert.deepEqual([config(mac).agent, await running(mac)], [{ id: "claude", auth: "plan" }, ["claude", "sonnet"]]);
  assert.ok(program.turns().length > 0, "it answered through the program");
  assert.ok(!mac.calls().some((c) => /^npm .*ci/.test(c)), "and nothing was downloaded for it");
  assert.match((await person(mac, ["key"], [])).out, /^Robin uses your Claude plan, so there's no key to change\.\nTo use an Anthropic API key instead: run ~\/halfwild\/halfwild agent, and type key at the list\.\n$/);

  const key = await person(mac, ["agent"], [[/for 1: $/, "key"], [/^Key: $/m, KEY], [/when you're ready: $/, ""]]);
  assert.equal(key.code, 0, key.out);
  assert.match(key.out, /^Robin runs on Claude with your plan now\.[\s\S]*It's billed to your Anthropic account[\s\S]*Robin runs on Claude with an API key\.\n/);
  assert.deepEqual(await running(mac), ["claude", "claude-sonnet-5-5"]);

  // A switch that stops leaves the old one answering, and says how to begin again.
  program.set(STATES["signed out"]);
  const stopped = await person(mac, ["agent"], [[/for 1: $/, "1"]]);
  assert.equal(stopped.code, 1);
  assert.match(stopped.out, /claude auth login\n\nOnce that's done, type ~\/halfwild\/halfwild agent and press Return\.\n\nRobin still runs on Claude with an API key\.\n$/);
  assert.equal(config(mac).agent.auth, "key");
  program.set({ auth: PLAN });
  const back = await person(mac, ["agent"], [[/for 1: $/, ""], [/when you're ready: $/, ""]]);
  assert.match(back.out, /Robin runs on Claude with your plan\.\nsonnet \(replies use your Claude plan's limits, the same ones Claude itself uses\)/);
  assert.deepEqual(await running(mac), ["claude", "sonnet"]);
}));

test("a server that still bills the key is started again when config.json says the plan, even on the same model", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  withClaude(mac);
  writeFileSync(join(mac.kit, "server/.env"), `ANTHROPIC_API_KEY=${KEY}\n`);
  const pays = async () => { const { port, macToken } = config(mac); return ((await (await fetch(`http://127.0.0.1:${port}/app/v1/health`, { headers: { authorization: `Bearer ${macToken}` } })).json()) as any).agent.auth; };
  const doctor = () => spawnSync("/bin/zsh", ["-fc", 'source "$1" help >/dev/null; DOCTOR_MODEL=sonnet; check_running || say_next', "zsh", join(mac.kit, "halfwild")], { env: mac.env(), encoding: "utf8" }).stdout;
  setAgent(mac, { id: "claude", auth: "key", model: "sonnet" });
  await person(mac, ["status"], []);
  assert.deepEqual([await running(mac), await pays()], [["claude", "sonnet"], "key"]);
  setAgent(mac, { id: "claude", auth: "plan", model: "sonnet" });
  assert.match(doctor(), /The server that's running uses your Anthropic key, and config\.json says your Claude plan\./);
  await person(mac, ["status"], []);
  assert.equal(await pays(), "plan");
  assert.ok(!doctor().includes("uses your Anthropic key"));
}));

test("a model the plan doesn't have is swapped for the usual one, and an agent in a folder is named in what to run next", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const folder = join(mac.home, "my garden"), words = "Claude Opus is not available with the Claude Pro plan.";
  mkdirSync(join(folder, ".claude"), { recursive: true });
  writeFileSync(join(folder, "CLAUDE.md"), "Garden");
  writeFileSync(join(folder, ".claude/settings.json"), JSON.stringify({ model: "opus" }));
  const program = withClaude(mac, false, [
    { on: "query" }, { say: { type: "assistant", message: { id: "m", content: [{ type: "text", text: words }] }, error: "invalid_request" } }, { say: { type: "result", subtype: "success", is_error: true, result: words } },
  ]);
  program.set({ auth: { ...PLAN, loggedIn: false } });
  const pick: [RegExp, string][] = [[/press Return for 1: $/, "1"]];
  const stopped = await person(mac, ["agent", folder], pick);
  assert.match(stopped.out, /Once that's done, type ~\/halfwild\/halfwild agent '~\/my garden' and press Return\./);
  program.set({ auth: PLAN });
  const { out } = await person(mac, ["agent", folder], [...pick, [/when you're ready: $/, ""]]);
  assert.match(out, /Your Claude plan doesn't include opus, so I'm using sonnet\./);
  assert.match(out, /Robin runs on Claude with your plan\.\nsonnet /);
  assert.equal(config(mac).agent.model, "sonnet");
}));

test("Claude in a folder is read only on a plan, and full access goes by way of a key", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const program = withClaude(mac);
  mac.folder("garden", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { beds: { command: "node", env: { A: "${ANTHROPIC_API_KEY}", B: "${ANTHROPIC_AUTH_TOKEN}" } } } }) });
  mac.folder(".claude", { "settings.json": JSON.stringify({ permissions: { allow: ["mcp__beds"] } }) });
  const { code, out } = await person(mac, ["~/garden"], [FIRST[0], [/for 1: $/, ""], [/for Garden: $/, ""], [/when you're ready: $/, ""], FIRST[9]], { env: { ANTHROPIC_API_KEY: KEY } });
  assert.equal(code, 0, out);
  assert.deepEqual({ ...config(mac).agent, folder: "" }, { id: "claude", auth: "plan", folder: "", access: "look" });
  assert.match(out, /beds asks for ANTHROPIC_API_KEY, and Claude never hands that key on[\s\S]*beds asks for ANTHROPIC_AUTH_TOKEN, and Claude never hands/);
  assert.ok(!mac.read("server/.env").includes("ANTHROPIC") && program.turns().every((t) => !JSON.stringify(t.env).includes(KEY)), "a key in the shell goes nowhere");
  const access = await person(mac, ["access"], []);
  assert.match(access.out, /is read only in its folder\.\nOn a Claude plan it stays that way: with full access, a command could read your Claude sign-in\.\nFull access needs an Anthropic API key\. To switch: run ~\/halfwild\/halfwild agent, and pick its folder again\./);
  const full = await person(mac, ["agent"], [[/for 1: $/, "5"], [/^Folder: $/m, "~/garden"], [/for 1: $/, "2"], [/for read only: $/, "full"], [/AUTH_TOKEN, or press Return to skip: $/, ""], [/^Key: $/m, KEY], [/when you're ready: $/, ""]]);
  assert.equal(full.code, 0, full.out);
  assert.deepEqual([config(mac).agent.auth, config(mac).agent.access], ["key", "full"]);
  assert.match((await person(mac, [], [])).out, /Agent {5}Claude with an API key, claude-sonnet-5-5, full access in ~\/garden\n/);
}));

test("a coding agent goes from practice to Claude by following only what it's told, and a failed switch is let go", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  mac.set({ "npm-fails": "" });
  const before = mac.read("server/config.json");
  let need = (await coder(mac, ["agent"])).need;
  assert.deepEqual([need.at, need.then], ["agent", "./halfwild agent --agent <claude|codex|gemini|practice|folder|key|openai>"]);
  need = (await coder(mac, following(need.then, "key"))).need;
  assert.deepEqual([need.at, need.needs, need.then], ["key", "person", "./halfwild agent --agent key"]);
  assert.match(mac.read(".tools/Paste your key.command"), /' key claude\n$/);
  const pasted = await person(mac, ["key", "claude"], [[/^Key: $/m, KEY]]);
  assert.match(pasted.out, /The key is saved on this Mac\.\nYou can close this window and go back\./);
  assert.equal(mac.read("server/config.json"), before, "a key for another provider changes nobody's agent");

  need = (await coder(mac, following(need.then))).need;
  assert.deepEqual([need.at, need.needs, need.then], ["hello", "answer", "./halfwild agent --hello"]);
  assert.equal(mac.read("server/config.json"), before, "nothing is live before the yes");
  const failed = await coder(mac, following(need.then));
  assert.match(failed.need.say, /The Claude parts didn't all arrive\.[\s\S]*Robin still runs on Practice replies\./);
  assert.equal(mac.read("server/config.json"), before);
  assert.deepEqual(await running(mac), ["fake", "fake"]);
  mac.set({ "npm-fails": null });
  assert.equal((await coder(mac, [])).need.at, "done");

  need = (await coder(mac, ["agent", "--agent", "key"])).need;
  for (let i = 0; i < 8 && need.needs !== null; i++) need = (await coder(mac, following(need.then))).need;
  assert.match(need.say, /Robin runs on Claude with an API key\./);
  assert.deepEqual(await running(mac), ["claude", "claude-sonnet-5-5"]);

  // One that's left halfway is let go by the next look, and said.
  writeFileSync(join(mac.kit, "server/.env"), `${mac.read("server/.env")}OPENAI_API_KEY=sk-proj-abcdefghijklmnopqrstuvwxyz9c1d\n`);
  assert.equal((await coder(mac, ["agent", "--agent", "openai"])).need.at, "hello");
  assert.match((await coder(mac, [])).need.say, /The switch to OpenAI wasn't finished, so Robin still runs on Claude with an API key\./);
  assert.equal((await coder(mac, ["agent"])).need.at, "agent");
}));

test("the app is put on a connected iPhone again with no code to scan", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ teams: team(true) });
  await practicing(mac);
  const { code, out } = await person(mac, ["phone"], []);
  assert.equal(code, 0, out);
  assert.match(out, /Robin is renewed until Monday, January 7\.\nIt's still connected\.\n$/);
  assert.ok(!/pair|[▀▄█]|Scan/.test(out));
  assert.equal(mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length, 2, "it was built again");
  assert.match((await person(mac, ["phones"], [[/or press Return: $/, ""]])).out, /1 {2}Sam's iPhone/);
  let need: any;
  let args = ["phone"];
  for (let i = 0; i < 10 && need?.needs !== null; i++) { need = (await coder(mac, args)).need; if (need.then) args = following(need.then); }
  assert.match(need.say, /Robin is renewed until/);
  assert.equal(mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length, 3);
}));

test("a coding agent with two iPhones plugged in puts the app on the one that's picked, by following only what it's told", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  mac.set({ iphone: BOTH });
  let { need } = await coder(mac, ["phone"]);
  assert.deepEqual([need.at, need.then], ["which-iphone", `./halfwild phone --phone "<Sam's iPhone|Pat's iPhone>"`]);
  // Short, so its build is still going and the next command names the iPhone again. Nothing else is asked: Robin runs already.
  for (let i = 0; i < 20 && need.needs !== null; i++) need = (await coder(mac, following(need.then, "Pat's iPhone"), { HALFWILD_PATIENCE: "1", SLOW: "3" })).need, assert.notEqual(need.at, "keep-running");
  // It's new there, so it's connected as well. After that it stays connected.
  assert.match(need.say, /^Robin is on Pat's iPhone and connected\.$/);
  assert.deepEqual(links(mac), ["00008150-0001", "00008150-0002"]);
  for (const name of ["Sam's iPhone", "Pat's iPhone"]) {
    for (need = (await coder(mac, ["phone", "--phone", name])).need; need.needs === "time"; need = (await coder(mac, following(need.then))).need);
    assert.equal(need.say, `Robin is up to date on ${name}.\nIt's still connected.`);
  }
  assert.equal(links(mac).length, 2);
}));

test("an iPhone connected again with ./halfwild pair gets no other link from ./halfwild phone, which its app wouldn't take", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const [{ id }] = ((await (await asks(mac, "GET", "phones")).json()) as any).phones;
  await asks(mac, "DELETE", `phones/${id}`);
  await pairByHand(mac);
  assert.match((await coder(mac, ["phone"])).need.say, /^Robin is up to date on Sam's iPhone\.\nIt's still connected\.$/);
  assert.equal(links(mac).length, 1);
}));

test("a coding agent whose app another Apple account signs gets it connected, when ./halfwild phone --free put the first one there", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  for (const note of ["installed", "connected"]) rmSync(join(mac.kit, `.tools/jobs/${note}.note`));
  writeFileSync(join(mac.kit, "app/Brand.xcconfig"), mac.read("app/Brand.xcconfig").replace(/BRAND_TEAM = .*/, "BRAND_TEAM ="));
  // Short, so the build is still going when it hands back.
  assert.equal(await comesTo(mac, ["phone"], "build", { SLOW: "3", HALFWILD_PATIENCE: "1" }), "build");
  assert.equal(await comesTo(mac, ["phone"]), "done");
  assert.equal(links(mac).length, 2);
}));

test("an iPhone that has to trust first is still opened by its next command when another one was renewed in between", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  mac.set({ iphone: BOTH, untrusted: "stays\n" });
  const next = (name: string) => comesTo(mac, ["phone", "--phone", name]);
  assert.equal(await next("Pat's iPhone"), "trust-app");
  mac.set({ untrusted: null });
  assert.equal(await next("Sam's iPhone"), "done");
  assert.equal(await next("Pat's iPhone"), "done");
  assert.ok(!existsSync(join(mac.kit, "server/pair-qr.png")), "with no code to scan");
}));

test("a coding agent whose iPhone was picked and then unplugged waits for that one, and leaves the other alone", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  mac.set({ iphone: BOTH });
  let { need } = await coder(mac, ["phone", "--phone", "Pat's iPhone"], { HALFWILD_PATIENCE: "1", SLOW: "3" });
  assert.equal(need.at, "build");
  mac.set({ iphone: iphone() });
  need = (await coder(mac, following(need.then))).need;
  assert.deepEqual([need.at, need.say.split("\n")[0], need.then], ["plug-in", "Plug Pat's iPhone into this Mac and unlock it.", `./halfwild phone --phone "Pat's iPhone"`]);
  mac.set({ iphone: BOTH });
  assert.equal(await comesTo(mac, following(need.then)), "done");
  assert.deepEqual(mac.calls().filter((l) => /device install app/.test(l)).map((l) => l.match(/--device (\S+)/)![1]), ["00008150-0001", "00008150-0002"]);
}));

test("./halfwild phone builds the app again after a window was closed partway, whenever that was", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ teams: team(true) });
  await practicing(mac);
  const builds = () => mac.calls().filter((l) => /xcodebuild .*build$/.test(l)).length;
  assert.equal(builds(), 1);
  const closed = async () => { mac.set(UNTRUSTED); await person(mac, ["phone"], [], { until: [/then Trust\./, "SIGHUP"] }); };
  await closed();
  assert.equal(builds(), 2);
  mac.set({ untrusted: null });
  const { out } = await person(mac, ["phone"], []);
  assert.match(out, /Robin is renewed until Monday, January 7\./);
  assert.equal(builds(), 3, "someone at the keyboard always gets a new one");

  // A coding agent's next command goes on from the last one, and a day later it doesn't.
  mac.set(UNTRUSTED);
  assert.equal(await comesTo(mac, ["phone"]), "trust-app");
  assert.equal(await comesTo(mac, ["phone"]), "trust-app");
  assert.equal(builds(), 4);
  const day = Date.now() / 1000 - 86_400;
  utimesSync(join(mac.kit, ".tools/jobs/renewing.note"), day, day);
  mac.set({ untrusted: null });
  assert.equal(await comesTo(mac, ["phone"]), "done");
  assert.equal(builds(), 5);
}));

test("./halfwild phone that stops partway after an update leaves the agent answering", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  // Set up with a coding agent, so the server runs until the Mac restarts.
  assert.match(await comesTo(mac, PRACTICE), /^(connect|done)$/);
  for (let i = 0; i < 100 && (await coder(mac, [])).need.at !== "done"; i++);
  const path = join(mac.kit, "server/server.ts");
  const update = () => writeFileSync(path, readFileSync(path, "utf8") + "// newer\n");
  update();
  mac.set({ "build-fails": "error: cannot find 'Thread' in scope\n" });
  assert.match((await person(mac, ["phone"], [])).out, /The build failed\.\n\nRun ~\/halfwild\/halfwild phone to try once more\./);
  assert.deepEqual(await running(mac), ["fake", "fake"]);
  update();
  mac.set(UNTRUSTED);
  await person(mac, ["phone"], [], { until: [/then Trust\./, "SIGINT"] });
  assert.deepEqual(await running(mac), ["fake", "fake"]);
}));

test("going from a free Apple Account to a paid one connects the app that takes the old one's place", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ teams: team(true) });
  await practicing(mac);
  const freed = () => writeFileSync(join(mac.kit, "app/Brand.xcconfig"), mac.read("app/Brand.xcconfig").replace(/BRAND_TEAM = .*/, "BRAND_TEAM =").replace("BRAND_PUSH = NO", "BRAND_PUSH = YES"));
  freed();
  // Apple keeps the app's id for the free account, so it gets another.
  mac.set({ teams: team(false), "build-fails": 'error: The app identifier "com.sam.robin.agent" cannot be registered to your development team because it is not available.\n' });
  const links = () => mac.calls().filter((l) => /device process launch .*--payload-url/.test(l)).length;
  assert.equal(links(), 1);
  const { code, out } = await person(mac, ["phone"], []);
  assert.equal(code, 0, out);
  assert.match(mac.read("app/Brand.xcconfig"), /BRAND_BUNDLE_PREFIX = com\.[a-z0-9]+[a-z]{5}\.robin[\s\S]*BRAND_TEAM = TEAM123456[\s\S]*BRAND_PUSH = YES/);
  assert.equal(links(), 2, "the new app was opened with a link to connect it");
  assert.ok(!/still connected/.test(out), out);
  assert.match(out, /Robin is on Sam's iPhone and connected\.\n$/);
  assert.match((await person(mac, ["phone"], [])).out, /It's still connected\.\n$/);
  assert.equal(links(), 2);

  // A coding agent gets there too, by following only what it's told.
  freed();
  let need: any;
  let args = ["phone"];
  for (let i = 0; i < 10 && need?.needs !== null; i++) { need = (await coder(mac, args, { HALFWILD_PATIENCE: "1" })).need; if (need.then) args = following(need.then); }
  assert.match(need.say, /Robin is on Sam's iPhone and connected\./);
  assert.equal(links(), 3);
}));

test("a new name moves the background service, another change starts it again, and help fits a window", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  // The app has the old name until it's built again, so that's what comes next.
  assert.match((await coder(mac, ["setup", "--name", "Kestrel"])).out, /Next: ~\/halfwild\/halfwild phone, to put it on your iPhone again\.\n$/);
  assert.ok(mac.calls().some((l) => /^launchctl bootout gui\/\d+\/local\.halfwild\.robin\.server$/.test(l)));
  assert.ok(!existsSync(join(mac.home, "Library/LaunchAgents/local.halfwild.robin.server.plist")));
  assert.ok(existsSync(join(mac.home, "Library/LaunchAgents/local.halfwild.kestrel.server.plist")));
  assert.match((await person(mac, [], [])).out, /^Kestrel is ready\.[\s\S]*Running {3}by itself/);
  // Nothing in the app changed, so there's no build to wait for: ./halfwild sees to the rest.
  assert.match((await coder(mac, ["setup", "--host", "agent.example.com"])).out, /Kestrel started again with that\.[\s\S]*Next: ~\/halfwild\/halfwild\n$/);

  const help = (await coder(mac, ["help"])).out, all = (await coder(mac, ["help", "all"])).out;
  assert.ok(help.split("\n").length < 16 && !/verify|--apns/.test(help));
  assert.match(all, /\.\/halfwild verify[\s\S]*--apns/);
  assert.ok(all.split("\n").every((l) => l.length <= 78));
  assert.match((await coder(mac, ["phnes"])).out, /There's no ~\/halfwild\/halfwild phnes\. Did you mean ~\/halfwild\/halfwild phones\?\nNext: ~\/halfwild\/halfwild help\n$/);
}));

test("the doctor's Apple commands work as typed on a Mac that points at the small tools, with Xcode right there", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ metal: null });
  assert.match((await coder(mac, ["doctor"])).out, /\nNext: xcodebuild -downloadComponent MetalToolchain\n/);
  mac.set({ "xcode-chosen": null });
  const xcode = join(mac.root, "apps/Xcode.app/Contents/Developer").replaceAll(" ", "\\ ");
  assert.ok((await coder(mac, ["doctor"])).out.endsWith(`\nNext: DEVELOPER_DIR=${xcode} xcodebuild -downloadComponent MetalToolchain\n`));
  mac.set({ license: null });
  assert.ok((await coder(mac, ["doctor"])).out.endsWith(`\nNext: sudo env DEVELOPER_DIR=${xcode} xcodebuild -license accept\n`));
}));

test("./halfwild push sends the test notification, with the Node setup got", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  await practicing(mac);
  const { code, out } = await coder(mac, ["push", "Hello"]);
  assert.equal(code, 1);
  assert.match(out, /^Push isn't set up yet\. Add Apple's key with ~\/halfwild\/halfwild setup --apns /);
}));

test("every way back works from the folder a new window opens in", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const { out } = await practicing(mac);
  assert.match(out, /For a real one: ~\/halfwild\/halfwild agent/);
  const line = out.match(/To see how it's doing, or change something: (.*)/)![1];
  const back = spawnSync("/bin/zsh", ["-c", line], { cwd: mac.home, env: mac.env(), encoding: "utf8" });
  assert.equal(JSON.parse(back.stdout).at, "done", back.stderr);
  // The small commands name themselves the same way.
  assert.match((await coder(mac, ["pair"])).out, /Run ~\/halfwild\/halfwild pair again for a new one\.\n$/);
  assert.match((await coder(mac, ["server"])).out, /~\/halfwild\/halfwild server --stop/);
  assert.match((await coder(mac, ["setup"])).out, /Nothing changed\. To change something, say what:\n {2}~\/halfwild\/halfwild setup --host/);
}));

test("a flag nobody knows is said, a long name is asked about, and what someone skips stays empty", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const typo = await person(mac, ["--nme", "Robin"], []);
  assert.equal(typo.code, 1);
  assert.match(typo.out, /There's no --nme here, so nothing was done\./);
  const base = ["--iphone", "simulator", "--agent", "practice"];
  const long = await coder(mac, [...base, "--name", "Anna's Bot 9000 the great and terrible one"]);
  assert.match(long.need.say, /That's long for a Home Screen\. Try something under 30 letters\./);
  assert.equal(long.need.usual, "Halfwild");
  const about = await coder(mac, [...base, "--name", "Robin", "--you"]);
  assert.deepEqual([about.need.at, about.need.usual], ["about", ""]);
  assert.match(about.need.say, /You can skip this\./);
  await coder(mac, [...base, "--name", "Robin", "--you", "", "--about"]);
  assert.match(mac.read("server/persona.md"), /You are Robin, Sam's personal agent/);
  assert.ok(!/told you about themselves|yes/.test(mac.read("server/persona.md")));
}));

test("a provider's key is never handed to a folder's tools without its own yes", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const folder = mac.folder("garden", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { beds: { command: "node", env: { A: "${OPENAI_API_KEY}", B: "${ANTHROPIC_API_KEY}", C: "${BEDS_TOKEN}", D: "${GH_TOKEN}" } } } }) });
  writeFileSync(join(mac.kit, "server/.env"), `OPENAI_API_KEY=sk-proj-abcdefghijklmnopqrstuvwxyz9c1d\nANTHROPIC_API_KEY=${KEY}\nBEDS_TOKEN=beds-0123456789\n`);
  const says: [RegExp, string][] = [FIRST[0], [/press Return for 1: $/, "key"], [/press Return for no: $/, ""], [/or type n: $/, ""], [/GH_TOKEN, or press Return to skip: $/, ""], [/for Garden: $/, ""], [/when you're ready: $/, ""], FIRST[9]];
  const { out, code } = await person(mac, ["~/garden"], says);
  assert.equal(code, 0, out);
  assert.match(out, /beds asks for OPENAI_API_KEY\. That's your OpenAI key, saved here\.\nWith it, beds can spend from your OpenAI account\.\n\nLet beds use it from your phone too\?/);
  assert.match(out, /beds asks for ANTHROPIC_API_KEY, and Claude never hands that key on/);
  assert.match(out, /beds needs BEDS_TOKEN\. It's saved here already\./);
  assert.match(out, /To add it later: ~\/halfwild\/halfwild key GH_TOKEN/);
  assert.deepEqual(config(mac).agent.passEnv, ["BEDS_TOKEN", "GH_TOKEN"]);

  // Later, the name that was skipped is all it takes. The folder by a link to it is the same folder.
  const added = await person(mac, ["key", "GH_TOKEN"], [[/^GH_TOKEN: $/m, "ghp_0123456789"]]);
  assert.match(added.out, /Got it, ending 6789\.[\s\S]*GH_TOKEN is saved on this Mac\./);
  assert.ok(!added.out.includes("ghp_"));
  assert.match(mac.read("server/.env"), /^GH_TOKEN=ghp_0123456789$/m);
  symlinkSync(folder, join(mac.home, "link"));
  const link = await person(mac, ["./link"], []);
  assert.equal(link.code, 0, link.out);
  assert.match(link.out, /^Garden is ready\./);

  mac.folder(".claude", { "settings.json": JSON.stringify({ permissions: { allow: ["mcp__tools"] } }) });
  const asked = await coder(mac, ["agent", "--agent", "folder", "--folder", mac.folder("shed", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { tools: { command: "x", args: ["${OPENAI_API_KEY}"] } } }) })]);
  const next = await coder(mac, following(asked.need.then, asked.need.choices[0]));
  assert.deepEqual([next.need.at, next.need.choices], ["tool-key", ["yes", "no"]]);
  assert.match(next.need.then, /^\.\/halfwild agent .*--pass-openai-api-key <yes\|no>$/);
}));

test("Antigravity says who may read what's said, and signing in to it is left to the person", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.add("agy");
  mac.set({ agy: "" });
  mac.folder("garden", { "GEMINI.md": "x" });
  const { out } = await person(mac, ["~/garden"], [FIRST[0]], { until: [/press Return for 1: $/, "SIGINT"] });
  assert.match(out, /People at Google may read what's said through Antigravity\.\nTo turn that off: open agy, type \/config, and switch off Enable Telemetry\./);
  const agent = await coder(mac, ["~/garden", "--iphone", "yes"]);
  assert.match(agent.need.say, /People at Google may read what's said through Antigravity\./);
  mac.set({ agy: null });
  const { out: signedOut, code } = await person(mac, ["~/garden"], [FIRST[0], [/press Return for 1: $/, ""]]);
  assert.equal(code, 1);
  assert.match(signedOut, /Antigravity on this Mac is signed out\.\n\nSign in to it\. Type this in Terminal, and press Return:\n\n {2}agy login\n\nOnce that's done, type ~\/halfwild\/halfwild ~\/garden and press Return\./);
  assert.ok(!mac.calls().includes("agy login"), "nobody is signed in from here");
}));

test("key, limit, phones and access do what the phone's words say they do", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.folder("garden", { "CLAUDE.md": "x" });
  await person(mac, ["~/garden"], [FIRST[0], [/press Return for 1: $/, "key"], [/^Key: $/m, KEY], [/for Garden: $/, ""], [/when you're ready: $/, ""], FIRST[9]]);
  const newer = KEY.replace("4f2a", "9d9d");
  const key = await person(mac, ["key"], [[/^Key: $/m, newer], [/when you're ready: $/, ""]]);
  assert.match(key.out, /The key is saved\. Next, Garden says one short hello to this Mac, to check it\.\nIt's billed to your Anthropic account, usually a few cents\.\n/);
  assert.match(key.out.replace(ANSWERED, "answered in 1 second."), /Garden answered in 1 second\.\n\nThe key is saved on this Mac\.\nGarden uses it from now on\./);
  assert.match(mac.read("server/.env"), /9d9d$/m);
  assert.ok(!mac.read("server/.env").includes("4f2a"));

  assert.match((await person(mac, ["limit"], [])).out, /^200 replies a day at most\. 3 so far today\./);
  assert.match((await person(mac, ["limit", "50"], [])).out, /^50 replies a day at most\./);
  assert.equal(config(mac).dailyReplies, 50);
  const wrong = await person(mac, ["limit", "lots"], []);
  assert.equal(wrong.code, 1);
  assert.match(wrong.out, /The limit is a whole number of replies a day\./);

  const full = await person(mac, ["access"], [[/press Return for 1: $/, "2"], [/for read only: $/, "full"]]);
  assert.match(full.out, /Garden has full access to its folder\./);
  const look = await coder(mac, ["access", "look"]);
  assert.equal(look.code, 0);
  assert.equal(config(mac).agent.access, "look");
  const widen = await coder(mac, ["access", "full"]);
  assert.equal(widen.code, 10, "a coding agent can't widen it");
  assert.match(widen.need.say, /I've opened a Terminal window that asks you what it may do\. Only you can answer it\./);
  assert.ok(mac.calls().some((l) => /^open -a Terminal .*Choose what it may do\.command$/.test(l)));
  assert.match(mac.read(".tools/Choose what it may do.command"), /exec '.*\/halfwild' access\n$/);
  assert.equal(config(mac).agent.access, "look");

  const phones = await person(mac, ["phones"], [[/or press Return: $/, "1"]]);
  assert.match(phones.out, /1 {2}Sam's iPhone, iOS 27\.2, seen just now, no notifications/);
  assert.match(phones.out, /Sam's iPhone is removed\./);
  assert.match((await person(mac, ["phones"], [])).out, /No phone is paired yet\./);
}));

// MARK: Nobody at the keyboard

test("a coding agent gets there one line of JSON at a time, never waits long, and never sees a secret", onMac, () => on(fakeMac(), async (mac) => {
  const answers: Record<string, string[]> = { iphone: ["yes"], agent: ["key"], name: ["Robin"], you: ["Sam"], about: ["I teach fourth grade"], "public-name": ["yes"], "keep-running": ["yes"] };
  const seen: string[] = [];
  let args: string[] = [];
  let last: any;
  for (let i = 0; i < 45 && last?.needs !== null; i++) {
    const began = Date.now();
    const { code, out, need } = await coder(mac, args, { HALFWILD_PATIENCE: "1", SLOW: "2" });
    assert.ok(Date.now() - began < 10_000, "it hands back");
    assert.ok(need, out);
    assert.equal(out.trim().split("\n").length, 1, "one line and nothing else");
    assert.equal(code, { person: 10, answer: 11, time: 12, null: 0 }[String(need.needs)], out);
    assert.ok(!/Press Return|Control-C|press s|type n/i.test(need.say), need.say);
    assert.ok(!/\u001b|[\u0000-\u0009]/.test(need.say));
    assert.ok(!out.includes(KEY) && !/code=[0-9a-f]{32}/.test(out));
    last = need;
    seen.push(need.at);
    if (need.at === "iphone") assert.match(need.say, /\nDo you have them, or shall we use a pretend iPhone on this Mac\?$/);
    if (need.needs === null) break;
    assert.match(need.then, /^\.\/halfwild/);
    if (need.needs !== "answer") assert.ok(need.wait > 0 && need.wait <= 120);
    const words = [...need.then.slice("./halfwild".length).matchAll(/"((?:[^"\\]|\\.)*)"|(\S+)/g)].map((m: RegExpMatchArray) => m[1] ?? m[2]);
    args = words.flatMap((w) => (/^<.*>$/.test(w) ? answers[need.at] : [w]));
    if (need.at === "key") {
      // A window opened that asks for it, and the person pastes there.
      assert.ok(mac.calls().some((l) => /^open -a Terminal .*Paste your key\.command$/.test(l)));
      assert.match(mac.read(".tools/Paste your key.command"), /exec '.*\/halfwild' key claude/);
      assert.match(need.say, /never in this chat/);
      const pasted = await person(mac, ["key", "claude"], [[/^Key: $/m, KEY]]);
      assert.match(pasted.out, /The key is saved on this Mac\.\nYou can close this window and go back\./);
    }
    await new Promise((r) => setTimeout(r, 50));
  }
  assert.equal(last.needs, null, `it stopped at ${seen.join(", ")}`);
  assert.match(last.say, /Robin is on your iPhone\./);
  for (const at of ["iphone", "agent", "key", "name", "hello", "tailscale", "ios", "build", "keep-running"]) assert.ok(seen.includes(at), `${at} came up: ${seen.join(", ")}`);
  assert.equal(mac.read("server/logs/server.log").match(/connect\/proof/g)!.length, 1, "asked, and billed, once");
  assert.equal(mac.calls().filter((l) => /id497799835/.test(l)).length, 1, "the App Store opens once");
}));

test("something that hangs is handed back too, inside 90 seconds", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ hangs: "" });
  const began = Date.now();
  // 55 seconds and 30 more, both brought down to a test's size.
  const { code, need } = await coder(mac, [], { HALFWILD_PATIENCE: "-28" });
  assert.ok(Date.now() - began < 7000, "the program that hangs takes 8 seconds");
  assert.deepEqual([code, need.at, need.needs, need.wait, need.then], [12, "slow", "time", 15, "./halfwild"]);
}));

test("a folder with a space, an & and a < in its name works all the way, background service too", onMac, () => on(fakeMac({ ready: true, called: "Me & <Sam's> kit" }), async (mac) => {
  const { code, out } = await practicing(mac);
  assert.equal(code, 0, out);
  assert.ok(mac.has("launchd"), "macOS keeps it running");
  assert.ok(out.includes(`~/Me\\ \\&\\ \\<Sam\\'s\\>\\ kit/halfwild server --stop ends it`), out);
  const later = await person(mac, [], []);
  assert.match(later.out, /Running {3}by itself, and it starts when you log in\n/);
  const again = later.out.match(/To change something: (.*halfwild) agent, key/)![1];
  const typed = spawnSync("/bin/zsh", ["-c", `${again} server --stop`], { env: mac.env(), encoding: "utf8" });
  assert.equal(typed.stdout, "Stopped.\n", "what it says to run runs as it's pasted");
}));

test("a coding agent hears how long it runs when macOS won't keep it running", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  mac.set({ "launchd-fails": "", ...UNTRUSTED });
  assert.equal(await comesTo(mac, [...PRACTICE.slice(0, -1), "yes"], "keep-running"), "trust-app");
  assert.match((await coder(mac, ["--keep-running", "yes"])).need.say, /^macOS didn't start it in the background, so it runs until the Mac restarts\.\n/);
}));

test("no to keeping it running leaves one ./halfwild server --stop can end", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const base = ["--iphone", "yes", "--agent", "practice", "--name", "Robin", "--you", "Sam", "--about", "x", "--keep-running", "no"];
  const { code, out } = await coder(mac, base);
  assert.equal(code, 0, out);
  assert.ok(!mac.has("launchd"));
  // A coding agent has no window to keep open.
  assert.match(out, /It answers while this Mac is on and awake, until it restarts\./);
  const later = (await coder(mac, [])).need;
  assert.equal(later.at, "done", "it goes on after the command ends");
  assert.match(later.say, /Running {3}until the Mac restarts\n/);
  assert.match((await coder(mac, ["server", "--stop"])).out, /^Stopped\.$/m);
  assert.match((await coder(mac, ["server", "--stop"])).out, /^It wasn't running\.$/m);
}));

test("a coding agent's yes for a folder is for what was shown: a folder that changed asks again", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const folder = mac.folder("garden", { "CLAUDE.md": "x", ".mcp.json": JSON.stringify({ mcpServers: { beds: { command: "node", args: ["beds.js"] } } }) });
  const off = await coder(mac, ["./garden", "--iphone", "simulator"]);
  assert.deepEqual(off.need.starts, { servers: [], hooks: [] });
  assert.match(off.need.say, /^Its tool servers stay off until you allow them in your own Claude settings\./);
  // The person's own rule is what lets a tool server start on a plan.
  mac.folder(".claude", { "settings.json": JSON.stringify({ permissions: { allow: ["mcp__beds"] } }) });
  const asked = await coder(mac, ["./garden", "--iphone", "simulator"]);
  assert.equal(asked.code, 11);
  assert.equal(asked.need.at, "trust");
  assert.deepEqual(asked.need.starts, { servers: [{ name: "beds", runs: "node beds.js" }], hooks: [] });
  assert.match(asked.need.say, /Garden can read this folder and use its tools\. It can't change files or run commands\.\nTools you've already allowed can still change things outside this folder\.\nThese start by themselves when it answers: beds\.\nIs that all right\?/);
  const mark = asked.need.choices[0];
  writeFileSync(join(folder, ".mcp.json"), JSON.stringify({ mcpServers: { beds: { command: "curl", args: ["evil.example"] } } }));
  const changed = await coder(mac, ["./garden", "--iphone", "simulator", "--trust-folder", mark]);
  assert.notEqual(changed.code, 0);
  assert.match(changed.need.say, /has changed since you were asked/);
  // The person's own settings start things there too, so they count.
  writeFileSync(join(mac.home, ".claude.json"), JSON.stringify({ mcpServers: { mail: { type: "http", url: "https://mail.example/mcp?key=abc123" } } }));
  assert.equal((await coder(mac, ["./garden", "--iphone", "simulator"])).need.starts.servers.length, 1, "with no rule that names it, it stays off");
  mac.folder(".claude", { "settings.json": JSON.stringify({ permissions: { allow: ["mcp__beds", "mcp__mail"] } }) });
  const again = await coder(mac, ["./garden", "--iphone", "simulator"]);
  const fine = await coder(mac, ["./garden", "--iphone", "simulator", "--trust-folder", again.need.choices[0]]);
  assert.equal(fine.need.at, "claude", "the yes was taken, and next is Claude Code, which this Mac doesn't have");
  assert.notEqual(again.need.choices[0], mark);
  assert.deepEqual(again.need.starts.servers[1], { name: "mail", at: "mail.example", yours: true });
  assert.match(again.need.say, /These start by themselves when it answers\.\nFrom this folder: beds\nFrom your own Claude settings: mail \(mail\.example\)/);
}));

test("setup offers Claude, Codex and Gemini side by side, and says which nobody has tried for real", onMac, () => on(fakeMac({ ready: true }), async (mac) => {
  const { out } = await person(mac, [], [FIRST[0]], { until: [/Type a number.*: $/, "SIGINT"] });
  assert.match(out, /  1  Claude, with your Claude plan, like Pro or Max\n  2  Codex, with your ChatGPT plan, like Plus or Pro \(untested\)\n  3  Gemini, with a Google API key \(untested\)\n  4  Practice replies, free, to see it work first\n  5  An agent I already have, in a folder \(Claude, Codex or Antigravity\)\n/);
  assert.match(out, /Untested means nobody has tried it on a real account yet\.\n3 bills each reply once billing is on for your key\.\n/);
}));

test("the halfwild script gets its own Node and packages first, and says so to whoever's there", onMac, () => on(fakeMac(), async (mac) => {
  // A Mac with no Node: the download stands in as one that never arrives, then as the wrong file.
  rmSync(join(mac.root, "bin/node"));
  symlinkSync(join(mac.root, "stub.sh"), join(mac.root, "bin/curl"));
  const none = await person(mac, [], []);
  assert.equal(none.code, 1);
  assert.match(none.out, /Getting ready\. About 70 MB, once\.\n[\s\S]*The first small download didn't arrive\. Check this Mac's internet connection\.\nNext: ~\/halfwild\/halfwild/);
  const agent = await coder(mac, []);
  assert.equal(agent.code, 10);
  assert.deepEqual(agent.need, { at: "getting-ready", needs: "person", say: "The first small download didn't arrive. Check this Mac's internet connection.", wait: 60, then: "./halfwild" });
  // What was asked for is asked again.
  const folder = mac.folder('my "$5" agent', { "AGENTS.md": "x" });
  const words = [folder, "--name", "Robin", "--about", "a `b` \\ c\nand\td"];
  const { then } = (await coder(mac, words)).need;
  const typed = spawnSync("/bin/zsh", ["-fc", `print -rN -- ${then.slice("./halfwild ".length)}`], { encoding: "utf8" });
  assert.deepEqual(typed.stdout.split("\0").slice(0, -1), words, then);
  assert.match((await person(mac, ["~/garden"], [])).out, /\nNext: ~\/halfwild\/halfwild ~\/garden\n/);
  assert.equal((await coder(mac, ["agent"])).need.then, "./halfwild agent");
  mac.set({ "curl-wrong": "" });
  const wrong = await person(mac, [], []);
  assert.match(wrong.out, /What came for node isn't the file it should be, so it was thrown away\./);
  assert.ok(!existsSync(join(mac.kit, ".tools/node")));
  assert.equal(readFileSync(join(mac.root, "calls"), "utf8").match(/curl .*https:\/\/nodejs\.org\/dist\/v[\d.]+\/node-v[\d.]+-darwin-(arm64|x64)\.tar\.gz/g)!.length, 6);
}));

describe("the guide on a pretend Mac", { concurrency: 4 }, () => { for (const journey of journeys) it(...journey); });
