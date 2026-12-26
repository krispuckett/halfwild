// The guide: ./halfwild with nothing after it, and ./halfwild ~/folder. It takes someone from a
// fresh copy to their own agent answering on their iPhone, and later says how things are, or fixes them.
//
// It keeps no record of how far it got. Every run looks at what's true and goes on from the first
// thing that isn't, so a closed window, a restarted Mac and a second look are all the same case.
//
//   agent-steps.ts   who answers, their key, their name, and one real reply
//   phone-steps.ts   Apple's tools, the address, the app on the phone
//   front.ts         how it talks: a person at a terminal (screen.ts), or a coding agent (JSON)
//
// Also here: ./halfwild key, agent, access, limit and phones. The phone's own words name them.

import { appendFileSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { spawn } from "node:child_process";
import { join, resolve } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { codeMark } from "../code.ts";
import { changeConfig, dailyReplies, file, httpsPort, loadConfig, pairingHost, type AgentSettings } from "../config.ts";
import { configModelLine, makeAgent } from "../agents/index.ts";
import { access, agentName, choose, claudeParts, getClaudeParts, hasPrice, inSwitch, introduce, isBegun, isProven, noServer, openAccessWindow, openKeyWindow, planIsHere, prove, ready, save, settingsNow, signInLine, toolKey, type Guide } from "./agent-steps.ts";
import { askPlan, onPlan, planFix, planOf, runsOn, signInWords, withPlan } from "./plan.ts";
import { lookIn, pastedFolder, realFolder, type Program } from "./a-folder.ts";
import { KEY_NAMES, keyFor } from "./choices.ts";
import { hasConfig, saveKey, writeConfig } from "./files.ts";
import { Agent, EXIT, Needed, pace, Plain, sleep, Stopped, type Front } from "./front.ts";
import * as jobs from "./jobs.ts";
import * as server from "./our-server.ts";
import { catchUp, checkMac, day, headStart, isFreeBuild, isOnRoad, onlyPretend, phone, renew, road, runsOut, simulator, startXcode, whichPhone, xcode } from "./phone-steps.ts";
import { canDraw, Screen, stoppedLine } from "./screen.ts";
import * as switching from "./switching.ts";
import { isLaptop, macOS, run } from "./this-mac.ts";
import { ANYWHERE, bold, COMMAND, count, good, list, quiet, warn } from "./words.ts";

const DAY = 86_400_000;
/** While another agent is being tried: what to say if it's stopped there. */
let staysOn: string | undefined;
/** The guide is over, and this window keeps the server going. */
let staying = false;

/** Makes sure the server is up, and on the code that's here: one from before an update is started again. `now` is its health. Answers false when it wouldn't start. */
const onThisCode = (now?: server.Health) => (now && now.code !== codeMark() ? server.restart() : server.ensure());

// MARK: From the start, or from wherever it was

type Args = { flags: Map<string, string>; words: string[] };

/** `again`: whoever was picked before, ask. */
async function guide(g: Guide, args: Args, again = args.flags.has("agent")) {
  const folder = folderFrom(g, args);
  let toIPhone = false;
  if (isBegun() && folder !== undefined) {
    if (settingsNow().folder !== folder) await change(g, args, folder);
    args.flags.delete("folder");
  }

  if (isBegun()) {
    const was = await server.health();
    // Before it may start again: only a server that was there knows which phone took the link.
    const caught = await catchUp(true);
    if (!(await onThisCode(was))) throw noServer();
    const phones = await server.phoneList().catch(() => []);
    // An iPhone that's connected needs nothing more. One that isn't yet is what --iphone yes is for.
    const connected = isOnRoad() && phones.find((p) => jobs.noted("iphone", p.id));
    const wanted = args.flags.get("iphone") === "yes";
    if (phones.length && !(wanted && !connected)) return status(g, !was, wanted && connected && !caught ? connected.name : undefined);
    // From the pretend iPhone to a real one: a coding agent's next command has to say so again, or it's told all is well.
    toIPhone = phones.length > 0;
  }

  const missing = await checkMac();
  let where = isOnRoad() && !toIPhone ? "iphone" as const : await whichPhone(g, missing, speed());
  await startXcode(g, missing);
  await headStart();

  const before = hasConfig() && !again ? settingsNow() : undefined;
  const settings = await ready(g, before ?? (await choose(g, folder)));
  if (!before) planIsHere(g, settings);
  if (JSON.stringify(settings) !== JSON.stringify(before)) { await save(settings); if (await server.health()) await server.restart(); }
  g.front.settled(...AGENT_FLAGS);
  getClaudeParts(settings);
  await introduce(g);
  g.front.settled("name", "you", "about");
  await prove(g);

  await headStart();
  if (where === "iphone") await road(g);
  await xcode(g, where === "iphone");
  let end = where === "iphone" ? await phone(g) : await simulator(g);
  if (end === "simulator") { where = "simulator"; end = await simulator(g); }
  await finished(g, where, end.kept);
}

/** The answers that end up in the agent's settings. */
const AGENT_FLAGS = ["agent", "folder", "program", "trust-folder", "model", "key", "pass-"];
/** Every flag there is. A mistyped one is said, so nobody thinks it did something. */
const FLAGS = [...AGENT_FLAGS, "iphone", "name", "you", "about", "hello", "public-name", "keep-running", "phone", "team", "json"];

/** Practice replies are only the start, so where a real one comes from is said wherever things are summed up. */
const practice = () => (settingsNow().id === "fake" ? [`These are practice replies. For a real one: ${ANYWHERE} agent`] : []);

/** The folder this run was given, from where the person is, as it is on the disk. A coding agent's next command names it again, until it's saved. */
function folderFrom(g: Guide, args: Args): string | undefined {
  const typed = args.words[0] ?? args.flags.get("folder");
  if (!typed) { args.flags.delete("folder"); return undefined; }
  const folder = realFolder(resolve(pastedFolder(typed)));
  if (g.front.keyboard) args.flags.delete("folder"); else { args.flags.set("folder", folder); g.front.given?.("folder"); }
  return folder;
}

/** Bytes a second, from the first download the halfwild script made. */
function speed(): number | undefined {
  try { return Number(readFileSync(join(jobs.tools, "speed"), "utf8")) || undefined; } catch { return undefined; }
}

const awake = async () => ((await isLaptop())
  ? 'To keep it awake: System Settings, Battery, Options, then "Prevent automatic sleeping on power adapter when the display is off". Leave it plugged in, with the lid open.'
  : 'To keep it awake: System Settings, Energy, then "Prevent automatic sleeping when the display is off".');

async function finished(g: Guide, where: "iphone" | "simulator", kept: boolean) {
  const name = agentName();
  const ends = where === "iphone" && isFreeBuild() ? runsOut() ?? new Date(Date.now() + 7 * DAY) : undefined;
  await g.front.end([
    bold(where === "iphone" ? `${name} is on your iPhone. Say something to it.` : `${name} is on the pretend iPhone. Say something to it.`), ...practice(), "",
    `It answers while this Mac is on and awake${kept ? "" : g.front.keyboard ? ", and this window is open" : ", until it restarts"}.${where === "iphone" ? ` ${await awake()}` : ""}`,
    ...(ends ? ["", `With a free Apple Account, ${name} stops opening on ${day(ends)}, and it can't notify you while it's closed. To renew it, plug in your iPhone and run ${ANYWHERE} phone`] : []),
    ...(signInLine() ? ["", signInLine()!] : []),
    "", quiet(where === "iphone" ? `To see how it's doing, or change something: ${ANYWHERE}` : `When you have your iPhone and its cable, run ${ANYWHERE} --iphone yes`),
  ], true);
  await stay(g, kept);
}

/** Without the background service the server lives as long as this window. */
async function stay(g: Guide, kept: boolean) {
  if (kept || !g.front.keyboard || !server.startedHere()) return;
  staying = true;
  process.stdout.write(`  ${agentName()} is running here. Press Control-C to stop it.\n`);
  while (server.startedHere()) await sleep(pace(1000));
  // Another window stopped it. One that starts it again takes a moment.
  let moved: unknown;
  for (const until = Date.now() + 10_000; !(moved = await server.health()) && Date.now() < until;) await sleep(pace(500));
  process.stdout.write(moved ? `\n  ${agentName()} is running from another window now.\n` : `\n  ${agentName()} has stopped. ${ANYWHERE} starts it again.\n`);
}

// MARK: When it's all set up

const ago = (iso?: string) => {
  const minutes = iso ? Math.round((Date.now() - Date.parse(iso)) / 60_000) : NaN;
  if (Number.isNaN(minutes)) return "";
  return minutes < 2 ? "seen just now" : minutes < 60 ? `seen ${minutes} minutes ago` : minutes < 1440 ? `seen ${count(Math.round(minutes / 60), "hour")} ago` : `seen ${count(Math.round(minutes / 1440), "day")} ago`;
};

/** How many replies have gone today, counted by the server. */
function repliesToday(): number {
  try {
    const db = new DatabaseSync(file("data.db"), { readOnly: true });
    const now = new Date();
    const pad = (n: number) => String(n).padStart(2, "0");
    const row = db.prepare("select * from reply_counts where day = ?").get(`${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`) as Record<string, unknown> | undefined;
    db.close();
    return Number(Object.entries(row ?? {}).find(([k]) => k !== "day")?.[1] ?? 0);
  } catch { return 0; }
}

/** Whether the running server is on these settings and this code. One that started before a change isn't. */
function isOn(health: server.Health, settings: AgentSettings): boolean {
  const agent = makeAgent(settings);
  // Codex and Antigravity choose their own model as they go, so it's only held to one that was asked for.
  const named = settings.model || ["claude", "api", "fake"].includes(agent.id);
  return health.code === codeMark() && health.name === loadConfig().name && health.agent?.id === agent.id && health.agent.label === agent.label && health.agent.auth === agent.auth && (!agent.folder || health.agent.access === agent.access) && (!named || health.model === agent.model);
}

/** Mends what's wrong, then says how things are in a few lines. Nothing here costs anything. */
async function status(g: Guide, justStarted: boolean, already?: string) {
  const name = agentName();
  const left = switching.going(settingsNow());
  switching.drop();
  if (left) g.front.tell(`The switch to ${runsOn(left, makeAgent(left).label)} wasn't finished, so ${name} still runs on ${runsOn(settingsNow(), makeAgent(settingsNow()).label)}. To try again: ${ANYWHERE} agent`);
  const settings = await ready(g, settingsNow());
  if (JSON.stringify(settings) !== JSON.stringify(settingsNow())) { await save(settings); await server.restart(); }
  await claudeParts(g, settings);
  let health = await server.health();
  // The server looked before this did, or it's still on settings or code from before a change.
  if (health && (health.agent?.state === "problem" || !isOn(health, settings))) { await server.restart(); health = await server.health(); }
  if (!health) throw noServer();
  if (isOnRoad()) await road(g);
  const kept = await server.inBackground();
  const phones = await server.phoneList();
  const ends = isOnRoad() ? runsOut() : undefined;
  const { host } = loadConfig();
  const strayed = isOnRoad() ? undefined : await server.simulatorStrayed();
  const until = server.startedHere() ? (g.front.keyboard ? "until this window closes or the Mac restarts" : "until the Mac restarts")
    : (await server.inAWindow()) ? "in another Terminal window, until that closes or the Mac restarts" : "until the Mac restarts";
  const row = (label: string, words: string) => `  ${label.padEnd(9)} ${words}`;
  await g.front.end([
    bold(good(`${name} is ready.`)), ...(justStarted ? [quiet("Its server wasn't running, so I started it.")] : []), ...practice(), "",
    ...(strayed ? [warn(`The app on the pretend iPhone still talks to ${strayed}. ${name} is at ${pairingHost(loadConfig())} now.`), `To connect it: ${ANYWHERE} sim --live, then tap Connect.`, ""] : []),
    row("Agent", `${[runsOn(settings, makeAgent(settings).label), settings.id === "fake" ? "" : health.model].filter((w) => w && !w.startsWith("the ")).join(", ")}${settings.folder ? `, ${makeAgent(settings).access === "full" ? "full access" : "read only"} in ${settings.folder.replace(process.env.HOME ?? "\0", "~")}` : ""}`),
    row(phones.length > 1 ? "Phones" : "Phone", phones.map((p) => [p.name, ago(p.lastSeenAt)].filter(Boolean).join(", ")).join("; ")),
    row("Address", isOnRoad() ? host! : `this Mac only, port ${httpsPort(loadConfig())}`),
    row("Running", kept ? "by itself, and it starts when you log in" : until),
    row("Today", `${repliesToday()} of ${count(dailyReplies(), "reply", "replies")}`),
    ...(ends && ends.getTime() - Date.now() < 9 * DAY ? ["", warn(ends.getTime() < Date.now()
      ? `The app on your iPhone stopped opening on ${day(ends)}. Plug it in and run ${ANYWHERE} phone`
      : `The app on your iPhone stops opening on ${day(ends)}. To renew it, plug your iPhone in and run ${ANYWHERE} phone`)] : []),
    ...(signInLine() ? ["", signInLine()!] : []),
    ...(kept ? [] : ["", `To keep it running all the time: ${ANYWHERE} server --background`]),
    ...(isOnRoad() && !onlyPretend(phones) ? [] : ["", `To put ${name} on your iPhone: ${ANYWHERE} --iphone yes`]),
    ...(already ? ["", `${already} is connected already. To remove it: ${ANYWHERE} phones`] : []),
    "", quiet(`To change something: ${ANYWHERE} agent, key, access, limit or phones`),
  ]);
  await stay(g, kept);
}

// MARK: Changing one thing

/**
 * Another agent. It has to answer once, on a server of its own, before anything here changes, so
 * the phone stays on the old one until then.
 */
async function change(g: Guide, args: Args, folder?: string) {
  const was = settingsNow();
  const label = runsOn(was, makeAgent(was).label);
  if (g.front instanceof Agent) g.front.as("agent");
  let picked = false;
  let next = !g.front.keyboard && folder === undefined && !args.flags.has("agent") ? switching.going(was) : undefined;
  if (!next) {
    switching.drop();
    g.front.tell(`${agentName()} runs on ${label} now. Your threads stay whoever answers: the new one ${was.id === "fake" ? "starts fresh, and doesn't read the practice replies in them" : "reads the recent messages in each"}.`);
    next = await choose(g, folder, was);
    picked = true;
  }
  if (JSON.stringify(next) === JSON.stringify(was)) { g.front.tell("That's the one it runs on already."); return; }
  staysOn = `${agentName()} still runs on ${label}.`;
  inSwitch(true);
  try {
    next = await ready(g, next);
    if (picked) planIsHere(g, next);
    if (!g.front.keyboard) { switching.keep(was, next); g.front.settled(...AGENT_FLAGS); }
    // A hello that costs something waits for the yes that comes with the proof.
    const greets = next.id !== "fake" && !(hasPrice(next) && isProven(next)) && (await server.owesHello());
    next = await prove(g, next);
    const before = loadConfig();
    await save(next);
    if (!(await server.restart())) { const why = noServer(); writeConfig(before); await server.restart(); throw why; }
    switching.drop();
    if (greets && (await server.greet())) g.front.tell(`${agentName()} is saying hello on your phone.`);
  } catch (err) {
    if (err instanceof Needed) throw err;
    switching.drop();
    if (err instanceof Stopped) err.text.push("", staysOn);
    throw err;
  } finally { staysOn = undefined; inSwitch(false); }
}

async function agentCommand(g: Guide, args: Args) {
  if (!isBegun()) { if (g.front instanceof Agent) g.front.as(""); return guide(g, args, true); }
  await change(g, args, folderFrom(g, args));
  const now = makeAgent(settingsNow());
  await g.front.end([bold(good(`${agentName()} runs on ${runsOn(settingsNow(), now.label)}.`)), `${now.model} (${now.billing})`]);
  await stay(g, await server.inBackground());
}

/** The key each provider's name stands for. */
const PROVIDERS: Record<string, AgentSettings> = { claude: { id: "claude", auth: "key" }, openai: { id: "api", auth: "key", provider: "openai" }, gemini: { id: "api", auth: "key", provider: "gemini" } };

/** A new key: for whoever answers, for a provider by name, or for one of the folder's tools. With a coding agent the person pastes it into a window of its own. */
async function keyCommand(g: Guide, args: Args) {
  const asked = args.words[0];
  const now = hasConfig() ? settingsNow() : undefined;
  if (asked && now?.passEnv?.includes(asked)) {
    const value = g.front.keyboard ? await toolKey(g, asked, [`Your agent's tools use ${bold(asked)}.`]) : "";
    if (!value) throw new Stopped("key", ["Nothing was pasted, so nothing changed.", `To add it, run ${ANYWHERE} key ${asked} in Terminal.`]);
    saveKey(asked, value);
    if (await server.health()) await server.restart();
    await g.front.end([bold(good(`${asked} is saved on this Mac.`)), `${agentName()}'s tools can use it from now on.`]);
    return;
  }
  const given = asked === undefined ? undefined : PROVIDERS[asked];
  if (asked && !given) throw new Stopped("key", [warn(`There's no key called ${asked} here.`), `It can be ${list([...Object.keys(PROVIDERS), ...(now?.passEnv ?? [])], "or")}.`]);
  // Another provider's key is saved for later, and whoever answers now goes on.
  const own = now && keyFor(now) && (!given || keyFor(given) === keyFor(now)) ? now : undefined;
  const settings = own ?? given ?? (now ? undefined : PROVIDERS.claude);
  if (!settings) {
    await g.front.end(withPlan(now!) ? [`${agentName()} uses your ${planOf(now!).plan}, so there's no key to change.`, `To use an ${planOf(now!).key} API key instead: run ${ANYWHERE} agent, ${now!.folder ? "pick its folder again, and type key" : `and type ${onPlan(now!) ? "key" : "openai"} at the list`}.`]
      : [`${agentName()} runs on ${makeAgent(now!).label}, which doesn't use a key.`, `To pick another: ${ANYWHERE} agent`]);
    return;
  }
  if (!g.front.keyboard) {
    await openKeyWindow(settings);
    throw new Needed({ at: "key", needs: "person", say: "I've opened a Terminal window that asks for the key. Paste it there, and never in this chat. It stays on your Mac.", wait: 30, then: COMMAND });
  }
  const mark = join(jobs.tools, "key.pid");
  mkdirSync(jobs.tools, { recursive: true });
  writeFileSync(mark, String(process.pid));
  process.once("exit", () => rmSync(mark, { force: true }));
  process.env[keyFor(settings)!.env] = "";
  const checked = await ready(g, settings, true);
  // Its program may have been found somewhere new.
  if (own && JSON.stringify(checked) !== JSON.stringify(own)) await save(checked);
  if (own && isBegun() && (await server.health())) {
    await server.restart();
    await prove(g);
  }
  await g.front.end([bold(good("The key is saved on this Mac.")), own && isBegun() ? `${agentName()} uses it from now on.` : "You can close this window and go back."]);
}

async function accessCommand(g: Guide, args: Args) {
  const settings = hasConfig() ? settingsNow() : undefined;
  if (!settings?.folder) { await g.front.end(["Only an agent in a folder has something to allow. Yours can't open files on this Mac.", `To connect one: ${ANYWHERE} ~/its-folder`]); return; }
  if (withPlan(settings)) {
    const { plan, name, key } = planOf(settings);
    await g.front.end([bold(`${agentName()} is read only in its folder.`), `On a ${plan} it stays that way: with full access, a command could read your ${name} sign-in.`, `Full access needs an ${key} API key. To switch: run ${ANYWHERE} agent, and pick its folder again.`]);
    return;
  }
  const asked = args.words[0];
  let next = settings.access ?? "look";
  if (asked === "look" || asked === "read") next = "look";
  else if (!g.front.keyboard) {
    await openAccessWindow();
    throw new Needed({ at: "access", needs: "person", say: `${agentName()} ${next === "full" ? "has full access to" : "is read only in"} its folder. I've opened a Terminal window that asks you what it may do. Only you can answer it.`, wait: 30, then: COMMAND });
  } else {
    const agent = settings.id as Program;
    next = await access(g, settings.folder, lookIn(settings.folder, agent), agent, "", next);
  }
  if (next !== settings.access) { await save({ ...settings, access: next }); if (await server.health()) await server.restart(); }
  await g.front.end([bold(next === "full" ? `${agentName()} has full access to its folder.` : `${agentName()} is read only in its folder.`)]);
}

/** The app again on an iPhone that's connected already: a free account's needs it every week. Anyone else goes on to connect one. */
async function phoneCommand(g: Guide, args: Args) {
  if (isBegun()) {
    const was = await server.health();
    if (!(await onThisCode(was))) throw noServer();
    if (isOnRoad() && (await server.phoneList()).length) {
      // One that was up before goes on when this stops partway: the iPhone still talks to it.
      if (was) server.leaveRunning();
      try {
        await startXcode(g, await checkMac());
        await headStart();
        await xcode(g, true);
        // One that a closed window left partway was for that time. Someone who asks again gets a new build.
        if (g.front.keyboard) jobs.forgetNote("renewing");
        await g.front.end(await renew(g));
      } catch (err) {
        // The way back is ./halfwild phone: ./halfwild alone would only say how things are.
        if (err instanceof Stopped) err.text = err.text.map((l) => ["again", "to try once more"].reduce((said, end) => said.replace(`${ANYWHERE} ${end}`, `${ANYWHERE} phone ${end}`), l));
        throw err;
      }
      return;
    }
  }
  args.flags.set("iphone", "yes");
  if (g.front instanceof Agent) g.front.as("");
  await guide(g, args);
}

async function limitCommand(g: Guide, args: Args) {
  if (!hasConfig()) throw new Stopped("setup", [`Nothing is set up yet. Run ${ANYWHERE} first.`]);
  const asked = args.words[0];
  if (asked !== undefined) {
    if (!/^\d{1,6}$/.test(asked)) throw new Stopped("limit", [warn("The limit is a whole number of replies a day."), `For example: ${ANYWHERE} limit 50`]);
    changeConfig((c) => { c.dailyReplies = Number(asked); });
  }
  await g.front.end([
    `${bold(count(dailyReplies(), "reply", "replies"))} a day at most. ${repliesToday()} so far today.`,
    ...(asked === undefined ? [`To change it: ${ANYWHERE} limit 50`] : ["It counts from now, with no restart."]),
  ]);
}

async function phonesCommand(g: Guide, args: Args) {
  if (!hasConfig()) throw new Stopped("setup", [`Nothing is set up yet. Run ${ANYWHERE} first.`]);
  if (!(await server.ensure())) throw noServer();
  const [verb, which] = args.words;
  let phones = await server.phoneList();
  const lines = () => phones.map((p, i) => `  ${i + 1}  ${p.name}${[p.system, ago(p.lastSeenAt), p.push ? "" : "no notifications"].filter(Boolean).map((w) => `, ${w}`).join("")}`);
  const pick = (answer?: string) => phones[Number(answer) - 1] ?? phones.find((p) => p.id === answer || p.name === answer);
  let gone = verb === "remove" ? pick(which) : undefined;
  if (verb === "remove" && !gone) throw new Stopped("phones", [warn("That phone isn't on the list."), ...lines(), "", `For example: ${ANYWHERE} phones remove 1`]);
  if (!phones.length) { await g.front.end(["No phone is paired yet.", `To pair one: ${ANYWHERE} pair`]); return; }
  if (!gone && g.front.keyboard) {
    const answer = await g.front.ask({ at: "phones", text: [bold(`Phones that can talk to ${agentName()}`), "", ...lines()], prompt: "Type a number to remove one, or press Return:" });
    if (!answer) { await g.front.end(lines()); return; }
    gone = pick(answer);
    if (!gone) throw new Stopped("phones", [warn("That wasn't one of the numbers.")], `${COMMAND} phones`);
  }
  if (gone) {
    await server.call("DELETE", `phones/${encodeURIComponent(gone.id)}`);
    phones = phones.filter((p) => p !== gone);
    await g.front.end([bold(`${gone.name} is removed.`), "It can't reach your agent any more, and it gets no more notifications.", ...(phones.length ? ["", ...lines()] : [])]);
    return;
  }
  await g.front.end([...lines(), "", `To remove one: ${ANYWHERE} phones remove <number>`]);
}

// MARK: Starting

const COMMANDS: Record<string, (g: Guide, args: Args) => Promise<void>> = { guide, agent: agentCommand, key: keyCommand, access: accessCommand, limit: limitCommand, phones: phonesCommand, phone: phoneCommand };

/** Flags whose value is a person's own words. With nothing after it, one of these is an empty answer. */
const WORDS = ["name", "you", "about", "folder"];

/** Words, and flags with one value each. A flag with nothing after it is a yes, apart from WORDS. */
export function parse(argv: string[]): Args {
  const flags = new Map<string, string>();
  const words: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i].match(/^--([a-z][a-z0-9-]*)(?:=(.*))?$/s);
    if (!flag) { words.push(argv[i]); continue; }
    const next = argv[i + 1];
    if (flag[2] !== undefined) flags.set(flag[1], flag[2]);
    else if (next !== undefined && !next.startsWith("--")) { flags.set(flag[1], next); i++; }
    else flags.set(flag[1], WORDS.includes(flag[1]) ? "" : "yes");
  }
  return { flags, words };
}

