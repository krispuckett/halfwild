// Starting the server: the model line comes first, and a second copy on the same port says so plainly.
import { test } from "node:test";
import assert from "node:assert/strict";
import { execFile, execFileSync } from "node:child_process";
import { createServer, request } from "node:http";
import { chmodSync, copyFileSync, mkdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pasteable } from "../mac.ts";
import { call, freePair, makeHome, serverDir, startIn, startServer, temp, type Running } from "./helpers.ts";

test("the first line the server prints says which model is on", async () => {
  const s = await startServer();
  try {
    assert.equal(s.log().split("\n")[0], "Model: fake (free, no API key used)");
  } finally {
    await s.stop();
  }
});

test("persona.md and the older ones beside it are for this account alone, whoever could read them before", async () => {
  const made = await makeHome();
  const personas = ["persona.md", "persona.md.bak", "persona.md.bak2", "persona.md.bak13"];
  for (const name of [...personas, "persona.example.md"]) { writeFileSync(join(made.home, name), "About Sam.\n"); chmodSync(join(made.home, name), 0o644); }
  // A link to nowhere doesn't stop the server.
  symlinkSync("nowhere", join(made.home, "persona.md.bak3"));
  const s = await startIn(made);
  try {
    const mode = (name: string) => statSync(join(made.home, name)).mode & 0o777;
    assert.deepEqual(personas.map(mode), personas.map(() => 0o600));
    assert.equal(mode("persona.example.md"), 0o644);
  } finally { await s.stop(); }
});

// A file of the system's stands in for one sudo made. Root could change that one, so it's left out there.
const notRoot = { skip: process.getuid?.() === 0 && "root may change any file" };

test("a persona.md that belongs to another account doesn't stop the server, which says so once", notRoot, async () => {
  const made = await makeHome();
  rmSync(join(made.home, "persona.md"));
  for (const name of ["persona.md", "persona.md.bak"]) symlinkSync("/etc/hosts", join(made.home, name));
  writeFileSync(join(made.home, "persona.md.bak2"), "About Sam.\n");
  chmodSync(join(made.home, "persona.md.bak2"), 0o644);
  const s = await startIn(made);
  try {
    const said = s.log().split("\n").filter((l) => /persona|another account/.test(l));
    assert.deepEqual(said, [`persona.md belongs to another account, so the server can't make it private to yours. To fix that, run this and start the server again: sudo chown "$USER" ${pasteable(join(made.home, "persona.md"))}`]);
    assert.equal(statSync(join(made.home, "persona.md.bak2")).mode & 0o777, 0o600, "the person's own still is");
  } finally { await s.stop(); }
});

test("a persona.md of the person's own that can't be made private stops the server", { skip: process.platform !== "darwin" && "chflags is a Mac's" }, async () => {
  const { home } = await makeHome();
  const path = join(home, "persona.md");
  chmodSync(path, 0o644);
  execFileSync("chflags", ["uchg", path]);
  try {
    const { code, out } = await refused(home);
    assert.equal(code, 1);
    assert.match(out, /EPERM/);
  } finally { execFileSync("chflags", ["nouchg", path]); }
});

/** Starts a server that can't have its port, and answers what it said. */
const refused = (home: string) => new Promise<{ code: number | null; out: string }>((resolve) => {
  execFile(process.execPath, ["--no-warnings", "server.ts"], {
    cwd: serverDir, env: { ...process.env, HALFWILD_HOME: home, HALFWILD_MODEL: "fake", ANTHROPIC_API_KEY: "" }, timeout: 10_000,
  }, (err, stdout, stderr) => resolve({ code: (err as any)?.code ?? 0, out: stdout + stderr }));
});

test("a port another program has is said to be that, and that program never sees a key", async () => {
  const { home, port } = await makeHome();
  const seen: (string | undefined)[] = [];
  const other = createServer((req, res) => { seen.push(req.headers.authorization); res.end("mine"); }).listen(port, "127.0.0.1");
  try {
    const { code, out } = await refused(home);
    assert.equal(code, 1);
    assert.match(out, new RegExp(`\\nAnother program is already running on port ${port}, so the server can't use it\\. Run \\./halfwild, which moves the server to a free one, or quit that program\\.\\n$`));
    assert.deepEqual(seen, [undefined]);
  } finally { other.close(); }
});

