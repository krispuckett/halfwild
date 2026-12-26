// Setup: the first run writes everything; a re-run changes only what was asked.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync, statSync, mkdirSync, existsSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { X509Certificate, generateKeyPairSync } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import { serverDir, temp } from "./helpers.ts";
import { Phones } from "../phones.ts";

/** Runs setup.ts in `home` with these flags and nobody at the keyboard. */
function setup(home: string, ...flags: string[]): string {
  return setupWith({}, home, ...flags);
}
function setupWith(env: Record<string, string>, home: string, ...flags: string[]): string {
  return execFileSync(process.execPath, ["--no-warnings", "setup.ts", ...flags], {
    cwd: serverDir, env: { ...process.env, HALFWILD_HOME: home, ANTHROPIC_API_KEY: "", HALFWILD_MODEL: "", ...env }, stdio: ["ignore", "pipe", "pipe"], encoding: "utf8",
  });
}

const read = (home: string, name: string) => readFileSync(join(home, name), "utf8");
const config = (home: string) => JSON.parse(read(home, "config.json"));
/** A folder with a space in its name, like a stranger's "My Projects", holding server/ and app/. */
function kit() {
  const root = temp("halfwild setup");
  const home = join(root, "server");
  mkdirSync(home);
  mkdirSync(join(root, "app"));
  writeFileSync(join(root, "app", "Brand.xcconfig"), "BRAND_NAME = Halfwild\nBRAND_URL_SCHEME = halfwild\nBRAND_BUNDLE_PREFIX = com.example\n");
  return { root, home };
}

test("the first run writes config.json (private), persona.md and the key, with a cleaned address", () => {
  const { home } = kit();
  const out = setup(home, "--name", "Robin", "--you", "Sam", "--about", "Early", "riser", "--host", "https://your-mac.your-tailnet.ts.net/", "--key", "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789WXYZ");
  const c = config(home);
  assert.equal(c.name, "Robin");
  assert.equal(c.scheme, "robin");
  assert.equal(c.host, "your-mac.your-tailnet.ts.net");
  assert.equal(c.model, "claude-sonnet-5-5");
  assert.match(c.macToken, /^[0-9a-f]{64}$/);
  assert.equal(c.token, undefined, "new setups have no token for phones to share");
  assert.equal(statSync(join(home, "config.json")).mode & 0o777, 0o600);
  assert.equal(statSync(join(home, ".env")).mode & 0o777, 0o600);
  assert.equal(statSync(join(home, "persona.md")).mode & 0o777, 0o600);
  assert.match(read(home, "persona.md"), /Robin, Sam's personal agent/);
  assert.match(read(home, "persona.md"), /Early riser/);
  assert.match(read(home, ".env"), /^ANTHROPIC_API_KEY=sk-ant-api03-abc/m);
  assert.ok(!out.includes("abcdefghijklmnopqrstuvwxyz"), "the key is never printed whole");
  assert.match(out, /sk-ant-\.\.\.WXYZ/);
  assert.match(read(home, "../app/Brand.xcconfig"), /BRAND_NAME = Robin/);
});

test("--key - reads the key from stdin, so it never sits on the command line", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--host", "localhost:8787", "--key", "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789WXYZ");
  const out = execFileSync(process.execPath, ["--no-warnings", "setup.ts", "--key", "-"], {
    cwd: serverDir, env: { ...process.env, HALFWILD_HOME: home, ANTHROPIC_API_KEY: "", HALFWILD_MODEL: "" },
    input: "  sk-ant-api03-zyxwvutsrqponmlkjihgfedcba9876543210ABCD\n", encoding: "utf8",
  });
  assert.match(read(home, ".env"), /^ANTHROPIC_API_KEY=sk-ant-api03-zyxwvutsrqponmlkjihgfedcba9876543210ABCD$/m);
  assert.ok(!out.includes("zyxwvutsrqponmlkjihgfedcba"), "the key is never printed whole");
  assert.equal(config(home).macToken.length, 64);
});