/** A person is there to type. A coding agent's own terminal, a script and a log are not. */
function someoneIsThere(env: NodeJS.ProcessEnv): boolean {
  if (env.HALFWILD_KEYBOARD) return env.HALFWILD_KEYBOARD === "1";
  if (env.CI || env.CLAUDE_CODE_CHILD_SESSION || env.CODEX_CI || env.CODEX_THREAD_ID || env.GEMINI_CLI) return false;
  return Boolean(process.stdin.isTTY && process.stdout.isTTY);
}

async function reducedMotion(): Promise<boolean> {
  const [a, b] = await Promise.all([run("defaults", ["read", "com.apple.universalaccess", "reduceMotion"]), run("defaults", ["read", "com.apple.Accessibility", "ReduceMotionEnabled"])]);
  return a.out.trim() === "1" || b.out.trim() === "1";
}

/** What an unknown flag says. */
function unknownFlag(args: Args): Stopped | undefined {
  const odd = [...args.flags.keys()].find((f) => !FLAGS.some((k) => (k.endsWith("-") ? f.startsWith(k) : f === k)));
  return odd === undefined ? undefined : new Stopped("flag", [warn(`There's no --${odd} here, so nothing was done.`), `The ones there are: ${list(FLAGS.map((f) => `--${f}${f.endsWith("-") ? "<name>" : ""}`))}.`]);
}

