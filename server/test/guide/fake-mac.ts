// A pretend Mac for the guide's tests: a throwaway home folder and copy of the repo, with every
// program the guide runs replaced by stub.sh, the internet by net.mjs and the iPhone by phone.mjs.
import { spawn, spawnSync, type ChildProcess } from "node:child_process";
import { chmodSync, copyFileSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { letGo } from "../../temp.ts";
import { serverDir, somePorts, temp } from "../helpers.ts";

const PROGRAMS = ["sw_vers", "df", "id", "pmset", "defaults", "afplay", "caffeinate", "xcode-select", "xcodegen", "plutil", "security", "npm", "open", "xcodebuild", "xcrun", "launchctl"];

/** The iPhone as devicectl lists it. MODE is Developer Mode, which stub.sh fills in. */
export const iphone = (name = "Sam's iPhone", system = "27.2", udid = "00008150-0001") => JSON.stringify({ result: { devices: [{
  hardwareProperties: { deviceType: "iPhone", reality: "physical", udid }, deviceProperties: { name, osVersionNumber: system, developerModeStatus: "MODE" },
  connectionProperties: { tunnelState: "connected", pairingState: "paired", transportType: "wired" },
}] } });
export const team = (free: boolean) => JSON.stringify({ "sam@example.com": [{ teamID: "TEAM123456", teamName: free ? "Sam Rivers (Personal Team)" : "Sam Rivers", isFreeProvisioningTeam: free }] });

export type Mac = {
  root: string; home: string; kit: string;
  /** The first of the ports that are its own. */
  port: number;
  /** What this Mac is like: a file's words, or "" for plain yes. Null takes it away. */
  set: (state: Record<string, string | null>) => void;
  has: (state: string) => boolean;
  calls: () => string[];
  read: (path: string) => string;
  /** Puts one more program on this Mac: codex, agy or tailscale. */
  add: (program: string) => void;
  /** A folder in the home folder, with these files in it. Answers its full path. */
  folder: (name: string, files?: Record<string, string>) => string;
  env: (extra?: Record<string, string>) => NodeJS.ProcessEnv;
  end: () => void;
};

/** A Mac nobody has built an app on. `ready` is one with Xcode, its parts and an Apple Account, and `called` is the folder Halfwild is in. */
export async function fakeMac({ ready = false, called = "halfwild" } = {}): Promise<Mac> {
  const ports = await somePorts();
  const root = realpathSync(temp("halfwild mac"));
  const [home, bin, state, apps] = ["home", "bin", "state", "apps"].map((n) => join(root, n));
  const kit = join(home, called);
  for (const dir of [home, bin, state, apps, join(root, "tmp"), join(root, "servers")]) mkdirSync(dir);
  for (const file of ["stub.sh", "phone.mjs", "net.mjs", "codex.mjs"]) copyFileSync(join(import.meta.dirname, file), join(root, file));
  copyFileSync(join(serverDir, "test/fixtures/agents/codex/append.jsonl"), join(root, "codex.jsonl"));
  chmodSync(join(root, "stub.sh"), 0o755);
  for (const name of PROGRAMS) symlinkSync(join(root, "stub.sh"), join(bin, name));
  symlinkSync(process.execPath, join(bin, "node"));

  mkdirSync(join(kit, "app"), { recursive: true });
  symlinkSync(kit, join(root, "kit")); // where the stand-ins look for it
  copyFileSync(join(serverDir, "..", "halfwild"), join(kit, "halfwild"));
  writeFileSync(join(kit, "app/Brand.xcconfig"), "BRAND_NAME = Halfwild\nBRAND_BUNDLE_PREFIX = com.example\nBRAND_TEAM =\nBRAND_URL_SCHEME = halfwild\nBRAND_PUSH = YES\n");
  const own = new Set(["node_modules", "test", "config.json", ".env", "persona.md", "tls", "logs", "workspace", "pair-qr.png"]);
  cpSync(serverDir, join(kit, "server"), { recursive: true, filter: (path) => !own.has(basename(path)) && !/data\.db|\.p8$/.test(path) });
  symlinkSync(join(serverDir, "node_modules"), join(kit, "server/node_modules"));
  for (const lock of ["package-lock.json", "agents/claude/package-lock.json"]) utimesSync(join(kit, "server", lock), 0, 0);

  const set: Mac["set"] = (all) => { for (const [name, words] of Object.entries(all)) words === null ? rmSync(join(state, name), { force: true }) : writeFileSync(join(state, name), words); };
  set({ macos: "27.2\n", free: "200\n", "xcode-version": "27.3\n", account: team(true), "iphone-comes": iphone(), expires: "2030-01-07T12:00:00Z" });
  if (ready) {
    for (const part of ["Developer", "Applications/DeviceHub.app"]) mkdirSync(join(apps, "Xcode.app/Contents", part), { recursive: true });
    set({ license: "", ios: "", metal: "", teams: team(false), "ts-on": "", "ts-phone": "", "ts-approved": "", iphone: iphone(), developer: "", "xcode-chosen": "" });
    symlinkSync(join(root, "stub.sh"), join(bin, "tailscale"));
  }
  return {
    root, home, kit, set, port: ports.first,
    has: (name) => existsSync(join(state, name)),
    calls: () => (existsSync(join(root, "calls")) ? readFileSync(join(root, "calls"), "utf8").trim().split("\n") : []),
    read: (path) => (existsSync(join(kit, path)) ? readFileSync(join(kit, path), "utf8") : ""),
    add: (program) => symlinkSync(join(root, "stub.sh"), join(bin, program)),
    folder: (name, files = {}) => {
      mkdirSync(join(home, name), { recursive: true });
      for (const [path, words] of Object.entries(files)) { mkdirSync(dirname(join(home, name, path)), { recursive: true }); writeFileSync(join(home, name, path), words); }
      return join(home, name);
    },
    env: (extra = {}) => ({
      HOME: home, USER: "sam", TMPDIR: join(root, "tmp"), PATH: `${bin}:/usr/bin:/bin:/usr/sbin:/sbin`, LANG: "en_US.UTF-8", FAKE_MAC: root, HALFWILD_APPLICATIONS: apps,
      NODE_OPTIONS: `--import ${JSON.stringify(join(root, "net.mjs"))} --no-warnings`, HALFWILD_PACE: "40", HALFWILD_FIRST_PORT: String(ports.first), HALFWILD_ALL_AGENTS: "1", ...extra,
    }),
    end: () => {
      for (const pid of servers(root)) { try { process.kill(pid); } catch { /* gone */ } }
      void ports.free();
      letGo(root);
    },
  };
}

/**
 * The servers this Mac left running. Each wrote its number down as it started (net.mjs, and stub.sh
 * for macOS). A number may be another program's by now, so one counts only with this Mac in its environment.
 */
function servers(root: string): number[] {
  const pids = readdirSync(join(root, "servers"));
  if (existsSync(join(root, "state/launchd"))) pids.push(readFileSync(join(root, "state/launchd"), "utf8").trim());
  return pids.filter((pid) => spawnSync("/bin/ps", ["eww", "-o", "command=", "-p", pid], { encoding: "utf8" }).stdout.includes(`FAKE_MAC=${root} `)).map(Number);
}

export type Ended = { code: number | null; out: string };

/**
 * Runs ./halfwild with a person at the keyboard, who waits for each prompt before typing: [what's on
 * screen, what they type], in order. A prompt that doesn't come is passed over. `until` ends it with that signal once those words show, and `shows` hands over its Control-C.
 */
export function person(mac: Mac, args: string[], says: [RegExp, string][], options: { env?: Record<string, string>; until?: [RegExp, NodeJS.Signals]; shows?: [RegExp, (stop: () => void) => void] } = {}): Promise<Ended> {
  const child = spawn(join(mac.kit, "halfwild"), args, { env: mac.env({ HALFWILD_KEYBOARD: "1", HALFWILD_PLAIN: "1", ...options.env }), stdio: ["pipe", "pipe", "pipe"], cwd: mac.home, detached: true });
  let out = "";
  let from = 0;
  const left = [...says];
  const heard = () => {
    if (options.shows?.[0].test(out)) { const [, then] = options.shows; options.shows = undefined; then(() => process.kill(-child.pid!, "SIGINT")); }
    const fresh = out.slice(from);
    if (options.until?.[0].test(out)) { const [, signal] = options.until; options.until = undefined; setTimeout(() => process.kill(-child.pid!, signal), 150); return; }
    const at = left.findIndex(([when]) => when.test(fresh));
    if (at < 0) return;
    const [when, words] = left.splice(0, at + 1).at(-1)!;
    const hit = fresh.match(when)!;
    from += hit.index! + hit[0].length;
    child.stdin!.write(words + "\n");
  };
  for (const stream of [child.stdout!, child.stderr!]) stream.setEncoding("utf8").on("data", (c: string) => { out += c; heard(); });
  return over(child, () => out, () => (left.length ? `\nStill waiting to say: ${left.map(([when]) => when).join(", ")}` : ""));
}

/** Runs ./halfwild the way a coding agent does: nobody at the keyboard, and only its output to go on. */
export async function coder(mac: Mac, args: string[], env: Record<string, string> = {}): Promise<Ended & { need: any }> {
  const child = spawn(join(mac.kit, "halfwild"), args, { env: mac.env(env), stdio: ["ignore", "pipe", "pipe"], cwd: mac.home });
  let out = "";
  child.stdout!.setEncoding("utf8").on("data", (c: string) => (out += c));
  child.stderr!.setEncoding("utf8").on("data", (c: string) => (out += c));
  const ended = await over(child, () => out, () => "");
  let need: any;
  try { need = JSON.parse(ended.out.trim().split("\n").at(-1)!); } catch { /* the test says so */ }
  return { ...ended, need };
}

function over(child: ChildProcess, out: () => string, more: () => string): Promise<Ended> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { try { process.kill(-child.pid!, "SIGKILL"); } catch { child.kill("SIGKILL"); } reject(new Error(`It never ended.${more()}\n${out()}`)); }, 60_000);
    child.on("exit", (code) => { clearTimeout(timer); setTimeout(() => resolve({ code, out: out() }), 50); });
  });
}