test("a re-run with a new address keeps the token, persona.md, the push settings and the key", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "old.example.com", "--key", "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789WXYZ");
  const first = config(home);
  writeFileSync(join(home, "config.json"), JSON.stringify({ ...first, apns: { keyFile: "AuthKey_X.p8", keyId: "X", teamId: "T", bundleId: "com.example.agent" } }), { mode: 0o644 });
  writeFileSync(join(home, "persona.md"), read(home, "persona.md") + "\nMy own words.\n");
  const env = read(home, ".env");

  const out = setup(home, "--host", "https://new.example.com/");
  const after = config(home);
  assert.equal(after.host, "new.example.com");
  assert.equal(after.macToken, first.macToken);
  assert.equal(after.apns.keyId, "X");
  assert.equal(after.name, "Halfwild");
  assert.match(read(home, "persona.md"), /My own words\./);
  assert.equal(read(home, ".env"), env);
  assert.equal(statSync(join(home, "config.json")).mode & 0o777, 0o600);
  assert.match(out, /Address: new\.example\.com/);
});

test("a re-run with nothing asked changes nothing; --new-token changes the key and lets every phone go", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "a.example.com");
  const first = read(home, "config.json");
  assert.match(setup(home), /Nothing changed/);
  assert.equal(read(home, "config.json"), first);
  // A setup from before one time codes, with a phone on the shared token and one with its own.
  writeFileSync(join(home, "config.json"), JSON.stringify({ ...JSON.parse(first), token: "a".repeat(48) }));
  const phones = () => new Phones(new DatabaseSync(join(home, "data.db")), () => ({}));
  const { token } = phones().trade(phones().newCode().code, "setup-phone-1", {});
  assert.ok(phones().caller(token));
  setup(home, "--new-token");
  const after = config(home);
  assert.notEqual(after.macToken, JSON.parse(first).macToken);
  assert.equal(after.token, undefined);
  assert.equal(phones().caller(token), undefined);
  assert.equal(after.host, "a.example.com");
});

test("on localhost it makes the local certificate: the server's lasts 825 days, the authority years", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "localhost:8801");
  assert.equal(config(home).port, 8801);
  const days = (name: string) => (Date.parse(new X509Certificate(read(home, `tls/${name}`)).validTo) - Date.now()) / 86_400_000;
  assert.ok(days("server.crt") > 823 && days("server.crt") <= 825);
  assert.ok(days("ca.crt") > 3000);
  const leaf = read(home, "tls/server.crt");
  setup(home, "--host", "localhost:8801");
  assert.equal(read(home, "tls/server.crt"), leaf, "a good certificate is kept");
});

test("HALFWILD_MODEL=fake with no key keeps the fake model in config.json, and a key switches it back", () => {
  const { home } = kit();
  const out = setupWith({ HALFWILD_MODEL: "fake" }, home, "--name", "Halfwild", "--you", "Sam");
  assert.equal(config(home).model, "fake");
  assert.match(out, /the fake model/);
  assert.ok(!out.includes(".env (keep this private too)"), "no key was saved, so none is listed");
  const keyed = setup(home, "--key", "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789WXYZ");
  assert.equal(config(home).model, "claude-sonnet-5-5");
  assert.match(keyed, /fake model is off/i);
  assert.match(keyed, /Model: claude-sonnet-5-5 \(each reply bills your Anthropic key\)/);
});

