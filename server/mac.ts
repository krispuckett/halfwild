// The computer the server runs on: its name, and the full path to ./halfwild there, so the phone's
// words can name a command that works from any Terminal window.
// CONTRACT.md section: Health (`mac`).

import { execFileSync } from "node:child_process";
import { homedir, hostname } from "node:os";
import { join } from "node:path";
import { serverDir } from "./config.ts";

/** A path as it's pasted into Terminal: the home folder as ~, spaces and the like escaped. */
export function pasteable(path: string, home = homedir()): string {
  const escape = (p: string) => p.replace(/[^\p{L}\p{N}_./+@%,:=-]/gu, "\\$&");
  return path.startsWith(home + "/") ? "~" + escape(path.slice(home.length)) : escape(path);
}

function computerName(): string {
  if (process.platform === "darwin") {
    try {
      const name = execFileSync("scutil", ["--get", "ComputerName"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 2000 }).trim();
      if (name) return name;
    } catch { /* no name set */ }
  }
  return hostname().replace(/\.local$/, "");
}

export type Mac = { name: string; command: string };

/** Words that name ./halfwild, with the path that works from the folder it was run in (HERE in the halfwild script). */
export const fromHere = (words: string) => words.replaceAll("./halfwild", () => process.env.HALFWILD_HERE || "./halfwild");

export const mac: Mac = { name: computerName(), command: pasteable(join(serverDir, "..", "halfwild")) };
