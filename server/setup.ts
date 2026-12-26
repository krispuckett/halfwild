// Setup: name your agent, tell it who you are, and set the address the phone will use.
// Run: ./halfwild setup (from the repo root), or npm run setup here.
// CONTRACT.md sections: How it works, Pairing (the host the pairing link carries), and Connect
// (`macToken`, the key ./halfwild itself uses; each phone gets a token of its own when it pairs).
//
// The first run asks everything. Running it again changes only what you ask for and keeps the
// rest: the phones that are paired, persona.md, push settings. Answers can come as flags:
//   ./halfwild setup --host your-mac.your-tailnet.ts.net   a new address (the one question a re-run asks)
//   --name Halfwild   --you Sam   --about "Early riser"    who's who (each changes its own
//   words in persona.md and keeps the rest)
//   --key   --model claude-sonnet-5-5   --port 8787   (--key asks for the key and hides it as you
//   paste; --key - reads it from stdin, for scripts; --key <key> is for tests, since a key typed on
//   the command line stays in your shell's history)
//   --new-token                                            a new key for ./halfwild, and every phone is let go
//   --apns ~/Downloads/AuthKey_ABC123DEFG.p8               push notifications (SETUP.md, Notifications): copies
//   the key here and fills config.json's "apns". The key id comes from the file's name, the team
//   from BRAND_TEAM and the app id from BRAND_BUNDLE_PREFIX in app/Brand.xcconfig; --key-id,
//   --team-id and --bundle-id say them instead. --production for TestFlight and App Store builds.
// HALFWILD_MODEL=fake always writes "model": "fake", even when a key is already saved, so every
// later command (the background server too) uses the free fake model. Without HALFWILD_MODEL=fake,
// saving a key with --key switches the fake model back to Claude, and --model picks one by name.

import { createInterface } from "node:readline/promises";
import { readFileSync, existsSync, chmodSync, copyFileSync, statSync } from "node:fs";
import { createPrivateKey } from "node:crypto";
import { execFileSync } from "node:child_process";
import { DatabaseSync } from "node:sqlite";
import { join, resolve, basename } from "node:path";
import { homedir } from "node:os";
import type { ApnsConfig } from "./apns.ts";
import { file, home, serverDir, cleanHost, isLocalHost, agentSettings, newToken, type Config } from "./config.ts";
import { ensureCert, trustLine } from "./tls.ts";
import { configModelLine } from "./agents/index.ts";
import { DEFAULT_MODEL } from "./agents/claude/claude.ts";
import { brand, cleanKey, hasConfig, introduceIn, renamePersona, savedKey, saveKey, schemeFor, setBrand, writeConfig, writePersona } from "./guide/files.ts";
import { keyFor } from "./guide/choices.ts";
import { fromHere } from "./mac.ts";
import { onPlan, planOf, withPlan } from "./guide/plan.ts";

/** The practice replies are on. */
const isFake = (config: Config) => agentSettings(config, {}).id === "fake";

/** Another model: "fake" is the practice agent, and any other name turns it off. Whichever agent answers keeps its other settings. */
function setModel(config: Config, model: string) {
  if (!config.agent) config.model = model;
  else if (model === "fake") config.agent = { id: "fake" };
  else config.agent = config.agent.id === "fake" ? { id: "claude", auth: "key", model } : { ...config.agent, model };
}

/** The key the agent in config.json uses: Claude's, unless it's another provider's. */
const keyOf = (config: Config) => (isFake(config) ? undefined : keyFor(agentSettings(config, {}))) ?? { env: "ANTHROPIC_API_KEY", provider: "Anthropic" };

// MARK: Flags

/** `--key value words` pairs; a value runs until the next flag. A flag with no value is true. */
function parseFlags(argv: string[]): Record<string, string | true> {
  const out: Record<string, string | true> = {};
  let key: string | null = null;
  for (const arg of argv) {
    const flag = arg.match(/^--([a-z-]+)(?:=(.*))?$/);
    if (flag) {
      key = flag[1];
      out[key] = flag[2] ?? true;
      if (flag[2] !== undefined) key = null;
    } else if (key) {
      out[key] = out[key] === true ? arg : `${out[key]} ${arg}`;
    }
  }
  return out;
}