/** config.json has to be readable before anything else can be asked of it. */
function unreadable(): Stopped | undefined {
  if (!hasConfig()) return undefined;
  try { JSON.parse(readFileSync(file("config.json"), "utf8")); return undefined; }
  catch (err) { return new Stopped("config", [warn("server/config.json can't be read, so nothing can start."), quiet(`What's wrong: ${(err as Error).message.slice(0, 200)}`), "", `Open it in a text editor and fix that spot, then run ${ANYWHERE}`]); }
}

/** At a keyboard, a flag answers its question once. After that the person is asked. */
function answered(front: Front, flags: Map<string, string>): Front {
  const ask = front.ask.bind(front);
  front.ask = async (q) => {
    const given = q.flag === undefined ? undefined : flags.get(q.flag);
    if (given === undefined || (given === "" && q.usual === undefined)) return ask(q);
    flags.delete(q.flag!);
    return given;
  };
  return front;
}

async function frontFor(args: Args, verb: string): Promise<Front> {
  if (!someoneIsThere(process.env) || args.flags.has("json")) {
    args.flags.delete("json");
    // A coding agent's own command may be cut off after two minutes, so it hands back well before.
    const until = (Number(process.env.HALFWILD_STARTED) * 1000 || Date.now()) + (Number(process.env.HALFWILD_PATIENCE) || 55) * 1000;
    const agent = new Agent(args.flags, until, (line) => process.stdout.write(line + "\n"), verb);
    // Whatever is slow today, nothing takes longer than this.
    setTimeout(() => { agent.finish(agent.late()); process.exit(EXIT.time); }, until + 30_000 - Date.now()).unref();
    return agent;
  }
  if (!process.stdout.isTTY || !process.stdin.isTTY || process.env.TERM === "dumb" || process.env.HALFWILD_PLAIN === "1") return answered(new Plain(process.stdin, (s) => process.stdout.write(s)), args.flags);
  const color = !process.env.NO_COLOR;
  return answered(new Screen({
    input: process.stdin, output: process.stdout, color,
    animal: canDraw(process.env, parseInt(await macOS(), 10) || 0), moves: color && !(await reducedMotion()),
    sound: () => void run("afplay", ["/System/Library/Sounds/Glass.aiff"]),
  }), args.flags);
}

