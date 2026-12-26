// Runs test files the way npm test and ./halfwild verify do: four at a time, in a temporary folder
// of their own. A test that leaves something behind in it fails the run, which says what it was.
//   node --no-warnings test/run.ts "test/*.test.ts"
import { spawn } from "node:child_process";
import { readdirSync } from "node:fs";
import { tempFolder } from "../temp.ts";

const folder = tempFolder("halfwild run");
// The words ./halfwild counts when nobody is reading along. Which ones Node picks depends on its version.
const reporter = process.stdout.isTTY ? "spec" : "tap";
const run = spawn(process.execPath, ["--no-warnings", "--test", `--test-reporter=${reporter}`, "--test-concurrency=4", ...process.argv.slice(2)],
  { env: { ...process.env, TMPDIR: folder }, stdio: "inherit" });
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) process.on(signal, () => run.kill(signal));

const code = await new Promise<number>((resolve) => run.on("exit", (code) => resolve(code ?? 1)));
// Codex's empty folder stays on purpose: another program's Codex may be in it.
const left = readdirSync(folder).filter((name) => name !== "agent-codex-empty");
if (left.length) console.error(`not ok - ${left.length} left behind in the temporary folder: ${left.slice(0, 10).join(", ")}`);
process.exit(left.length ? 1 : code);