const flags = parseFlags(process.argv.slice(2));
const flag = (k: string) => (typeof flags[k] === "string" ? (flags[k] as string).trim() : undefined);
const interactive = Boolean(process.stdin.isTTY);
const rl = interactive ? createInterface({ input: process.stdin, output: process.stdout }) : null;

/** A flag's value, or the answer to a question, or the fallback when there's nobody to ask. */
async function ask(key: string, question: string, fallback: string, shown = (v: string) => v): Promise<string> {
  const given = flag(key);
  if (given) { console.log(`${question} ${shown(given)}`); return given; }
  if (!rl) return fallback;
  return (await rl.question(`${question} `)).trim() || fallback;
}

/**
 * One line read without showing it: typed or pasted at the keyboard, or the first line of stdin
 * when it isn't a terminal (`--key -` in a script). Only the characters a key can hold are kept.
 */
async function secret(question: string): Promise<string> {
  const input = process.stdin;
  if (!input.isTTY) {
    let text = "";
    for await (const chunk of input) { text += chunk; if (text.includes("\n")) break; }
    return cleanKey(text.split("\n")[0]);
  }
  process.stdout.write(question);
  input.setRawMode(true);
  input.setEncoding("utf8");
  input.resume();
  return new Promise((resolve) => {
    let typed = "";
    const onData = (chunk: string) => {
      for (const ch of chunk) {
        if (ch === "\u0003") { input.setRawMode(false); process.stdout.write("\n"); process.exit(130); }
        if (ch === "\r" || ch === "\n") {
          input.off("data", onData);
          input.setRawMode(false);
          input.pause();
          process.stdout.write("\n");
          return resolve(cleanKey(typed));
        }
        typed = ch === "\u007f" || ch === "\b" ? typed.slice(0, -1) : typed + ch;
      }
    };
    input.on("data", onData);
  });
}

/** An API key as it's safe to print: the start and the last four characters. */
const masked = (key: string) => (key.length > 16 ? `${key.slice(0, 7)}...${key.slice(-4)}` : "(hidden)");

// MARK: Files

/** The port in a local address like localhost:8787, which is the port the server listens on. */
const localPort = (host: string) => (isLocalHost(host) ? Number(host.split(":")[1]) || undefined : undefined);

/** persona.md from these answers, saying where the old one went. */
function persona(name: string, you: string, about: string) {
  const saved = writePersona(name, you, about);
  if (saved) console.log(`Your old persona.md is saved as server/${saved}.`);
}

/** Copies the push key into this folder (private, and git ignores *.p8) and returns config.json's "apns". */
function saveApns({ source, ...apns }: ApnsConfig & { source: string }): ApnsConfig {
  const into = file(apns.keyFile);
  if (resolve(source) !== resolve(into)) copyFileSync(source, into);
  chmodSync(into, 0o600);
  return apns;
}

/** HALFWILD_MODEL=fake in the shell: the fake model wins over any key, unless --model names another. */
const wantsFake = process.env.HALFWILD_MODEL === "fake";

const hasKey = (config: Config) => { const { env } = keyOf(config); return Boolean(process.env[env] || savedKey(env)); };

/** Lets go of every phone: its token, its push tokens, and the codes it came with. */
function forgetPhones() {
  if (!existsSync(file("data.db"))) return;
  const db = new DatabaseSync(file("data.db"));
  for (const table of ["phones", "pair_codes", "devices", "activity_start_tokens"]) {
    try { db.exec(`delete from ${table}`); } catch { /* an older data.db without it */ }
  }
  db.close();
}