test("a key given to an agent on a plan is turned away, and nothing is saved", () => {
  const { home } = kit();
  setup(home, "--name", "Robin", "--you", "Sam", "--host", "localhost:8801", "--model", "fake");
  for (const [agent, words] of [[{ id: "codex", auth: "chatgpt" }, /Robin uses your ChatGPT plan, so there's no key to change[\s\S]*type openai at the list/], [{ id: "codex", auth: "chatgpt", folder: home, access: "look" }, /pick its folder again, and type key\./], [{ id: "claude", auth: "plan" }, /Robin uses your Claude plan[\s\S]*type key at the list/]] as const) {
    writeFileSync(join(home, "config.json"), JSON.stringify({ ...config(home), agent }));
    assert.throws(() => setup(home, "--key", "sk-proj-abcdefghijklmnopqrstuvwxyz0123456789"), (err: any) => words.test(`${err.stdout}${err.stderr}`));
    assert.ok(!existsSync(join(home, ".env")) || !read(home, ".env").includes("sk-proj"));
  }
});

test("HALFWILD_MODEL=fake on a re-run without a key turns the fake model on", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam");
  assert.equal(config(home).model, "claude-sonnet-5-5");
  setupWith({ HALFWILD_MODEL: "fake" }, home);
  assert.equal(config(home).model, "fake");
});

test("HALFWILD_MODEL=fake wins over a key that's already saved, on the first run and on a re-run", () => {
  const key = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789WXYZ";
  const first = kit();
  writeFileSync(join(first.home, ".env"), `ANTHROPIC_API_KEY=${key}\n`);
  const out = setupWith({ HALFWILD_MODEL: "fake" }, first.home, "--name", "Halfwild", "--you", "Sam");
  assert.equal(config(first.home).model, "fake");
  assert.match(out, /^Model: fake \(free, no API key used\)$/m);

  const inShell = kit();
  setupWith({ HALFWILD_MODEL: "fake", ANTHROPIC_API_KEY: key }, inShell.home, "--name", "Halfwild", "--you", "Sam");
  assert.equal(config(inShell.home).model, "fake");

  const keyed = kit();
  setup(keyed.home, "--name", "Halfwild", "--you", "Sam", "--key", key);
  assert.equal(config(keyed.home).model, "claude-sonnet-5-5");
  const rerun = setupWith({ HALFWILD_MODEL: "fake" }, keyed.home, "--key", key);
  assert.equal(config(keyed.home).model, "fake", "a key saved alongside HALFWILD_MODEL=fake doesn't turn Claude back on");
  assert.match(rerun, /Model: fake \(free, no API key used\)/);
  assert.match(rerun, /fake model stays on/);
});

test("--you and --about each change their own words in persona.md, and keep the rest", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam", "--about", "I teach fourth grade.");
  writeFileSync(join(home, "persona.md"), read(home, "persona.md") + "- Always call me Captain.\n");
  const first = read(home, "persona.md");

  // What SETUP.md once said to type: a new name, with their own.
  setup(home, "--name", "Robin", "--you", "Sam");
  assert.equal(read(home, "persona.md"), first.replaceAll("Halfwild", "Robin"));

  const you = setup(home, "--you", "Alex");
  assert.equal(read(home, "persona.md"), first.replaceAll("Halfwild", "Robin").replaceAll("Sam", "Alex"));
  assert.match(you, /^ {2}Your name: Alex, in persona\.md$/m);

  const about = setup(home, "--about", "Bakes bread");
  assert.match(about, /^ {2}About you: Bakes bread, in persona\.md$/m);
  assert.equal(read(home, "persona.md"), first.replaceAll("Halfwild", "Robin").replaceAll("Sam", "Alex").replace("I teach fourth grade.", "Bakes bread"));

  // One written by hand from top to bottom has no spot for either, and says so.
  writeFileSync(join(home, "persona.md"), "Talk like a pirate.\n");
  assert.match(setup(home, "--you", "Sam", "--about", "Early riser"), /persona\.md is as it was: [\s\S]*persona\.md is as it was: /);
  assert.equal(read(home, "persona.md"), "Talk like a pirate.\n");
});

test("a persona.md that's there before the first run is saved first, numbered when a backup is there already", () => {
  const { home } = kit();
  writeFileSync(join(home, "persona.md"), "My own words.\n");
  writeFileSync(join(home, "persona.md.bak"), "Older words.\n");
  assert.match(setup(home, "--name", "Halfwild", "--you", "Sam"), /^Your old persona\.md is saved as server\/persona\.md\.bak2\.$/m);
  assert.equal(read(home, "persona.md.bak"), "Older words.\n");
  assert.equal(read(home, "persona.md.bak2"), "My own words.\n");
});