async function main() {
  const [first, ...rest] = process.argv.slice(2);
  // For the halfwild script: the line that names the model.
  if (first === "line") { process.stdout.write(configModelLine(loadConfig(), process.env) + "\n"); return; }
  // The mark of the code that's here, for its doctor to hold the running server's to.
  if (first === "mark") { process.stdout.write(codeMark() + "\n"); return; }
  // An agent's program may have things to say while it's checked. They go in a file, not over the page.
  console.log = console.error = (...words: unknown[]) => { mkdirSync(jobs.tools, { recursive: true }); appendFileSync(join(jobs.tools, "guide.log"), words.join(" ") + "\n", { mode: 0o600 }); };
  // And for its doctor: what's wrong with the program that answers on a plan, or when its sign-in ends. Free.
  if (first === "plan") {
    const settings = settingsNow();
    const answer = await askPlan(settings);
    process.stdout.write((answer.ok ? ["ok", `${planOf(settings).program} is signed in with your plan`, ...(answer.signInEnds ? [signInWords(answer.signInEnds)] : [])] : ["fix", ...planFix(answer, settings)]).join("\n") + "\n");
    return;
  }
  // For a coding agent's run, as a job: one real reply, answered as a line of JSON.
  if (first === "proof") { process.stdout.write(JSON.stringify(await server.proof(() => {})) + "\n"); return; }
  if (first === "trial") {
    const next = switching.going(settingsNow());
    process.stdout.write(JSON.stringify(next ? await server.tryOut(next, () => {}) : { ok: false, code: "unknown", message: "The switch was left. Start it again." }) + "\n");
    return;
  }
  const args = parse(rest);
  const shell: Guide["shell"] = {};
  // server/.env was read into this program already. What was in the shell is what's different from it.
  const saved = existsSync(file(".env")) ? readFileSync(file(".env"), "utf8") : "";
  for (const name of KEY_NAMES) if (process.env[name] && !saved.includes(`${name}=${process.env[name]}`)) shell[name] = process.env[name];
  delete process.env.HALFWILD_MODEL;

  // What the next command starts with. A folder and a name go along as flags.
  const front = await frontFor(args, first === "guide" ? "" : first === "agent" ? first : [first, ...args.words].join(" "));
  if (front.keyboard) {
    jobs.forPerson();
    // A Mac that falls asleep stops its downloads, and the server. It may again once this ends.
    spawn("caffeinate", ["-i", "-w", String(process.pid)], { stdio: "ignore", detached: true }).on("error", () => {}).unref();
  }
  const leave = (code: number, last?: string) => {
    front.close(last);
    // With a coding agent, a download goes on by itself, and the next command finds it.
    if (front.keyboard) { jobs.endMine(); server.endMine(); }
    process.exit(code);
  };
  process.on("SIGINT", async () => {
    // Another window may have started the server again since, and it goes on there.
    if (staying) process.stdout.write(!server.startedHere() && (await server.health()) ? `\n  ${agentName()} is still running, from another window.\n` : `\n  ${agentName()} has stopped. ${ANYWHERE} starts it again.\n`);
    leave(130, staying ? undefined : staysOn ? warn(`Stopped. ${staysOn}`) : stoppedLine(jobs.downloading()));
  });
  process.on("SIGTERM", () => leave(143));
  process.on("SIGHUP", () => leave(129));

  try {
    const wrong = unknownFlag(args) ?? unreadable();
    if (wrong) throw wrong;
    await (COMMANDS[first] ?? guide)({ front, shell }, args);
    process.exit(0);
  } catch (err) {
    if (err instanceof Needed) {
      (front as Agent).finish(err.need);
      process.exit(err.need.needs ? EXIT[err.need.needs] : 0);
    }
    const stop = err instanceof Stopped ? err : new Stopped("error", [warn("Something went wrong here, and it isn't your doing."), quiet(String((err as Error)?.message ?? err).slice(0, 300)), `Run ${ANYWHERE} to go on. If it happens again, ${ANYWHERE} doctor has a closer look.`]);
    if (!(err instanceof Stopped)) console.error((err as Error)?.stack ?? err);
    if (front instanceof Agent) { const need = front.stopped(stop); front.finish(need); process.exit(need.needs === "fix" ? EXIT.fix : EXIT.person); }
    const then = stop.then?.replace(COMMAND, ANYWHERE);
    await front.end([...stop.text, ...(then && !stop.text.some((l) => l.includes(then)) ? ["", `Then: ${bold(then)}`] : [])]);
    if (front.keyboard) { jobs.endMine(); server.endMine(); }
    process.exit(EXIT.fix);
  }
}

if (import.meta.main ?? process.argv[1]?.endsWith("main.ts")) await main();
