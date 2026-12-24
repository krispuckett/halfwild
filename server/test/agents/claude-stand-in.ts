// The program that stands in for the Claude Code on someone's Mac. It takes the same arguments,
// speaks the same lines, and plays the fixtures the SDK's tests play (play.ts), since both send the
// same messages. It answers --version and auth status too, and keeps a note of all it was given:
// what's in each file, who can read it, and what everybody else on the Mac could see with ps.
//   standInClaude(path)   makes one, for config.json's agent.command
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { join } from "node:path";
import { tempFolder } from "../../temp.ts";
import { callTool, parts, pause, readFixture, toolAddress } from "./play.ts";

/** How it is on this Mac. A test may change it at any time. */
export type State = {
  version: string;
  /** What auth status prints. */
  auth: object | string;
  /** What init says about the account, where the fixture has the key's. */
  account: string;
  /** More for its init message. */
  init?: object;
  /** The first few times it's asked something it stops with nothing said, as while it's being updated. */
  mute?: number;
  /** It takes this long to say its version, in milliseconds. */
  slow?: number;
  /** Hooks don't run, as with some organizations' settings. */
  noHooks?: boolean;
  /** It starts two programs that don't listen when asked to stop, one in a group of its own, and doesn't listen itself. Each writes its number here. */
  leaves?: string;
};
export type Turned = { args: string[]; env: Record<string, string>; cwd: string; files: Record<string, { words: string; mode: string }>; line: string; pid: number };

export const PLAN = { loggedIn: true, authMethod: "claude.ai", apiProvider: "firstParty", subscriptionType: "max", loginExpiresAt: null };

export function standInClaude(path: string, given: Partial<State> = {}) {
  const folder = tempFolder("halfwild stand-in");
  const command = join(folder, "claude"), notes = join(folder, "notes.jsonl"), stateFile = join(folder, "state.json");
  const quote = (s: string) => `'${s.replaceAll("'", `'\\''`)}'`;
  let state: State = { version: "2.1.354 (Claude Code)", auth: PLAN, account: "none", ...given };
  const set = (more: Partial<State>) => { state = { ...state, ...more }; writeFileSync(stateFile, JSON.stringify(state)); };
  set({});
  writeFileSync(notes, "");
  writeFileSync(command, `#!/bin/sh\nexec ${quote(process.execPath)} --no-warnings ${quote(import.meta.filename)} ${quote(path)} ${quote(folder)} "$@"\n`);
  chmodSync(command, 0o755);
  const all = () => readFileSync(notes, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
  const turns = (): Turned[] => all().flatMap((n) => (n.turn ? [n.turn] : []));
  return {
    command, set,
    turns,
    /** Each time it was asked something that isn't a turn, with where and with what environment. */
    asked: (): { args: string[]; env: Record<string, string>; cwd: string }[] => all().flatMap((n) => (n.asked ? [n.asked] : [])),
    /** Everything each turn sent, as text. */
    sent: () => { const said = all().filter((n) => n.said); return turns().map((t) => JSON.stringify([t, said.filter((n) => n.pid === t.pid)])); },
  };
}

async function play(fixture: string, folder: string, args: string[]) {
  const state: State = JSON.parse(readFileSync(join(folder, "state.json"), "utf8"));
  const notes = join(folder, "notes.jsonl");
  const note = (o: object) => appendFileSync(notes, JSON.stringify(o) + "\n");
  const env = process.env as Record<string, string>;
  if (!args.includes("-p")) {
    const earlier = readFileSync(notes, "utf8").split("\n").filter((l) => l.startsWith('{"asked"')).length;
    note({ asked: { args, env, cwd: process.cwd() } });
    if (earlier < (state.mute ?? 0)) { process.exitCode = 1; return; }
    if (state.slow) await pause(state.slow);
    if (args[0] === "--version") console.log(state.version);
    else if (args.at(-2) === "auth" && args.at(-1) === "status") {
      // As the real one does: with this on it takes no sign-in of the person's.
      if (process.env.CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST) state.auth = { loggedIn: false, authMethod: "none", apiProvider: "firstParty" };
      console.log(typeof state.auth === "string" ? state.auth : JSON.stringify(state.auth, null, 2));
      process.exitCode = (state.auth as any).loggedIn ? 0 : 1;
    }
    return;
  }
  const before = readFileSync(notes, "utf8").split("\n").filter((l) => l.startsWith('{"turn"')).length;
  const files: Turned["files"] = {};
  for (const flag of ["--mcp-config", "--settings", "--system-prompt-file", "--append-system-prompt-file"]) {
    const path = args[args.indexOf(flag) + 1];
    if (args.includes(flag)) files[flag] = { words: readFileSync(path, "utf8"), mode: (statSync(path).mode & 0o777).toString(8) };
  }
  const line = execFileSync("ps", ["-o", "command=", "-ww", "-p", String(process.pid)], { encoding: "utf8" });
  note({ turn: { args, env, cwd: process.cwd(), files, line, pid: process.pid } });

  const settings = JSON.parse(files["--settings"].words);
  for (const { hooks } of (!state.noHooks && settings.hooks?.SessionStart) || []) {
    for (const h of hooks) spawnSync("sh", ["-c", h.command], { input: JSON.stringify({ hook_event_name: "SessionStart" }), stdio: ["pipe", "ignore", "inherit"] });
  }

  const lines = createInterface({ input: process.stdin });
  const closed = new Promise<void>((resolve) => lines.on("close", resolve));
  const first = await new Promise<string | undefined>((resolve) => { lines.once("line", resolve); void closed.then(() => resolve(undefined)); });
  if (first === undefined) return;
  note({ said: JSON.parse(first), pid: process.pid });

  if (state.leaves) {
    process.on("SIGTERM", () => {});
    const deaf = `process.on("SIGTERM", () => {}); require("fs").appendFileSync(${JSON.stringify(state.leaves)}, process.pid + "\\n"); setInterval(() => {}, 1000)`;
    for (const detached of [true, false]) spawn(process.execPath, ["-e", deaf], { detached, stdio: "ignore" });
    appendFileSync(state.leaves, `${process.pid}\n`);
  }

  // The nth turn plays the nth part.
  const [, ...steps] = parts(readFixture(fixture), (s) => s.on === "query")[before] ?? [];
  for (const s of steps) {
    if (s.wait) await pause(s.wait);
    if (s.tool) await callTool(toolAddress(files), s.tool, s.with);
    if (s.stderr) process.stderr.write(s.stderr + "\n");
    if (s.say) {
      const init = s.say.type === "system" && s.say.subtype === "init";
      const account = s.say.apiKeySource === "ANTHROPIC_API_KEY" ? state.account : s.say.apiKeySource;
      process.stdout.write(JSON.stringify(init ? { ...s.say, apiKeySource: account, ...state.init } : s.say) + "\n");
    }
    if (s.exit !== undefined) { process.exitCode = 1; process.stdin.destroy(); return; }
  }
  await closed;
  process.stdin.destroy();
}

if (process.argv[1] === import.meta.filename) await play(process.argv[2], process.argv[3], process.argv.slice(4));
