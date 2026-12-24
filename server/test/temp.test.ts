// Temporary folders (temp.ts), and that a test file's own go away with it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import { join } from "node:path";
import { temp } from "./helpers.ts";

/** Runs these lines in a program of its own, with `tmp` as its temporary folder. */
function program(tmp: string, lines: string) {
  const { HALFWILD_HOME, ...env } = process.env;
  const at = (name: string) => JSON.stringify(join(import.meta.dirname, name));
  return spawnSync(process.execPath, ["--no-warnings", "--input-type=module", "-e", `
    const { makeHome, temp } = await import(${at("helpers.ts")});
    const { letGo, tempFolder } = await import(${at("../temp.ts")});
    const { readdirSync } = await import("node:fs");
    ${lines}`], { env: { ...env, TMPDIR: tmp }, encoding: "utf8" });
}

test("a test file leaves no folder behind, whether its tests pass or fail", () => {
  const tmp = temp("halfwild leftovers");
  for (const ending of ["", "throw new Error('failed');"]) {
    const ran = program(tmp, `temp("halfwild one"); await makeHome(); console.log(readdirSync(process.env.TMPDIR).length); ${ending}`);
    assert.deepEqual([ran.stdout.trim(), ran.status], ["3", ending ? 1 : 0], ran.stderr);
    assert.deepEqual(readdirSync(tmp), []);
  }
});

test("what a crash left goes when the next folder of that name is made, and one that's in use stays", () => {
  const tmp = temp("halfwild leftovers");
  assert.equal(program(tmp, `tempFolder("agent-x"); tempFolder("agent-y"); process.kill(process.pid, "SIGKILL");`).signal, "SIGKILL");
  const [x, y] = readdirSync(tmp).filter((name) => name.startsWith("agent-"));
  assert.ok(x && y);
  // This program is still going, so a folder with its number is somebody's.
  const mine = `agent-x-${process.pid}-abc123`;
  const ran = program(tmp, `(await import("node:fs")).mkdirSync(process.env.TMPDIR + "/${mine}");
    tempFolder("agent-x"); console.log(readdirSync(process.env.TMPDIR).filter((n) => n.startsWith("agent-x")).length);`);
  assert.equal(ran.stdout.trim(), "2", ran.stderr);
  assert.deepEqual(readdirSync(tmp).filter((name) => name.startsWith("agent-")), [mine, y]);
});

test("a folder another program needs outlives this one, until it's let go of or the next one comes", () => {
  const tmp = temp("halfwild leftovers");
  program(tmp, `letGo(tempFolder("agent-x", { inUse: true })); tempFolder("agent-x", { inUse: true });`);
  assert.equal(readdirSync(tmp).length, 1);
  program(tmp, `letGo(tempFolder("agent-x", { inUse: true }));`);
  assert.deepEqual(readdirSync(tmp), []);
});
