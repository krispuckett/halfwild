// What's true on this Mac right now: its tools, Xcode, Tailscale and a plugged-in iPhone. Each is
// asked fresh, by running the program that knows, so the guide never has to remember.

import { execFile } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir, userInfo } from "node:os";
import { join } from "node:path";
import { letGo, tempFolder } from "../temp.ts";
import { root } from "./jobs.ts";

export type Ran = { code: number; out: string; err: string };

/** Runs a program and waits for it. One that isn't there answers 127. */
export function run(command: string, args: string[], options: { timeout?: number; input?: string; env?: NodeJS.ProcessEnv } = {}): Promise<Ran> {
  return new Promise((resolve) => {
    const child = execFile(command, args, { timeout: options.timeout ?? 20_000, maxBuffer: 16 * 1024 * 1024, env: options.env ?? process.env, encoding: "utf8" }, (err: any, out, errOut) => {
      resolve({ code: err ? (typeof err.code === "number" ? err.code : err.code === "ENOENT" ? 127 : 1) : 0, out: out ?? "", err: errOut ?? "" });
    });
    child.stdin?.on("error", () => {});
    child.stdin?.end(options.input ?? "");
  });
}

/** Runs a function in the halfwild script, where building and the simulator are. */
export const halfwild = (...args: string[]) => [join(root, "halfwild"), "_do", ...args];

export const applications = () => process.env.HALFWILD_APPLICATIONS || "/Applications";
/** Opens a page, an app or a file on this Mac's screen. */
export const open = (...args: string[]) => run("open", args);

// MARK: The Mac

export async function macOS(): Promise<string> { return (await run("sw_vers", ["-productVersion"])).out.trim(); }

/** Free space where Halfwild is, in GB. */
export async function freeSpace(): Promise<number> {
  const row = (await run("df", ["-k", root])).out.trim().split("\n").at(-1) ?? "";
  return Math.floor(Number(row.trim().split(/\s+/)[3] ?? NaN) / 1_000_000);
}

/** True when `have` is `want` or newer: "26.10" is newer than "26.6". */
export function atLeast(have: string, want: string): boolean {
  const [a, b] = [have, want].map((v) => v.split(".").map(Number));
  for (let i = 0; i < b.length; i++) if ((a[i] ?? 0) !== b[i]) return (a[i] ?? 0) > b[i];
  return true;
}

/** The person's first name, from the Mac's account. */
export async function firstName(): Promise<string> {
  const full = (await run("id", ["-F"])).out.trim() || userInfo().username;
  return full.split(/\s+/)[0].replace(/^\p{L}/u, (c) => c.toUpperCase());
}

/** True when this Mac runs on a battery some of the time: its sleep setting is in another place. */
export async function isLaptop(): Promise<boolean> { return /InternalBattery/.test((await run("pmset", ["-g", "batt"])).out); }

/** The full path to a program, looked for where installers put them as well as on the PATH. */
export function find(name: string): string | undefined {
  const places = [...(process.env.PATH ?? "").split(":"), join(homedir(), ".local/bin"), ...(process.env.HALFWILD_APPLICATIONS ? [] : ["/opt/homebrew/bin", "/usr/local/bin"])];
  return places.filter(Boolean).map((p) => join(p, name)).find((p) => existsSync(p));
}

/** "0.179.0" from whatever a program says to --version. */
export async function version(command: string): Promise<string> {
  return (await run(command, ["--version"])).out.match(/\d+\.\d+(\.\d+)?/)?.[0] ?? "";
}

// MARK: Xcode

/** Where Xcode is. The Mac may point at Apple's small tools instead, so it's looked for by name too. */
export async function findXcode(): Promise<string | undefined> {
  const given = process.env.DEVELOPER_DIR;
  if (given?.endsWith(".app/Contents/Developer") && existsSync(given)) return given;
  const chosen = (await run("xcode-select", ["-p"])).out.trim();
  if (chosen.endsWith(".app/Contents/Developer") && existsSync(chosen)) return chosen;
  try {
    // The App Store's own name first, then the newest of any others.
    const apps = readdirSync(applications()).filter((n) => /^Xcode.*\.app$/.test(n) && existsSync(join(applications(), n, "Contents/Developer")));
    const app = apps.includes("Xcode.app") ? "Xcode.app" : apps.sort().at(-1);
    if (!app) return undefined;
    // Every tool this run starts uses it, with no password and nothing changed on the Mac.
    return (process.env.DEVELOPER_DIR = join(applications(), app, "Contents/Developer"));
  } catch { return undefined; }
}

/** The App Store is getting Xcode now. It keeps an unfinished app under this name. */
export const xcodeIsComing = () => existsSync(join(applications(), "Xcode.appdownload"));

export async function xcodeVersion(): Promise<{ version?: string; license: boolean }> {
  const { out, err } = await run("xcodebuild", ["-version"]);
  return { version: out.match(/^Xcode ([\d.]+)/m)?.[1], license: !/license/i.test(out + err) };
}
export const xcodeIsSetUp = async () => (await run("xcodebuild", ["-checkFirstLaunchStatus"])).code === 0;
export const hasIOS = async (major: number) =>
  (await run("xcrun", ["simctl", "list", "runtimes"], { timeout: 60_000 })).out.split("\n").some((l) => Number(l.match(/^iOS (\d+)/)?.[1]) >= major && !/unavailable/.test(l));