test("a second server on the same port prints one plain line and stops", async () => {
  const s = await startServer();
  try {
    const result = await refused(s.home);
    const port = new URL(s.base).port;
    assert.equal(result.code, 1);
    assert.match(result.out, new RegExp(`Another copy of the server is already running on port ${port}\\. Stop it with Control-C in its window, or run \\./halfwild server --stop`));
    assert.ok(!result.out.includes("EADDRINUSE"), "no raw error code");
    assert.ok(!/\n\s+at /.test(result.out), "no stack trace");
  } finally {
    await s.stop();
  }
});

test("a setting the server can't start with is one plain line that says what to change", async () => {
  for (const [extra, words] of [
    [{ agent: "codex" }, /^"agent" in server\/config\.json is "codex".*\{"id": "codex"\}.*Fix it, then run \.\/halfwild server\.\n$/],
    [{ agent: { id: "gemini" } }, /^"agent" in server\/config\.json names "gemini", .*claude, codex, antigravity, api or fake/],
    [{ port: undefined }, /^"port" in server\/config\.json is missing/],
    [{ port: "8787" }, /^"port" in server\/config\.json is "8787"/],
  ] as [object, RegExp][]) {
    const { home } = await makeHome(extra);
    const env: NodeJS.ProcessEnv = { ...process.env, HALFWILD_HOME: home, ANTHROPIC_API_KEY: "" };
    delete env.HALFWILD_MODEL;
    const { code, out } = await new Promise<{ code: number; out: string }>((resolve) =>
      execFile(process.execPath, ["--no-warnings", "server.ts"], { cwd: serverDir, env, timeout: 10_000 }, (err, a, b) => resolve({ code: (err as any)?.code ?? 0, out: a + b })));
    assert.equal(code, 1);
    assert.match(out, words);
  }
});

test("an address that can't be read is a plain 404 to a stranger, with nothing in the log", async () => {
  const s = await startServer();
  try {
    const before = s.log();
    for (const path of ["//", "http://["]) {
      const answer = await new Promise<{ status?: number; text: string }>((resolve, reject) => {
        request({ port: new URL(s.base).port, host: "127.0.0.1", path }, (res) => { let text = ""; res.on("data", (c) => (text += c)).on("end", () => resolve({ status: res.statusCode, text })); }).on("error", reject).end();
      });
      assert.deepEqual(answer, { status: 404, text: '{"error":"not found"}' });
    }
    assert.equal(s.log(), before);
  } finally { await s.stop(); }
});

test("a daily limit that can't be read is said in the log, at the start and when it changes", async () => {
  const s = await startIn(await makeHome({ dailyReplies: -1 }));
  const said = () => s.log().match(/"dailyReplies" in server\/config\.json is .*/g) ?? [];
  try {
    assert.deepEqual(said(), ['"dailyReplies" in server/config.json is -1, which isn\'t a whole number, so the limit is 200 replies a day.']);
    const path = join(s.home, "config.json");
    const set = (dailyReplies: unknown) => writeFileSync(path, JSON.stringify({ ...JSON.parse(readFileSync(path, "utf8")), dailyReplies }));
    set("ten");
    await call(s, "GET", "health");
    await call(s, "GET", "health");
    assert.equal(said().length, 2, "once for each change");
    set("10");
    await call(s, "GET", "health");
    assert.equal(said().length, 2);
  } finally { await s.stop(); }
});

/** Runs lines of zsh with every function in ./halfwild loaded, in a copy with this config.json. `curl` stands in for the real one and prints how it was called. */
function inHalfwild(config: object, lines: string): Promise<string> {
  const root = temp("halfwild script");
  mkdirSync(join(root, "server"));
  mkdirSync(join(root, "bin"));
  copyFileSync(join(serverDir, "..", "halfwild"), join(root, "halfwild"));
  writeFileSync(join(root, "server", "config.json"), JSON.stringify(config));
  writeFileSync(join(root, "server", "persona.md"), "# Halfwild\n");
  mkdirSync(join(root, "server", "node_modules", "qrcode"), { recursive: true });
  writeFileSync(join(root, "bin", "curl"), '#!/bin/sh\necho "arguments: $*"\necho "stdin: $(cat)"\n');
  chmodSync(join(root, "bin", "curl"), 0o755);
  return new Promise((resolve, reject) => execFile("/bin/zsh", ["-fc", `source "$1" help >/dev/null\n${lines}`, "zsh", join(root, "halfwild")],
    { env: { ...process.env, PATH: `${join(root, "bin")}:${process.env.PATH}` }, timeout: 10_000 }, (err, out) => (out ? resolve(out) : reject(err ?? new Error("it said nothing")))));
}
const onMac = { skip: process.platform !== "darwin" && "./halfwild reads config.json with a Mac's plutil" };