/** The Claude parts are large, so they come only when Claude answers with an API key. A plan runs the Claude Code that's here already. */
function getClaude(config: Config) {
  const folder = join(serverDir, "agents", "claude");
  const settings = agentSettings(config, {});
  if (home !== serverDir || settings.id !== "claude" || onPlan(settings)) return;
  // Already here, and the ones this version of Halfwild asks for.
  const when = (path: string) => (existsSync(join(folder, path)) ? statSync(join(folder, path)).mtimeMs : 0);
  if (when("node_modules/.package-lock.json") >= when("package-lock.json")) return;
  console.log("\nGetting the Claude parts. About 400 MB, once.");
  try { execFileSync("npm", ["ci", "--no-audit", "--no-fund"], { cwd: folder, stdio: "inherit" }); }
  catch { stop("npm couldn't get the Claude parts.", "Check your internet connection, then run setup again. What you've already set stays."); }
}

/** The app's name and link scheme live in ../app/Brand.xcconfig, so the app and the server agree. */
const writeBrand = (name: string, scheme: string) => setBrand({ BRAND_NAME: name, BRAND_URL_SCHEME: scheme });

/** Stops setup before it writes anything: what's wrong, then the one next step. */
function stop(problem: string, next: string): never {
  console.error(fromHere(`\n${problem}\n${next}\n`));
  process.exit(1);
}

/**
 * --apns: checks the .p8 key Apple gave you and the ids that go with it, before anything is
 * written. The key's contents are never printed.
 */
function apnsFromFlags(before: ApnsConfig | undefined): ApnsConfig {
  const given = flag("apns");
  const example = "./halfwild setup --apns ~/Downloads/AuthKey_ABC123DEFG.p8";
  if (!given) stop("--apns needs the path to the key you downloaded from Apple.", `For example: ${example}`);
  // ./halfwild runs this from server/, so a path typed from the repo's folder is tried from there too.
  const typed = given.replace(/^~(?=\/|$)/, homedir());
  const path = [resolve(typed), resolve(home, "..", typed)].find((p) => existsSync(p) && statSync(p).isFile());
  if (!path) stop(`There's no file at ${given}.`, `Check the path, then: ${example}`);
  let isKey = false;
  try {
    const text = statSync(path).size < 10_000 ? readFileSync(path, "utf8") : "";
    isKey = text !== "" && createPrivateKey(text).asymmetricKeyType === "ec";
  } catch { /* not a key */ }
  if (!isKey) stop(`${basename(path)} doesn't look like Apple's push key (a .p8 file).`, "Download it again from developer.apple.com: Certificates, Identifiers & Profiles, Keys (SETUP.md, Notifications).");

  const tenChars = (v: string | undefined) => (v && /^[A-Z0-9]{10}$/i.test(v) ? v.toUpperCase() : undefined);
  // A second download is named "AuthKey_ABC123DEFG (1).p8"; the id is still the 10 after AuthKey_.
  const keyId = tenChars(flag("key-id") ?? basename(path).match(/^AuthKey_([A-Z0-9]{10})(?![A-Z0-9])/i)?.[1]);
  if (!keyId) stop("The key id isn't in the file's name, or isn't 10 letters and digits.", "Add it from developer.apple.com, Keys: --key-id ABC123DEFG");
  const teamId = tenChars(flag("team-id") ?? (brand("BRAND_TEAM") || before?.teamId));
  if (!teamId) stop("No Team ID yet, or it isn't 10 letters and digits.", "Add it from developer.apple.com, Account, Membership details: --team-id YOURTEAMID (or set BRAND_TEAM in app/Brand.xcconfig)");
  const prefix = brand("BRAND_BUNDLE_PREFIX");
  const bundleId = flag("bundle-id") ?? (prefix && prefix !== "com.example" ? `${prefix}.agent` : before?.bundleId);
  if (!bundleId) stop("The app's id isn't set yet: app/Brand.xcconfig still has the bundle prefix com.example.", "Run ./halfwild phone first, which picks one, or add --bundle-id com.yourname.agent");
  const production = "production" in flags ? !/^(no|false)$/i.test(flag("production") ?? "") : before?.production ?? false;
  // Saved as AuthKey_<id>.p8 whatever the download was called, so git always ignores it (*.p8).
  return { keyFile: `AuthKey_${keyId}.p8`, keyId, teamId, bundleId, production, source: path } as ApnsConfig & { source: string };
}

