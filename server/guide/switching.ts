// A switch to another agent that isn't finished: its settings, kept aside until it has answered
// once. config.json changes only then, so the phone stays on the old agent whatever happens before.
// A person's switch is over within one run. A coding agent's takes several, and finds it here.

import { mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { AgentSettings } from "../config.ts";
import { tools } from "./jobs.ts";

const path = join(tools, "switch.json");
/** Left longer than this, nobody is coming back to it. */
const LASTS = 60 * 60_000;

type Kept = { from: AgentSettings; to: AgentSettings };

export function keep(from: AgentSettings, to: AgentSettings) {
  mkdirSync(tools, { recursive: true });
  writeFileSync(path, JSON.stringify({ from, to } satisfies Kept), { mode: 0o600 });
}

/** The agent a switch from `from` was going to. Nothing when there's none, or it's from before something changed. */
export function going(from: AgentSettings): AgentSettings | undefined {
  try {
    const kept = JSON.parse(readFileSync(path, "utf8")) as Kept;
    return Date.now() - statSync(path).mtimeMs < LASTS && JSON.stringify(kept.from) === JSON.stringify(from) ? kept.to : undefined;
  } catch { return undefined; }
}

export const drop = () => rmSync(path, { force: true });