test("./halfwild hands the Mac's key to curl where no other account can read it", onMac, async () => {
  const out = await inHalfwild({ macToken: "the-macs-own-key", port: 8787 }, "health_body 8787; health_code http://127.0.0.1:8787/app/v1/health");
  assert.equal(out.match(/^stdin: Authorization: Bearer the-macs-own-key$/gm)?.length, 2);
  for (const line of out.match(/^arguments: .*$/gm)!) assert.ok(!line.includes("the-macs-own-key"), line);
});

test("./halfwild server --background stops the copy in another window first, and won't start one that can't have the port", onMac, async () => {
  // Nothing here reaches the real launchd, ports or login items: each is a line in what's printed.
  const start = (health: number, listener: string) => inHalfwild({ name: "Halfwild", scheme: "halfwild", port: 8787, model: "fake" }, `
    export HOME=$SERVER/home; mkdir -p $HOME; print ${listener} > $HOME/listener
    check_server_setup() { return 0 }; sleep() { : }
    health_code() { print ${health} }
    lsof() { local pid=$(<$HOME/listener); [[ -n $pid ]] && print $pid }
    kill() { print "kill $*" >> $HOME/did; print > $HOME/listener }
    launchctl() { print "launchctl $1" >> $HOME/did; [[ $1 == bootstrap ]] }
    (server --background) 2>&1; ls $HOME/Library/LaunchAgents 2>/dev/null; cat $HOME/did`);
  const taken = await start(200, "4242");
  assert.match(taken, /runs in the background now.*launchctl bootout\nkill 4242\nlaunchctl bootstrap\n$/s);
  const free = await start(0, "");
  assert.doesNotMatch(free, /kill/);
  assert.match(free, /runs in the background now/);
  const strangers = await start(0, "4242");
  assert.doesNotMatch(strangers, /kill|bootstrap|runs in the background now|\.plist/);
  assert.match(strangers, /Another program is using port 8787, so Halfwild can't run in the background\./);
});

test("./halfwild doctor stops at a daily limit that can't be read, and passes one that can", onMac, async () => {
  const check = (dailyReplies: unknown) => inHalfwild({ name: "Halfwild", port: 8787, model: "fake", dailyReplies }, 'check_server_setup; print -r -- "$WHY"');
  for (const wrong of [-1, 1.5, "ten", ""]) assert.match(await check(wrong), /"dailyReplies" in server\/config\.json is .*so the limit is 200 replies a day/, JSON.stringify(wrong));
  for (const fine of [0, 5, "5", undefined]) assert.doesNotMatch(await check(fine), /dailyReplies/, JSON.stringify(fine));
});

test("both ports always open: the simulator's is never lost to the tool endpoint, which takes any free one", async () => {
  // macOS hands out free ports one after another, so this used to fail about every other time.
  for (let i = 0; i < 4; i++) {
    let s: Running | undefined;
    // So does it for every other program here, and one of those may have this port first.
    for (let tries = 1; !s; tries++) {
      const port = await freePair();
      if (port) s = await startServer({ port }).catch((err) => { if (tries === 10 || !/already running on port/.test(String(err))) throw err; return undefined; });
    }
    // Any program on a busy Mac can take that port first, and that isn't this bug. The tool endpoint
    // answers on it, and stops when this server does.
    const lost = s.log().match(/The simulator can't connect: port (\d+) is taken/)?.[1];
    const answers = async () => Boolean(lost) && fetch(`http://127.0.0.1:${lost}/mcp`).then(() => true, () => false);
    const answered = await answers();
    await s.stop();
    assert.ok(!answered || (await answers()), "the tool endpoint has the simulator's port");
    if (!lost) assert.match(s.log(), /is listening on port \d+ for your phone, and on https:\/\/localhost:\d+ for the simulator\./);
  }
});