// MARK: Run

const existing: Config | null = hasConfig() ? JSON.parse(readFileSync(file("config.json"), "utf8")) : null;
if (existing && "key" in flags && withPlan(agentSettings(existing, {}))) {
  const { plan, key, name } = planOf(agentSettings(existing, {})), { folder } = agentSettings(existing, {});
  stop(`${existing.name} uses your ${plan}, so there's no key to change.`, `To use an ${key} API key instead: run ./halfwild agent, ${folder ? "pick its folder again, and type key" : `and type ${name === "Codex" ? "openai" : "key"} at the list`}.`);
}
const apns = "apns" in flags ? apnsFromFlags(existing?.apns) as ApnsConfig & { source: string } : undefined;
const changes: string[] = [];
let config: Config;
let brandChanged = false;

if (!existing) {
  console.log("\nSet up your agent\n");
  const name = await ask("name", "What should your agent be called?", brand("BRAND_NAME") || "Halfwild");
  const you = await ask("you", "What's your first name?", "");
  const about = await ask("about", `One line ${name} should know about you:`, "");
  console.log("\nThe phone reaches this computer through a tunnel (SETUP.md, An address of your own).");
  const port = Number(flag("port")) || 8787;
  const host = cleanHost(await ask("host", "Your tunnel's address, or press Return to test on the simulator:", `localhost:${port}`));
  // HALFWILD_MODEL=fake: the fake model goes in config.json, key or no key, so later commands don't
  // need the variable again.
  const model = flag("model") ?? (wantsFake ? "fake" : DEFAULT_MODEL);
  config = { name, scheme: schemeFor(name), model, port: localPort(host) ?? port, host, macToken: newToken() };
  if (apns) config.apns = saveApns(apns);
  writeConfig(config);
  persona(name, you, about);
  brandChanged = writeBrand(name, config.scheme!);
} else {
  config = { ...existing };
  config.macToken ??= newToken(); // a setup from before each phone had its own token
  console.log(`\n${existing.name} is already set up. Changing only what you ask for.\n`);

  const asked = ["name", "you", "about", "host", "key", "model", "port", "new-token", "apns"].some((k) => k in flags);
  let host = flag("host");
  if (!asked && rl) {
    host = (await rl.question(`Your tunnel's address (Return keeps ${existing.host ?? "localhost:8787"}): `)).trim() || undefined;
  }
  if (host !== undefined && cleanHost(host) !== existing.host) {
    config.host = cleanHost(host);
    changes.push(`Address: ${config.host}`);
    const port = localPort(config.host);
    if (port && port !== config.port) { config.port = port; changes.push(`Port: ${port}`); }
  }
  const name = flag("name");
  if (name && name !== existing.name) {
    config.name = name;
    config.scheme = schemeFor(name);
    brandChanged = writeBrand(name, config.scheme);
    changes.push(renamePersona(existing.name, name)
      ? `Name: ${name}, in persona.md too`
      : `Name: ${name} (persona.md doesn't say "You are ${existing.name}", so it's as it was; edit it by hand if you like)`);
  }
  const model = flag("model") ?? (wantsFake ? "fake" : undefined);
  if (model && model !== (isFake(existing) ? "fake" : agentSettings(existing, {}).model)) {
    setModel(config, model);
    changes.push(configModelLine(config));
  }
  if (flag("port") && Number(flag("port")) !== existing.port) {
    config.port = Number(flag("port"));
    if (isLocalHost(config.host)) config.host = `localhost:${config.port}`;
    changes.push(`Port: ${config.port}`);
  }
  if (flags["new-token"]) {
    config.macToken = newToken();
    delete config.token;
    forgetPhones();
    changes.push("A new key, and every phone is let go: pair yours again with ./halfwild pair");
  }
  if (flag("you") || flag("about")) {
    const you = flag("you"), about = flag("about");
    if (!existsSync(file("persona.md"))) persona(config.name, you ?? "", about ?? "");
    const said = introduceIn(you, about);
    if (you) changes.push(said.you ? `Your name: ${you}, in persona.md` : `persona.md is as it was: it doesn't say "You are ${config.name}, a personal agent", so add your name by hand if you like`);
    if (about) changes.push(said.about ? `About you: ${about}, in persona.md` : `persona.md is as it was: it doesn't say "You are ${config.name}", so add your line by hand if you like`);
  }
  if (apns) {
    config.apns = saveApns(apns);
    changes.push(`Push: key ${apns.keyId}, team ${apns.teamId}, app ${apns.bundleId}, ${apns.production ? "for TestFlight and App Store builds" : "for builds from Xcode and ./halfwild phone"}`);
  }
  writeConfig(config);
}

