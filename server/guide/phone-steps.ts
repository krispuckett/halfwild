// The second half: Apple's tools, an address the phone can reach, and the app on the iPhone (or on
// the pretend one). Everything here is slow or waits for a person, so each step says what's going
// on, and goes on by itself the moment it can.

import { existsSync, rmSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { userInfo } from "node:os";
import { join } from "node:path";
import QRCode from "qrcode";
import { appMark } from "../code.ts";
import { cleanHost, file, isLocalHost, loadConfig, changeConfig } from "../config.ts";
import { agentName, finish, mend, noServer, type Guide } from "./agent-steps.ts";
import { brand, hasConfig, setBrand } from "./files.ts";
import { Stopped } from "./front.ts";
import * as jobs from "./jobs.ts";
import * as server from "./our-server.ts";
import * as here from "./this-mac.ts";
import { pasteable } from "../mac.ts";
import { ANYWHERE, bold, good, list, paper, PRODUCT, quiet, typed, warn } from "./words.ts";

/** What the app needs. Xcode 27.3 on the App Store asks for macOS 26.6 (checked December 2026). */
const NEEDS = { macOS: "26.6", xcode: "27", iOS: 27 };
const XCODE_STORE = "macappstore://apps.apple.com/app/id497799835";
/** Downloads in GB, and the room each takes once it's in. */
const SIZE = { xcode: 3.2, ios: 8, metal: 0.7 };

// MARK: Before anything is downloaded

export type Missing = { xcode: boolean; gb: number };

/** Checks what would stop everything later, while it still costs nothing. */
export async function checkMac(): Promise<Missing> {
  const at = await here.findXcode();
  const xcode = !at;
  const version = at ? (await here.xcodeVersion()).version : undefined;
  const old = Boolean(version && !here.atLeast(version, NEEDS.xcode));
  const macOS = await here.macOS();
  if ((xcode || old) && macOS && !here.atLeast(macOS, NEEDS.macOS)) {
    throw new Stopped("macos", [warn(`This Mac is on macOS ${macOS}, and Apple's Xcode needs ${NEEDS.macOS} or newer.`), "Update it in System Settings, General, Software Update.", `Then run ${ANYWHERE} again.`]);
  }
  const ios = xcode || old || !(await here.hasIOS(NEEDS.iOS));
  const metal = xcode || old || !(await here.hasMetal());
  const gb = (xcode || old ? SIZE.xcode : 0) + (ios ? SIZE.ios : 0) + (metal ? SIZE.metal : 0);
  // Room to unpack what comes, and a few GB to build the app.
  const wanted = Math.ceil(gb * 1.3) + 4;
  const free = await here.freeSpace();
  if (free < wanted && gb > 0) {
    throw new Stopped("space", [warn(`This needs about ${wanted} GB free, and this Mac has ${free}.`), `Make some room, then run ${ANYWHERE} again.`]);
  }
  return { xcode: xcode || old, gb: Math.round(gb) };
}

/** "about 40 minutes at your speed", from how fast the first small download came. */
function howLong(gb: number, speed?: number): string {
  if (!speed) return "about 15 minutes on fast internet, an hour or more on slow";
  const minutes = (gb * 1e9) / speed / 60;
  const said = minutes < 8 ? "a few minutes" : minutes < 55 ? `${Math.round(minutes / 5) * 5} minutes` : minutes < 90 ? "an hour" : `${Math.round(minutes / 60)} hours`;
  return `about ${said} at your speed`;
}

/** The first page: what this is, how much there is to get, and which phone. */
export async function whichPhone(g: Guide, missing: Missing, speed?: number): Promise<"iphone" | "simulator"> {
  let wrong: string[] = [];
  for (;;) {
    const answer = (await g.front.ask({
      at: "iphone", flag: "iphone", choices: ["yes", "simulator"],
      text: [
        ...wrong, bold(`${PRODUCT} puts your own AI agent on your iPhone.`), "Your Mac runs it, and your phone talks to it.", "",
        ...(missing.gb ? [`There's about ${missing.gb} GB to download, mostly Apple's free tools: ${howLong(missing.gb, speed)}.`, ""] : []),
        `You'll need your iPhone, on iOS ${NEEDS.iOS} or newer, and its cable.`, quiet("On the iPhone: Settings, General, About says which iOS it has."),
        ...(g.front.keyboard ? [] : ["Do you have them, or shall we use a pretend iPhone on this Mac?"]),
      ],
      prompt: "Press Return if you have them, or s for a pretend iPhone:",
    })).toLowerCase();
    if (answer === "" || answer === "y" || answer === "yes") { return "iphone"; }
    if (answer === "s" || answer === "simulator") { return "simulator"; }
    wrong = [warn("Press Return, or type s."), ""];
  }
}

/** Gets Xcode's download going first, since it's the longest. */
export async function startXcode(g: Guide, missing: Missing) {
  if (!missing.xcode || here.xcodeIsComing()) return;
  if (!jobs.once("page-xcode")) return;
  await here.open(XCODE_STORE);
  if (!g.front.keyboard) { g.front.tell("I've opened Xcode in the App Store on your Mac. Click Get, then Install. It may ask for your Apple Account's password."); return; }
  await g.front.ask({
    at: "xcode",
    text: [bold("First, Xcode: Apple's free app for making apps."), "", "I've opened it in the App Store. Click Get, then Install.", "It may ask for your Apple Account's password. We can go on while it downloads."],
    prompt: "Press Return once it's on its way:",
  });
}

/** Xcode's iPhone part is the longest of all, so it starts the moment Xcode can get it. */
export async function headStart() {
  if ((await here.findXcode()) && (await here.xcodeIsSetUp()) && !(await here.hasIOS(NEEDS.iOS))) jobs.start("ios", ["xcodebuild", "-downloadPlatform", "iOS"]);
}

// MARK: The road to the phone

export const isOnRoad = () => hasConfig() && !isLocalHost(loadConfig().host);

/** An address the phone can reach from anywhere, private to the person's own devices. */
export async function road(g: Guide) {
  const name = agentName();
  const { host } = loadConfig();
  if (isOnRoad() && (await server.health(host))) return;
  if (isOnRoad() && !host!.split(":")[0].endsWith(".ts.net")) {
    // An address of their own, from ./halfwild setup --host.
    await g.front.wait({
      at: "address", for: "person", every: 5000, text: [warn(`Nothing answers at https://${host}.`), "", `Start what leads there again. I'll go on once ${name} answers.`],
      look: async () => ((await server.health(host)) ? true : undefined),
    });
    return;
  }

  let command = here.tailscale();
  if (!command) {
    if (jobs.once("page-tailscale")) await here.open(here.TAILSCALE.store);
    command = await g.front.wait({
      at: "tailscale", for: "person", every: 2000,
      text: [
        bold("Your phone needs a private way to reach this Mac, from anywhere."), "Tailscale makes one, and it's free.", "",
        "  1  On this Mac: I've opened it in the App Store. Click Get, then open it and sign in.", "  2  On your iPhone: get Tailscale from the App Store, and sign in with the same account.", "",
        typed("I'll go on once this Mac has it."),
      ],
      look: async () => here.tailscale(),
    });
  }
  let now = await here.road(command);
  if (!now.on) {
    if (jobs.once("open-tailscale", 3)) await here.open("-a", "Tailscale");
    now = await g.front.wait({
      at: "tailscale", for: "person", every: 2000,
      text: [bold("Tailscale is here, and it isn't connected yet."), "", "I've opened it. Sign in, and say yes when macOS asks to add a VPN.", "I'll go on once this Mac is connected."],
      look: async () => { const r = await here.road(command!); return r.on ? r : undefined; },
    });
  }
  if (!now.phone) {
    const seen = await g.front.wait<here.Road | "skip">({
      at: "tailscale-phone", for: "person", every: 3000, keys: { "": "skip" },
      text: [good("This Mac is connected."), "", bold("Now your iPhone."), "Get Tailscale from the App Store there, and sign in with the same account.", "", typed("I'll go on once it's connected. If it is already, press Return.")],
      look: async () => { const r = await here.road(command!); return r.phone ? r : undefined; },
    });
    if (seen !== "skip") now = seen;
  }
  g.front.tell(good(now.phone ? "Your iPhone is connected to this Mac." : "This Mac is connected."));
  await serve(g, command, now);
}

/** Points Tailscale's own secure address at the server, and never at the open internet. */
async function serve(g: Guide, command: string, now: here.Road) {
  const { port } = loadConfig();
  const door = await here.doorway(command, now.address, port);
  // From the App Store its command is inside the app, where no Terminal window finds it.
  const cli = (process.env.PATH ?? "").split(":").some((p) => join(p, "tailscale") === command) ? "tailscale" : pasteable(command);
  if (!door) throw new Stopped("tailscale", [warn("Tailscale is already sharing other things from this Mac on every port it can use."), `To see them: ${cli} serve status`, `Turn off one you don't need, like: ${cli} serve --https=10000 off`, `Then run ${ANYWHERE} again.`]);
  if (door.open) throw new Stopped("tailscale", [warn("Tailscale is set to show that address to the whole internet."), `Turn that off with: ${cli} funnel --https=${door.https} off`, `Then run ${ANYWHERE} again.`]);
  const address = `${now.address}${door.https === 443 ? "" : `:${door.https}`}`;
  if (!door.ours) {
    if (!now.secure) {
      await g.front.ask({
        at: "public-name", flag: "public-name", choices: ["yes"],
        text: [
          bold("One thing to know first."), "", `Secure addresses are listed publicly, and this one has your Mac's name in it: ${now.address.split(".")[0]}`,
          "Only your own devices can open it.", "",
          "To rename it first: login.tailscale.com, Machines, the three dots by this Mac, Edit machine name.",
          typed(`Press Control-C to go and do that, then run ${ANYWHERE} again.`),
        ],
        prompt: "Press Return to go on:",
      });
    }
    jobs.start("serve", [command, "serve", "--bg", ...(door.https === 443 ? [] : [`--https=${door.https}`]), String(port)]);
    const page = () => jobs.output("serve").match(/https:\/\/login\.tailscale\.com\/\S+/)?.[0];
    const over = () => jobs.look("serve").state !== "running";
    const first = await g.front.wait({ at: "tailscale", for: "mac", every: 300, text: ["Making a secure address for this Mac."], look: async () => (over() ? "over" : page() ? "page" : undefined) });
    if (first === "page") {
      if (jobs.once("page-serve", 5)) await here.open(page()!);
      await g.front.wait({
        at: "tailscale-approve", for: "person", every: 1000,
        text: [bold("One page to approve."), "", "It's Tailscale's, and it's open in your browser. I'll go on after that.", "", quiet(page()!)],
        look: async () => (over() ? true : undefined),
      });
    }
    const { state, log } = jobs.look("serve");
    jobs.forget("serve");
    if (state !== "done") throw new Stopped("tailscale", [warn("Tailscale didn't make the address."), quiet(log.trim().split("\n").slice(-3).join(" ").slice(0, 300)), `Fix that, then run ${ANYWHERE} again.`]);
  }
  changeConfig((c) => { c.host = cleanHost(address); });
  const began = Date.now();
  const answers = await g.front.wait({
    at: "address", for: "mac", every: 2000, text: ["Checking that your Mac answers at its new address. The first time takes up to a minute."],
    look: async () => ((await server.health(address)) ? true : Date.now() - began > 120_000 ? false : undefined),
  });
  if (!answers) throw new Stopped("address", [warn(`Your Mac doesn't answer at ${address} yet.`), "A new address can take a few minutes. Check that Tailscale is connected on this Mac.", `Then run ${ANYWHERE} again.`]);
  g.front.tell(good("Your Mac's address works."));
}

// MARK: Xcode

/** Xcode, set up, with what the app needs. `account` when it's for a real iPhone, which Apple wants signed. */
export async function xcode(g: Guide, account: boolean) {
  const store = async () => { if (jobs.once("page-xcode")) await here.open(XCODE_STORE); };
  if (!(await here.findXcode())) {
    if (!here.xcodeIsComing()) {
      await store();
      await g.front.wait({
        at: "xcode", for: "person", every: 2000, text: [bold("Xcode isn't on its way yet."), "", "It's open in the App Store. Click Get, then Install."],
        look: async () => ((await here.findXcode()) || here.xcodeIsComing() ? true : undefined),
      });
    }
    await g.front.wait({
      at: "xcode", for: "mac", every: 3000, again: 90,
      text: [bold("Xcode is still downloading."), "", typed("Leave this window open and go have a coffee. I'll make a sound when I need you.")],
      look: async () => ((await here.findXcode()) ? true : undefined),
    });
  }
  const { version } = await here.xcodeVersion();
  if (version && !here.atLeast(version, NEEDS.xcode)) {
    await store();
    await g.front.wait({
      at: "xcode", for: "person", every: 5000, text: [bold(`This Mac has Xcode ${version}, and the app needs ${NEEDS.xcode} or newer.`), "", "I've opened it in the App Store. Click Update. I'll go on once it's done."],
      look: async () => { const v = (await here.xcodeVersion()).version; return v && here.atLeast(v, NEEDS.xcode) ? true : undefined; },
    });
  }

  const left = async () => [...((await here.xcodeIsSetUp()) ? [] : ["its license"]), ...(!account || brand("BRAND_TEAM") || (await here.teams()).length ? [] : ["your Apple Account"])];
  let waiting = await left();
  if (waiting.length) {
    const app = (await here.findXcode())!.replace("/Contents/Developer", "");
    if (jobs.once("open-xcode", 5)) await here.open("-a", app);
    const license = waiting.includes("its license");
    const steps = [
      ...(license ? ["Agree to its license. It may ask for your Mac's password.", "If it offers to add iOS, leave that ticked and go on."] : []),
      ...(waiting.includes("your Apple Account") ? ["In the Xcode menu: Settings, Apple Accounts. Sign in. A free account works."] : []),
    ];
    await g.front.wait({
      at: license ? "xcode-first" : "apple-account", for: "person", every: 3000,
      text: [bold("Xcode is here, and needs you once. I've opened it."), "", ...steps.map((s, i) => `  ${i + 1}  ${s}`), "", typed("I'll go on by myself after that.")],
      line: () => quiet(`Still waiting for ${list(waiting)}.`),
      look: async () => { waiting = await left(); return waiting.length ? undefined : true; },
    });
  }

  const net = ["Check this Mac's internet connection and its free space.", `Then run ${ANYWHERE} again.`];
  const percent = (log: string) => { const p = log.match(/(\d+(?:\.\d+)?)%/g)?.at(-1); return p ? `${Math.floor(parseFloat(p))}%` : "Starting"; };
  if (!(await here.hasIOS(NEEDS.iOS))) {
    jobs.start("ios", ["xcodebuild", "-downloadPlatform", "iOS"]);
    await finish(g, "ios", "ios", [bold("Getting Xcode's iPhone part, about 8 GB."), "", typed("I'll make a sound when I need you. If you close this window, it goes on.")], () => [warn("Xcode's iPhone part didn't all arrive."), ...net], percent);
  }
  if (!(await here.hasMetal())) {
    jobs.start("metal", ["xcodebuild", "-downloadComponent", "MetalToolchain"]);
    await finish(g, "metal", "metal", ["One last part of Xcode. It draws the app's sky."], () => [warn("Xcode's Metal part didn't all arrive."), ...net], percent);
  }
}

// MARK: The iPhone

/** The iPhone that's plugged in, trusted, new enough, and in Developer Mode. Nothing when the person chose the pretend one, if that's on offer. */
async function iphone(g: Guide, pretend = true): Promise<here.Phone | undefined> {
  const name = agentName();
  if (g.front.keyboard) jobs.forgetNote("no-iphone");
  const began = jobs.since("no-iphone");
  // One that was picked by name may be unplugged by now, and the one that's left isn't it.
  const given = g.front.given?.("phone");
  const named = Number(given) ? undefined : given;
  const phones = await g.front.wait<here.Phone[] | "simulator">({
    at: "plug-in", for: "person", every: 2000, ...(pretend ? { keys: { s: "simulator" as const } } : {}),
    text: [bold(`Plug ${named || "your iPhone"} into this Mac and unlock it.`), "", "If it asks whether to trust this Mac, tap Trust and type its passcode.", ...(pretend ? ["", typed(quiet("No iPhone handy? Press s for a pretend one on this Mac."))] : [])],
    line: () => (Date.now() - began < 60_000 ? "" : "Still no iPhone. Some cables only charge, so try another. If this Mac asks to let an accessory connect, click Allow."),
    look: async () => {
      const all = await here.phones();
      const wired = all.filter((p) => p.wired);
      const near = wired.length ? wired : all;
      return near.length > 1 || (near.length && (!named || near[0].name === named)) ? near : undefined;
    },
  });
  jobs.forgetNote("no-iphone");
  if (phones === "simulator") return undefined;
  let phone = phones[0];
  if (phones.length > 1) {
    let wrong: string[] = [];
    for (;;) {
      const all: here.Phone[] = phones;
      const answer = await g.front.ask({ at: "which-iphone", flag: "phone", choices: all.map((p) => p.name), text: [...wrong, bold("Which iPhone?"), "", ...all.map((p, i) => `  ${i + 1}  ${p.name}`)], prompt: "Type a number, or press Return for 1:" });
      const picked = answer === "" ? all[0] : all[Number(answer) - 1] ?? all.find((p) => p.name === answer);
      if (picked) { phone = picked; break; }
      wrong = [warn("That wasn't one of the numbers."), ""];
    }
  }
  const { udid } = phone;
  const again = async () => (await here.phones()).find((p) => p.udid === udid);
  if (!phone.paired) {
    await here.run("xcrun", ["devicectl", "manage", "pair", "--device", udid], { timeout: 10_000 });
    phone = await g.front.wait({
      at: "trust-mac", for: "person", every: 2000, text: [bold(`${phone.name} doesn't trust this Mac yet.`), "", "Unlock it, tap Trust, and type its passcode."],
      look: async () => { const p = await again(); return p?.paired ? p : undefined; },
    });
  }
  if (phone.system && !here.atLeast(phone.system, String(NEEDS.iOS))) {
    throw new Stopped("ios-version", [warn(`${phone.name} is on iOS ${phone.system}, and ${name} needs iOS ${NEEDS.iOS} or newer.`), "On the iPhone: Settings, General, Software Update.", `Then run ${ANYWHERE} again.`]);
  }
  if (!phone.developer) {
    phone = await g.front.wait({
      at: "developer-mode", for: "person", every: 3000,
      text: [
        bold("Your iPhone has a switch for apps you make yourself."), "", "  1  On the iPhone: Settings, Privacy & Security, then Developer Mode, near the end.", "  2  Turn it on. The iPhone restarts.",
        "  3  Unlock it, say yes when it asks again, and type its passcode.", "", "Keep it plugged in. I'll go on once it's on.",
      ],
      look: async () => { const p = await again(); return p?.developer ? p : undefined; },
    });
    g.front.tell(good("Developer Mode is on."));
  }
  return phone;
}

/** Whose name the app is signed with, and the app's own id. Written to app/Brand.xcconfig once. */
async function sign(g: Guide, again = false) {
  const all = await here.teams();
  let id = brand("BRAND_TEAM");
  if (!id) {
    let team = all[0];
    if (all.length > 1) {
      let wrong: string[] = [];
      for (;;) {
        const answer = await g.front.ask({ at: "team", flag: "team", choices: all.map((t) => t.id), text: [...wrong, bold("Which Apple account should the app be signed with?"), "", ...all.map((t, i) => `  ${i + 1}  ${t.name} ${quiet(t.free ? "free" : "paid")}`)], prompt: "Type a number, or press Return for 1:" });
        const picked = answer === "" ? all[0] : all[Number(answer) - 1] ?? all.find((t) => t.id === answer);
        if (picked) { team = picked; break; }
        wrong = [warn("That wasn't one of the numbers."), ""];
      }
    }
    if (!team) throw new Stopped("apple-account", ["Xcode has no Apple Account to sign the app with.", "In Xcode: Settings, Apple Accounts.", `Sign in there, then run ${ANYWHERE} again.`]);
    id = team.id;
    setBrand({ BRAND_TEAM: id, BRAND_PUSH: team.free ? "NO" : "YES" });
    if (again) jobs.note("another", "yes");
  }
  if (["", "com.example"].includes(brand("BRAND_BUNDLE_PREFIX"))) setBrand({ BRAND_BUNDLE_PREFIX: prefix() });
}
const prefix = (extra = "") => `com.${(userInfo().username.toLowerCase().replace(/[^a-z0-9]/g, "") || "me").replace(/^(?=\d)/, "u")}${extra}.${loadConfig().scheme}`;

export type BuildProblem = "account" | "push" | "taken" | "apps" | "developer" | "locked" | "other";
/** What went wrong with a build or an install, from Apple's own words. */
export function buildProblem(log: string): BuildProblem {
  if (/No Account|sign in with an Apple ID|No signing certificate|session has expired|Unable to log in/i.test(log)) return "account";
  if (/Personal development team|does not support the Push Notifications|Time Sensitive Notifications|aps-environment/i.test(log)) return "push";
  if (/maximum number of apps|app ID limit|maximum App ID limit/i.test(log)) return "apps";
  if (/cannot be registered|already (in use|registered)|failed to register bundle identifier|bundle identifier.{0,60}not available/i.test(log)) return "taken";
  if (/Developer Mode/i.test(log)) return "developer";
  if (/device (is|was) locked|unlock/i.test(log)) return "locked";
  return "other";
}

/** A build that failed for a reason the guide doesn't know: one more try, then who can read the errors. */
/** What went wrong in the build's log: its errors, or its last words when Xcode never got to start. */
export const whyItFailed = (log: string) => {
  const lines = log.split("\n").map((l) => l.trim()).filter(Boolean);
  const errors = lines.filter((l) => /error:/.test(l)).slice(0, 4);
  return (errors.length ? errors : lines.slice(-2)).map((l) => l.slice(0, 200));
};

const buildFailed = (log: string, name: string) => new Stopped("build", [
  warn("The build failed."), "", `Run ${ANYWHERE} to try once more. If it fails again, open this folder in Claude Code or Codex and say: the build failed.`, "",
  ...whyItFailed(log).map(quiet), quiet(`The whole log: app/build/logs/${name}.log`),
]);

/** The app as it is now: its name, and its files. Brand.xcconfig is one of them, with who signs it. */
const appNow = () => `${agentName()}|${appMark()}`;

/**
 * Runs a job on this app, and waits for it with `over`. One that began before the app changed counts for nothing, so it's
 * run again. One that failed between two of a coding agent's commands is told first, once, and the run after that starts it over.
 */
async function onThisApp<T>(job: string, app: string, command: string[], over: () => Promise<T>): Promise<T> {
  for (;;) {
    if (!(jobs.noted(job, app) && jobs.justFailed(job)) && jobs.start(job, command)) jobs.note(job, app);
    const end = await over().catch((err) => {
      if (!(err instanceof Stopped)) throw err;
      if (!jobs.noted(job, app)) return;
      jobs.forgetNote(job);
      throw err;
    });
    if (jobs.noted(job, app)) return end as T;
    jobs.forget(job);
  }
}

/** Builds the app for this phone and installs it, going round again after what it can fix alone. */
async function putOnPhone(g: Guide, phone: here.Phone, again = false) {
  const name = agentName();
  const it = () => `${phone.udid}|${appNow()}`;
  // Again: built anew, unless a coding agent's last command just got that far.
  if (again ? jobs.justNoted("renewing", it()) : jobs.noted("installed", it())) return;
  let opened = false;
  let renamed = false;
  for (;;) {
    const app = it();
    let log: string;
    try {
      log = await onThisApp("build", app, here.halfwild("build-phone", phone.udid), () => finish(g, "build", "build", [bold(`Building ${name} for ${phone.name}.`), "", "A few minutes the first time. Keep it plugged in."], (l) => [l], undefined, false));
    } catch (err) {
      if (!(err instanceof Stopped)) throw err;
      log = jobs.output("build");
      const what = buildProblem(log);
      jobs.forget("build");
      if (what === "push" && brand("BRAND_PUSH") !== "NO") { setBrand({ BRAND_PUSH: "NO" }); g.front.tell("A free Apple Account can't send notifications, so I'm building it without them."); continue; }
      if (what === "taken" && !renamed) { renamed = true; if (again) jobs.note("another", "yes"); setBrand({ BRAND_BUNDLE_PREFIX: prefix(Math.random().toString(36).replace(/[^a-z]/g, "").slice(0, 5).padEnd(5, "x")) }); continue; }
      if (what === "account" && !opened) {
        opened = true;
        await here.open(join(jobs.root, "app/Agent.xcodeproj"));
        await g.front.ask({
          at: "sign", text: [warn("Apple wants Xcode itself to sign the app the first time."), "", "I've opened the app in Xcode.", `  1  At the top of its window, pick ${phone.name}.`, "  2  Press Command-R, and wait until it says the build succeeded."],
          prompt: "Press Return after that:", person: { say: "Then run it again.", wait: 120 },
        });
        continue;
      }
      if (what === "apps") throw new Stopped("apps", [warn("A free Apple Account can have three apps of its own on a phone at once, and this one is over."), `Delete another one you built yourself from ${phone.name}, then run ${ANYWHERE} again.`]);
      if (what === "developer") throw new Stopped("developer-mode", [warn(`Developer Mode is off on ${phone.name}.`), "On the iPhone: Settings, Privacy & Security, Developer Mode.", `Then run ${ANYWHERE} again.`]);
      throw buildFailed(log, "phone-build");
    }
    const state = await onThisApp("install", app, here.halfwild("install-phone", phone.udid), () => g.front.wait({ at: "install", for: "mac", text: [`Putting ${name} on ${phone.name}.`], look: async () => { const s = jobs.look("install"); return s.state === "running" ? undefined : s; } }));
    jobs.forget("install");
    if (state.state === "done") { jobs.forget("build"); jobs.note("installed", app); if (again) jobs.note("renewing", app); else g.front.tell(good(`${name} is on ${phone.name}.`)); return; }
    if (buildProblem(state.log) === "apps") throw new Stopped("apps", [warn("A free Apple Account can have three apps of its own on a phone at once, and this one is over."), `Delete another one you built yourself from ${phone.name}, then run ${ANYWHERE} again.`]);
    await g.front.ask({ at: "install", text: [warn("The install didn't finish."), "", `Unlock ${phone.name}, and keep it plugged in.`], prompt: "Press Return to try again:", person: { say: "Then run it again.", wait: 30 } });
  }
}

/** Whether it goes on after this window closes. Answers false when it only runs with the window. */
export async function keep(g: Guide): Promise<boolean> {
  if (await server.inBackground()) return true;
  const name = agentName();
  const ask = async (wrong: string[] = []) => (await g.front.ask({
    at: "keep-running", flag: "keep-running", choices: ["yes", "no"], ...(jobs.noted("keep-running", "no") ? { before: "no" } : {}),
    text: [...wrong, bold(`Keep ${name} running all the time?`), "", `It starts when you log in, and ${ANYWHERE} server --stop ends it. If you say no, it stops when ${g.front.keyboard ? "this window closes" : "the Mac restarts"}.`, quiet("macOS may say that a background item was added. That's this.")],
    prompt: "Press Return for yes, or type n:",
  })).toLowerCase();
  let answer = await ask();
  // Yes adds a login item, so nothing else counts as one.
  while (!["", "y", "yes", "n", "no"].includes(answer)) answer = await ask([warn("Press Return, or type n."), ""]);
  // Kept until the phone is connected: a coding agent that stops there comes this way again.
  if (answer.startsWith("n")) { if (!g.front.keyboard) jobs.note("keep-running", "no"); return false; }
  if (await server.keepRunning()) return true;
  g.front.tell(warn(`macOS didn't start it in the background, so it runs ${g.front.keyboard ? "with this window for now" : "until the Mac restarts"}.`));
  if (!(await server.ensure())) throw noServer();
  return false;
}

/** The day a build signed with this profile stops opening, read from the app that was built. */
export function runsOut(): Date | undefined {
  try {
    const profile = join(process.env.HALFWILD_DERIVED_DATA ?? join(jobs.root, "app/build/DerivedData"), "Build/Products/Debug-iphoneos/Agent.app/embedded.mobileprovision");
    if (!existsSync(profile)) return undefined;
    const plist = execFileSync("security", ["cms", "-D", "-i", profile], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
    const date = plist.match(/<key>ExpirationDate<\/key>\s*<date>([^<]+)<\/date>/)?.[1];
    return date ? new Date(date) : undefined;
  } catch { return undefined; }
}
export const isFreeBuild = () => brand("BRAND_PUSH") === "NO";
export const day = (date: Date) => date.toLocaleDateString("en-US", { weekday: "long", month: "long", day: "numeric" });

/** Opens the app, with a pairing link in it when there's one. A free account's app waits for a Trust on the phone first. */
async function openApp(g: Guide, phone: here.Phone, link?: string): Promise<boolean> {
  const bundle = `${brand("BRAND_BUNDLE_PREFIX")}.agent`;
  const launch = () => here.run("xcrun", ["devicectl", "device", "process", "launch", "--terminate-existing", "--device", phone.udid, ...(link ? ["--payload-url", link] : []), bundle], { timeout: 25_000 });
  const reads = ({ code, out, err }: here.Ran) => (code === 0 ? "open" : /explicitly trusted|untrusted|invalid code signature|profile/i.test(out + err) ? "trust" : /locked/i.test(out + err) ? "locked" : "other");
  let state = reads(await launch());
  // The link never got there, so a coding agent's next command opens the app itself, and doesn't wait for the link.
  if (link && (state === "trust" || state === "locked")) jobs.note("unopened", "yes");
  if (state === "trust") {
    state = await g.front.wait({
      at: "trust-app", for: "person", every: 4000,
      text: [
        bold("Your iPhone wants a yes from you before it opens an app you made."), "", "On the iPhone:", "  1  Settings, General, then VPN & Device Management.", "  2  Tap your Apple Account under Developer App, then Trust.", "",
        `I'll wait, and open ${agentName()} myself.`,
      ],
      look: async () => { const now = reads(await launch()); return now === "trust" ? undefined : now; },
    });
  }
  if (state === "locked") {
    state = await g.front.wait({ at: "unlock", for: "person", every: 3000, text: [bold(`Unlock ${phone.name}.`)], look: async () => { const now = reads(await launch()); return now === "locked" ? undefined : now; } });
  }
  // Another iPhone's app opened again, with no link, leaves the one that waits as it is.
  if (link) jobs.forgetNote("unopened");
  return state === "open";
}

/** The page with a code for the phone's camera, for when the app couldn't be opened from here. */
async function scan(g: Guide): Promise<string[]> {
  const link = await server.pairingLink();
  const how = POINT(agentName());
  const code = squares(link);
  // The words under it, a blank row and a line that says how it is going fit too. That is all of a 24 row window.
  if (g.front.keyboard && (g.front.fits?.(code.length + 3, code[0].length) ?? true)) return [...code.map(paper), how];
  // Nobody at this window, or it's too small: the picture opens on the Mac, and nothing prints the link.
  await QRCode.toFile(file("pair-qr.png"), link, { width: 600, margin: 2 });
  await here.open(file("pair-qr.png"));
  return ["A code is on your Mac's screen now.", how];
}

/** A QR code in half blocks, two squares to a letter's space. */
function squares(text: string): string[] {
  const { size, data } = QRCode.create(text, { errorCorrectionLevel: "L" }).modules;
  const dark = (x: number, y: number) => x >= 0 && y >= 0 && x < size && y < size && Boolean(data[y * size + x]);
  const out: string[] = [];
  for (let y = -2; y < size + 2; y += 2) {
    let row = "";
    for (let x = -2; x < size + 2; x++) row += dark(x, y) ? (dark(x, y + 1) ? "█" : "▀") : dark(x, y + 1) ? "▄" : " ";
    out.push(row);
  }
  return out;
}

const POINT = (name: string) => `Point your iPhone's camera at the code, then tap the banner to open ${name}.`;
const SIMULATOR = (name: string) => [bold(`${name} is open on the pretend iPhone.`), "", `If it asks to open the link in ${name}, click Open.`];

// The iPhones the guide connected are in a note, a line each: the iPhone's own number, or "simulator" for the pretend one, and the server's for it. The newest is last.
const connected = () => jobs.noteText("connected").split("\n").filter(Boolean);
/** Adds one. The server gives every pairing a number of its own, so one that's there already stays as it is. */
function addConnected(udid: string, id: string) {
  if (udid && id && !connected().some((l) => l.endsWith(` ${id}`))) jobs.note("connected", [...connected(), `${udid} ${id}`].join("\n"));
}
/** The iPhone the app went on last. Not the pretend one. */
const lastOn = () => jobs.noteText("installed").split("|")[0].replace(/^simulator$/, "");

/** Notes that the iPhone the app went on last is connected, or the pretend one, as the phone the server calls `id`. */
function noteConnected(id: string, pretend = false) {
  addConnected(pretend ? "simulator" : lastOn(), id);
  if (!pretend) jobs.note("iphone", id);
  jobs.forgetNote("another");
  jobs.forgetNote("pairing");
  jobs.forgetNote("keep-running");
}

/**
 * Notes an iPhone that connected between two of a coding agent's commands, when nobody was looking, and answers whether
 * one did. `early`: one that's still on its first hello counts too, as the pretend one always does. A link from long ago
 * says nothing about who's connected since.
 */
export async function catchUp(early = false): Promise<boolean> {
  const pretend = jobs.justNoted("pairing", "simulator");
  const now = pretend || jobs.justNoted("pairing", "iphone") ? await server.progress().catch(() => undefined) : undefined;
  if (!now?.phone || !(now.stage === "ready" || early || pretend)) return false;
  noteConnected(now.phone.id, pretend);
  return true;
}

/** These are the pretend iPhone, and no other. */
export const onlyPretend = (phones: { id: string }[]) => phones.every((p) => connected().includes(`simulator ${p.id}`));

/**
 * Whether the app on this iPhone has a connection. A phone the guide didn't connect, as with ./halfwild pair, may be this
 * one, so then it counts as connected: an app that is takes no other link, and nobody could go on from there.
 */
async function isConnected(phone: here.Phone): Promise<boolean> {
  // From before the note was kept: the iPhone the app went on last.
  if (!jobs.hasNote("connected")) addConnected(lastOn(), jobs.noteText("iphone"));
  const known = connected();
  const its = known.findLast((l) => l.startsWith(`${phone.udid} `));
  return (await server.phoneList()).some((p) => its === `${phone.udid} ${p.id}` || !known.some((l) => l.endsWith(` ${p.id}`)));
}

/** A phone that's partway through connecting, for whoever comes back to it. */
async function onItsWay(g: Guide): Promise<boolean> {
  const now = await server.progress().catch(() => undefined);
  if (!now || now.stage === "idle" || now.stage === "ready") return false;
  // The pretend one, not done yet when a real one is set up.
  if (isOnRoad() && (now.phone ? onlyPretend([now.phone]) : jobs.justNoted("pairing", "simulator"))) return false;
  // The app changed before the phone opened it, so it's built and put on first. Or the phone wouldn't open it yet, so that's
  // tried again. One the guide never put there is left as it is.
  if (now.stage === "waiting" && jobs.hasNote("installed") && (jobs.hasNote("unopened") || !jobs.noteEnds("installed", `|${appNow()}`))) return false;
  const name = agentName();
  if (!isOnRoad()) await showSimulator(g);
  if (!isOnRoad()) await follow(g, SIMULATOR(name), "simulator");
  // A code this window never showed is made again. A picture that's open on the Mac still works.
  else if (now.stage === "waiting" && (g.front.keyboard || existsSync(file("pair-qr.png")))) await follow(g, g.front.keyboard ? [] : ["A code is on your Mac's screen.", POINT(name)], "code");
  else await follow(g, [bold(`Connecting ${name}.`)], "opened");
  return true;
}

const SAYS: Partial<Record<server.Progress["stage"], (name: string) => string>> = {
  trusted: () => "Your phone found this Mac.",
  waking: (name) => `${name} is waking up.`,
  answering: (name) => `${name} is answering.`,
};

/** Follows the phone's first minute until the agent has said hello there. */
export async function follow(g: Guide, began: string[], how: "opened" | "code" | "simulator"): Promise<server.Progress> {
  const name = agentName();
  let intro = began.length ? began : await scan(g);
  for (;;) {
    let line = "";
    const since = Date.now();
    const end = await g.front.wait<server.Progress | "code">({
      at: "connect", for: how === "opened" ? "mac" : "person", every: 500, text: intro, line: () => line, again: 10,
      look: async () => {
        const now = await server.progress().catch(() => undefined);
        if (!now) return undefined;
        if (now.stage === "ready" || now.stage === "problem") return now;
        if (now.stage === "left") line = `Open ${name} on your iPhone again, and it goes on.`;
        else if (SAYS[now.stage]) line = good(SAYS[now.stage]!(name));
        // The code ran out, or the phone never opened the link.
        if (now.stage === "idle" || (now.stage === "waiting" && how === "opened" && Date.now() - since > 25_000)) return "code";
        return undefined;
      },
    });
    if (end === "code") {
      if (how === "simulator") await openOnSimulator(await server.pairingLink());
      else { how = "code"; intro = await scan(g); }
      continue;
    }
    rmSync(file("pair-qr.png"), { force: true });
    if (end.stage === "ready") {
      // Which phone is the person's own, so the guide knows it's connected.
      if (end.phone) noteConnected(end.phone.id, how === "simulator");
      return end;
    }
    await mend(g, end.problem ?? { code: "unknown", message: "That one didn't go through. Try again." });
    // The phone is paired either way. Its next try, from its own button, moves this on.
    const was = JSON.stringify(end);
    await g.front.wait({
      at: "connect", for: "person", every: 500, text: [bold(`Now tap Try again on your iPhone.`)],
      look: async () => { const now = await server.progress().catch(() => undefined); return now && JSON.stringify(now) !== was ? true : undefined; },
    });
    intro = [`${name} is trying again.`];
  }
}

/** The app on the person's iPhone, connected. Answers "simulator" when they'd rather use the pretend one. `picked`: which iPhone, when that's been asked. */
export async function phone(g: Guide, picked?: here.Phone): Promise<{ kept: boolean } | "simulator"> {
  if (await onItsWay(g)) return { kept: await server.inBackground() };
  const it = picked ?? (await iphone(g));
  if (!it) return "simulator";
  await sign(g);
  await putOnPhone(g, it);
  // Whoever was asked which iPhone has the agent running already.
  const kept = picked ? false : await keep(g);
  const link = await server.pairingLink();
  jobs.note("pairing", "iphone");
  const open = await openApp(g, it, link);
  await follow(g, open ? [bold(`Opening ${agentName()} on ${it.name} and connecting it.`), "", "Leave your iPhone unlocked."] : [], open ? "opened" : "code");
  return { kept };
}

/**
 * The app built and put on again, for an iPhone that's connected already. Nothing is paired twice,
 * unless another Apple account signs it now (a paid one after a free one): to the iPhone that's a new
 * app, with no connection of its own. So is the app on an iPhone that hasn't had it yet. Answers what to say at the end.
 */
export async function renew(g: Guide): Promise<string[]> {
  const it = (await iphone(g, false))!;
  await catchUp();
  const isNew = !(await isConnected(it));
  await sign(g, true);
  await putOnPhone(g, it, true);
  if (isNew || jobs.noted("another", "yes")) {
    await phone(g, it);
    jobs.forgetNote("renewing");
    return [bold(good(`${agentName()} is on ${it.name} and connected.`))];
  }
  const open = await openApp(g, it);
  jobs.forgetNote("renewing");
  const name = agentName();
  const ends = isFreeBuild() ? runsOut() : undefined;
  return [bold(good(ends ? `${name} is renewed until ${day(ends)}.` : `${name} is up to date on ${it.name}.`)), "It's still connected.", ...(open ? [] : [`Unlock ${it.name} and tap ${name} to open it.`])];
}

/** Opens this link on the simulator. It goes in through stdin, so no command line on this Mac has the code in it. */
function openOnSimulator(link: string) {
  const [command, ...args] = here.halfwild("open-sim");
  return here.run(command, args, { input: `${link}\n`, timeout: 180_000 });
}

/** The pretend iPhone's window, on the Mac's screen, and where that is. */
async function showSimulator(g: Guide) {
  const [command, ...args] = here.halfwild("show-sim");
  const app = (await here.run(command, args)).out.trim();
  g.front.tell(app ? `The pretend iPhone is in ${app}, an app that came with Xcode.` : warn("The pretend iPhone's window didn't open. It's in Xcode's menu: Xcode, Open Developer Tool, Device Hub."));
}

/** The app on a pretend iPhone, connected the same way. */
export async function simulator(g: Guide): Promise<{ kept: boolean }> {
  if (await onItsWay(g)) return { kept: await server.inBackground() };
  const name = agentName();
  const app = `simulator|${appNow()}`;
  await onThisApp("sim-build", app, here.halfwild("build-sim"), () => finish(g, "sim-build", "build", [bold(`Building ${name} for the pretend iPhone.`), "", "A few minutes the first time."], (log) => buildFailed(log, "sim-build").text.slice(0, -1), undefined, false));
  const kept = await keep(g);
  const refused = (words: string) => [warn("The pretend iPhone didn't take the app."), quiet(words.trim().split("\n").slice(-2).join(" ").slice(0, 300)), "To start it afresh: xcrun simctl shutdown booted", `Then run ${ANYWHERE} again.`];
  await onThisApp("sim-install", app, here.halfwild("install-sim"), () => finish(g, "sim-install", "simulator", [`Opening ${name} on the pretend iPhone.`], refused, undefined, false));
  jobs.note("installed", app);
  await showSimulator(g);
  const link = await server.pairingLink();
  jobs.note("pairing", "simulator");
  const { code, out, err } = await openOnSimulator(link);
  if (code !== 0) throw new Stopped("simulator", refused(err || out));
  jobs.forget("sim-build");
  jobs.forget("sim-install");
  await follow(g, SIMULATOR(name), "simulator");
  return { kept };
}