test("--name puts the new name in persona.md and keeps the person's own edits", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam");
  writeFileSync(join(home, "persona.md"), read(home, "persona.md") + "\nMy own words.\n");
  const out = setup(home, "--name", "Robin");
  const persona = read(home, "persona.md");
  assert.match(persona, /^# Robin$/m);
  assert.match(persona, /You are Robin, Sam's personal agent/);
  assert.ok(!/Halfwild/.test(persona), "no old name left where setup wrote it");
  assert.match(persona, /My own words\./);
  assert.match(out, /Name: Robin, in persona\.md too/);
});

test("--name with nobody's name given still reads as a sentence", () => {
  const { home } = kit();
  setup(home, "--name", "Robin");
  assert.match(read(home, "persona.md"), /^You are Robin, a personal agent\. You live on the person's own computer and talk with them/m);
  setup(home, "--about", "Bakes bread");
  assert.match(read(home, "persona.md"), /^What the person told you about themselves: Bakes bread$/m);
});

test("--name titles the sample pushes too, and leaves their words alone", () => {
  const { root, home } = kit();
  const push = join(root, "app", "scripts", "reply-push.apns");
  mkdirSync(join(root, "app", "scripts"));
  writeFileSync(push, '{\n  "title": "Halfwild",\n  "body": "Halfwild found it."\n}\n');
  setup(home, "--name", "Robin", "--you", "Sam");
  assert.equal(readFileSync(push, "utf8"), '{\n  "title": "Robin",\n  "body": "Halfwild found it."\n}\n');
  setup(home, "--name", "Fern");
  assert.match(readFileSync(push, "utf8"), /"title": "Fern"/);
});

test("persona.md backups stay out of git, like persona.md", () => {
  const ignore = readFileSync(join(serverDir, ".gitignore"), "utf8");
  assert.match(ignore, /^persona\.md\.bak\*$/m);
});

/** A push key shaped like the one Apple gives you: an EC key as PKCS#8 PEM, in a folder of its own. */
function p8(name = "AuthKey_ABC123XYZ0.p8") {
  const dir = temp("halfwild downloads");
  const pem = generateKeyPairSync("ec", { namedCurve: "prime256v1" }).privateKey.export({ type: "pkcs8", format: "pem" }) as string;
  writeFileSync(join(dir, name), pem);
  return { path: join(dir, name), pem };
}
/** Runs setup expecting it to stop: its exit code and everything it printed. */
function failing(home: string, ...flags: string[]): { status: number; out: string } {
  try { setup(home, ...flags); return { status: 0, out: "" }; }
  catch (err: any) { return { status: err.status, out: `${err.stdout}${err.stderr}` }; }
}

test("--apns copies the key in and fills config.json's apns from the file name and Brand.xcconfig", () => {
  const { root, home } = kit();
  writeFileSync(join(root, "app", "Brand.xcconfig"), "BRAND_NAME = Halfwild\nBRAND_URL_SCHEME = halfwild\nBRAND_BUNDLE_PREFIX = com.sam\nBRAND_TEAM = TEAM123456\n");
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "a.example.com");
  const token = config(home).macToken;
  const key = p8();
  const out = setup(home, "--apns", key.path);
  const c = config(home);
  assert.deepEqual(c.apns, { keyFile: "AuthKey_ABC123XYZ0.p8", keyId: "ABC123XYZ0", teamId: "TEAM123456", bundleId: "com.sam.agent", production: false });
  assert.equal(c.macToken, token, "the phone stays paired");
  assert.equal(read(home, "AuthKey_ABC123XYZ0.p8"), key.pem);
  assert.equal(statSync(join(home, "AuthKey_ABC123XYZ0.p8")).mode & 0o777, 0o600);
  assert.match(out, /Push: key ABC123XYZ0, team TEAM123456, app com\.sam\.agent/);
  const body = key.pem.split("\n")[1];
  assert.ok(!out.includes(body), "the key's contents are never printed");

  setup(home, "--apns", key.path, "--team-id", "OTHERTEAM1", "--bundle-id", "com.sam.halfwild.agent", "--production");
  assert.deepEqual(config(home).apns, { keyFile: "AuthKey_ABC123XYZ0.p8", keyId: "ABC123XYZ0", teamId: "OTHERTEAM1", bundleId: "com.sam.halfwild.agent", production: true });
  // ./halfwild runs setup from server/, so a path typed from the repo's own folder works too.
  writeFileSync(join(root, "AuthKey_ZYX987WVU0.p8"), key.pem);
  setup(home, "--apns", "AuthKey_ZYX987WVU0.p8");
  assert.equal(config(home).apns.keyId, "ZYX987WVU0");
  assert.ok(existsSync(join(home, "AuthKey_ZYX987WVU0.p8")));
});

test("--apns saves the key as AuthKey_<id>.p8, so git ignores it whatever the download was called", () => {
  const { root, home } = kit();
  writeFileSync(join(root, "app", "Brand.xcconfig"), "BRAND_NAME = Halfwild\nBRAND_URL_SCHEME = halfwild\nBRAND_BUNDLE_PREFIX = com.sam\nBRAND_TEAM = TEAM123456\n");
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "a.example.com");
  // A second download of the same key, as the browser names it.
  setup(home, "--apns", p8("AuthKey_ABC123XYZ0 (1).p8").path);
  assert.equal(config(home).apns.keyFile, "AuthKey_ABC123XYZ0.p8");
  assert.ok(existsSync(join(home, "AuthKey_ABC123XYZ0.p8")));
  // A renamed one, with the id given by hand.
  setup(home, "--apns", p8("push key.txt").path, "--key-id", "QRS456TUV0");
  assert.equal(config(home).apns.keyFile, "AuthKey_QRS456TUV0.p8");
  assert.ok(!existsSync(join(home, "push key.txt")), "no copy under a name git would keep");
});