// The model runs on your own Anthropic API key (console.anthropic.com, API keys), kept in .env.
// Asked for with --key or --key -, and the first time when there's none and someone's at the keyboard.
const askKey = flags["key"] === true || flags["key"] === "-";
let key = askKey ? undefined : flag("key");
if (askKey || (!key && !hasKey(config) && !isFake(config) && !wantsFake && rl && keyFor(agentSettings(config, {})))) {
  rl?.close();
  key = (await secret(`\nPaste your ${keyOf(config).provider} API key (it stays in server/.env on this computer, and doesn't show as you paste): `)) || undefined;
  if (askKey && !key) console.log("No key came, so nothing changed.");
}
if (key) {
  saveKey(keyOf(config).env, key);
  console.log(`API key saved in server/.env: ${masked(key)}`);
  if (existing) changes.push("API key");
  if (isFake(config) && !flag("model") && !wantsFake) {
    setModel(config, DEFAULT_MODEL);
    writeConfig(config);
    changes.push(`${configModelLine(config)}. The fake model is off.`);
  } else if (isFake(config) && wantsFake) {
    console.log(fromHere(`The fake model stays on, because HALFWILD_MODEL=fake is set. To use Claude later: ./halfwild setup --model ${DEFAULT_MODEL}`));
  }
}
rl?.close();

getClaude(config);

// Testing on the simulator: a certificate only this Mac and its simulators trust.
let trust = "";
if (isLocalHost(config.host)) {
  const cert = ensureCert(file("tls"));
  if (cert.madeServer) changes.push(`The local certificate, good for ${cert.serverDays} days`);
  // ./halfwild sim --live and ./halfwild pair --sim trust it on the simulator they use.
  if (cert.madeAuthority && !process.env.HALFWILD_CLI) trust = `\nTrust the local certificate on the booted simulator once:\n  ${trustLine(file("tls"))}\n`;
}

const restart = "If the server runs in a Terminal tab, restart it: Control-C there, then ./halfwild server";
const brandNote = brandChanged ? `\nThe app is now called ${config.name} too (app/Brand.xcconfig). ./halfwild sim and ./halfwild phone build it with the new name.\n` : "";
if (!existing) {
  console.log(fromHere(`
Done. ${config.name} is set up.
${configModelLine(config)}

  Personality:  persona.md
  Settings:     config.json (keep this private: it holds the key to your agent)
  ${config.apns ? `Push:         ${config.apns.keyFile}, for ${config.apns.bundleId}
  ` : ""}${hasKey(config) ? "API key:      .env (keep this private too)" : isFake(config) ? "API key:      not needed for the fake model. For Claude: ./halfwild setup --key" : "API key:      none yet. Add one with ./halfwild setup --key"}
${trust}${process.env.HALFWILD_CLI ? "" : `
Next:
  ./halfwild sim      the app on the simulator, with practice data
  ./halfwild server   start ${config.name}
  ./halfwild pair     show the QR code your phone scans
`}${brandNote}`));
} else if (changes.length) {
  console.log(fromHere(`Changed:\n${changes.map((c) => `  ${c}`).join("\n")}\n${trust}${brandNote}\n${restart}\n`));
} else {
  console.log(fromHere(`Nothing changed. To change something, say what:
  ./halfwild setup --host your-address
  ./halfwild setup --name NewName
  ./halfwild setup --new-token
${trust}`));
}
