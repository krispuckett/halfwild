// Which folders an agent may run in, and what it never reads there. The same for every agent.

import { existsSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import { home, serverDir } from "../config.ts";
import type { Check } from "./agent.ts";

/** Files no agent opens in a folder, as globs: keys and passwords. Its own rules can't open them. */
export const NEVER_READ = ["**/.env*", "**/*.pem", "**/*.p8"];

/** Where a Mac keeps the disk its people's folders are on. The same folders are there under a second path. */
const DATA = "/System/Volumes/Data";
const bothPaths = (real: string) => [real, ...(existsSync(DATA + real) ? [DATA + real] : [])];

/** Halfwild's own folders, by every path that leads there: the keys, every message, and what the agent is allowed. */
export const halfwildFolders = () => [...new Set([serverDir, home].flatMap((p) => bothPaths(realpathSync.native(p))))];

/** The person's own Codex sign-in and keys, by every path that leads there. */
export function codexSignIns(): string[] {
  const homes = [join(process.env.HOME || homedir(), ".codex"), process.env.CODEX_HOME].filter((h) => h !== undefined && isAbsolute(h)) as string[];
  const real = (path: string) => { try { return realpathSync.native(path); } catch { return path; } };
  return [...new Set(homes.flatMap((h) => ["auth.json", ".env"].flatMap((f) => [join(h, f), join(real(h), f), real(join(h, f))])).flatMap(bothPaths))];
}

/** A folder by what it is on the disk, whichever path led to it. */
function idOf(path: string): string {
  const { dev, ino } = statSync(path, { bigint: true });
  return `${dev}:${ino}`;
}

/** This folder and every one that holds it, by both of its paths. */
function upFrom(real: string): Set<string> {
  const ids = new Set<string>();
  for (const path of bothPaths(real)) {
    for (let at = path; ; at = dirname(at)) {
      ids.add(idOf(at));
      if (at === dirname(at)) break;
    }
  }
  return ids;
}

/**
 * Whether an agent may run in this folder, and where that is with its links followed. The home
 * folder, anything that holds it, and any folder that holds Halfwild or sits inside it are refused,
 * because a folder agent can read everything below where it runs.
 */
export function checkFolder(path: string, person = homedir()): { ok: true; folder: string } | Extract<Check, { ok: false }> {
  const no = (detail: string) => ({ ok: false as const, code: "no_folder" as const, detail });
  let real: string;
  try {
    real = realpathSync.native(path);
    if (!statSync(real).isDirectory()) return no(`${path} isn't a folder`);
  } catch (err) { return no(`${path}: ${(err as Error).message}`); }
  const chosen = idOf(real);
  if (upFrom(realpathSync.native(person)).has(chosen)) return no(`${real} is the home folder, or holds it`);
  const above = upFrom(real);
  for (const halfwild of [serverDir, home, dirname(serverDir)].map((p) => realpathSync.native(p))) {
    if (upFrom(halfwild).has(chosen) || above.has(idOf(halfwild))) return no(`${real} holds Halfwild, or is inside it`);
  }
  return { ok: true, folder: real };
}
