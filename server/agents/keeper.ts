// Starts a program that has to end with its turn, along with everything it started, whatever
// happens to this server. A small shell script waits beside it, holding a pipe from here. When the
// pipe closes, because the turn is over or because the server is gone, even by force, the script
// asks the program and all it started to stop, and ends by force what's left after 2 seconds.
//
// It looks at what the program has started once a second, so that's known when the program is gone
// first. What it can't see is something put in a group of its own and let go of within that second.

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";

/** What it takes along: the program's group, and what it started in a group of its own, like a command. Each is known by its number and when it was born, so a number that's used again is never taken for the old one. */
const KEEPER = `
top=$1
all=
born() { ps -axo pid=,ppid=,lstart= | awk -v top="$top" '{ up[$1] = $2; p = $1; sub(/^ *[0-9]+ +[0-9]+ +/, ""); at[p] = $0 } END { for (p in up) { q = p; for (n = 0; n < 99 && q != top && q in up; n++) q = up[q]; if (q == top) print p, at[p] } }'; }
look() { all=$(printf '%s\\n' "$all" "$(born)" | sed 's/ *$//' | sort -u); }
while read -r _; do look; done
look
left() { printf '%s\\n' "$all" | while read -r pid at; do [ -n "$pid" ] && [ "$(ps -o lstart= -p "$pid" | sed 's/ *$//')" = "$at" ] && echo "$pid"; done; }
kill -TERM -"$top" 2>/dev/null
n=0
while [ $n -lt 20 ]; do
  kill -0 -"$top" 2>/dev/null || [ -n "$(left)" ] || exit 0
  sleep 0.1
  n=$((n + 1))
done
look
kill -KILL -"$top" 2>/dev/null
for pid in $(left); do kill -KILL "$pid" 2>/dev/null; done
`;

export type Kept = {
  child: ChildProcessWithoutNullStreams;
  /** Looks at what it has started, now. */
  look: () => void;
  /** Ends it and all it started. Safe to call twice, and after it has ended by itself. */
  end: () => void;
  /** Settles when the program itself is no more, or never started. */
  over: Promise<void>;
};

export function startKept(command: string, args: string[], { cwd, env }: { cwd: string; env: Record<string, string> }): Kept {
  // A group of its own, so all of it can be ended at once.
  const child = spawn(command, args, { cwd, env, detached: true, stdio: ["pipe", "pipe", "pipe"] });
  const over = new Promise<void>((resolve) => { child.once("exit", () => resolve()).once("error", () => { if (!child.pid) resolve(); }); });
  // Writing to one that just went away: its end says so.
  child.stdin.on("error", () => {});
  if (!child.pid) return { child, look: () => {}, end: () => {}, over };
  const keeper = spawn("/bin/sh", ["-c", KEEPER, "keeper", String(child.pid)], { detached: true, env: { PATH: "/usr/bin:/bin" }, stdio: ["pipe", "ignore", "ignore"] });
  keeper.stdin.on("error", () => {});
  // With nobody to wait beside it, it doesn't run.
  keeper.on("error", () => { try { process.kill(-child.pid!, "SIGKILL"); } catch { /* it's gone */ } });
  const look = () => { if (keeper.stdin.writable) keeper.stdin.write("\n"); };
  const each = setInterval(look, 1000);
  each.unref();
  return { child, look, end: () => { clearInterval(each); keeper.stdin.end(); }, over };
}