test("--apns stops before writing anything when the file is missing, isn't a key, or an id is missing", () => {
  const { home } = kit();
  setup(home, "--name", "Halfwild", "--you", "Sam", "--host", "a.example.com");
  const before = read(home, "config.json");

  const missing = failing(home, "--apns", "/no/such/AuthKey_ABC123XYZ0.p8", "--team-id", "TEAM123456", "--bundle-id", "com.sam.agent");
  assert.equal(missing.status, 1);
  assert.match(missing.out, /There's no file at \/no\/such\/AuthKey_ABC123XYZ0\.p8\./);

  const dir = temp("halfwild downloads");
  writeFileSync(join(dir, "AuthKey_ABC123XYZ0.p8"), "not a key at all, a secret note\n");
  const notKey = failing(home, "--apns", join(dir, "AuthKey_ABC123XYZ0.p8"), "--team-id", "TEAM123456", "--bundle-id", "com.sam.agent");
  assert.equal(notKey.status, 1);
  assert.match(notKey.out, /doesn't look like Apple's push key \(a \.p8 file\)/);
  assert.ok(!notKey.out.includes("secret note"), "the file's contents are never printed");

  const noTeam = failing(home, "--apns", p8().path, "--bundle-id", "com.sam.agent");
  assert.match(noTeam.out, /No Team ID yet/);
  const noApp = failing(home, "--apns", p8().path, "--team-id", "TEAM123456");
  assert.match(noApp.out, /bundle prefix com\.example/);
  const noKeyId = failing(home, "--apns", p8("push.p8").path, "--team-id", "TEAM123456", "--bundle-id", "com.sam.agent");
  assert.match(noKeyId.out, /--key-id/);

  assert.equal(read(home, "config.json"), before, "config.json is as it was");
  assert.ok(!existsSync(join(home, "AuthKey_ABC123XYZ0.p8")), "no key was copied");
});