export const hasMetal = async () => /Status: installed/.test((await run("xcodebuild", ["-showComponent", "MetalToolchain"], { timeout: 60_000 })).out);

export type Team = { id: string; name: string; free: boolean };

/** The teams of the Apple Accounts signed in to Xcode, from Xcode's own settings. */
export async function teams(): Promise<Team[]> {
  const plist = join(homedir(), "Library/Preferences/com.apple.dt.Xcode.plist");
  const { code, out } = await run("plutil", ["-extract", "IDEProvisioningTeamByIdentifier", "json", "-o", "-", plist]);
  if (code !== 0) return [];
  try {
    const all = (Object.values(JSON.parse(out)) as any[]).flat().filter((t) => typeof t?.teamID === "string");
    return all.map((t) => ({ id: t.teamID, name: String(t.teamName ?? t.teamID), free: t.isFreeProvisioningTeam === true || t.isFreeProvisioningTeam === 1 }))
      .filter((t, i, list) => list.findIndex((o) => o.id === t.id) === i);
  } catch { return []; }
}

// MARK: iPhone

export type Phone = { udid: string; name: string; system: string; developer: boolean; paired: boolean; wired: boolean };

/** A device as devicectl writes it: its new "properties", or the older groups Apple is retiring. */
export function phoneFrom(d: any): Phone | undefined {
  const p = d?.properties ?? {};
  const [hardware, software, state, connection] = [
    { ...d?.hardwareProperties, ...p.hardware }, p.software ?? {}, p.state ?? {}, { ...d?.connectionProperties, ...p.connection },
  ];
  if (hardware.deviceType !== "iPhone" || hardware.reality !== "physical") return undefined;
  if ((d?.connectionProperties?.tunnelState ?? connection.state) === "unavailable") return undefined;
  const mode = state.developerModeStatus ?? d?.deviceProperties?.developerModeStatus;
  return {
    udid: hardware.udid, name: state.name ?? d?.deviceProperties?.name ?? "iPhone",
    system: software.osVersionNumber?.stringValue ?? d?.deviceProperties?.osVersionNumber ?? "",
    developer: mode === "enabled" || Boolean(mode && typeof mode === "object" && "enabled" in mode),
    paired: connection.pairingState === "paired", wired: connection.transportType === "wired",
  };
}

/** The iPhones this Mac can reach. */
export async function phones(): Promise<Phone[]> {
  const folder = tempFolder("agent-devices");
  try {
    await run("xcrun", ["devicectl", "list", "devices", "--json-output", join(folder, "list.json")], { timeout: 30_000 });
    const all = JSON.parse(readFileSync(join(folder, "list.json"), "utf8")).result.devices as any[];
    const wanted = process.env.HALFWILD_PHONE;
    return all.flatMap((d) => phoneFrom(d) ?? []).filter((p) => !wanted || p.name === wanted || p.udid === wanted);
  } catch { return []; } finally { letGo(folder); }
}

// MARK: Tailscale

export const TAILSCALE = { store: "macappstore://apps.apple.com/app/id1475387142", login: "https://login.tailscale.com" };

/** Tailscale's command: on the PATH, or inside its app. */
export function tailscale(): string | undefined {
  const inside = join(applications(), "Tailscale.app/Contents/MacOS/Tailscale");
  return (process.env.PATH ?? "").split(":").map((p) => join(p, "tailscale")).find((p) => existsSync(p)) ?? (existsSync(inside) ? inside : undefined);
}

export type Road = { on: boolean; address: string; secure: boolean; phone?: string };

/** Whether this Mac is on its tailnet, its address there, and the person's iPhone if it has joined. */
export async function road(command: string): Promise<Road> {
  try {
    const s = JSON.parse((await run(command, ["status", "--json"])).out);
    const mine = s.Self?.UserID;
    const peers = Object.values<any>(s.Peer ?? {}).filter((p) => p.OS === "iOS" && (mine === undefined || p.UserID === undefined || p.UserID === mine));
    return {
      on: s.BackendState === "Running", address: String(s.Self?.DNSName ?? "").replace(/\.$/, ""),
      secure: Boolean(s.CertDomains?.length), phone: (peers.find((p) => p.Online) ?? peers[0])?.HostName,
    };
  } catch { return { on: false, address: "", secure: false }; }
}

/**
 * The HTTPS port on the tailnet that leads to our server, or the first one nothing else uses.
 * Someone may already share another thing there, and that stays theirs.
 */
export async function doorway(command: string, address: string, port: number): Promise<{ https: number; ours: boolean; open: boolean } | undefined> {
  let served: any = {};
  try { served = JSON.parse((await run(command, ["serve", "status", "--json"])).out || "{}") ?? {}; } catch { /* nothing served */ }
  const at = (https: number) => served.Web?.[`${address}:${https}`]?.Handlers?.["/"]?.Proxy as string | undefined;
  const ours = (https: number) => new RegExp(`^(https?://)?(127\\.0\\.0\\.1|localhost):${port}/?$`).test(at(https) ?? "");
  const taken = (https: number) => Boolean(served.TCP?.[https]);
  const found = [443, 8443, 10000].find(ours) ?? [443, 8443, 10000].find((p) => !taken(p));
  // "open" is Funnel: the whole internet could knock.
  return found === undefined ? undefined : { https: found, ours: ours(found), open: Boolean(served.AllowFunnel?.[`${address}:${found}`]) };
}
