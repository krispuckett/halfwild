// The agents Halfwild can run, and the one config.json picked.
//
// To add one: write its module beside these, add its id to AGENTS in config.ts, then put it in
// MAKERS and TRIED here and give it a test file. AGENTS.md, Add an agent, has every step.

import type { AgentID, AgentSettings, Config } from "../config.ts";
import { AGENTS, agentSettings } from "../config.ts";
import { AgentError, type Agent } from "./agent.ts";
import { checkFolder } from "./folder.ts";
import { claude } from "./claude/claude.ts";
import { codex } from "./codex.ts";
import { antigravity } from "./antigravity.ts";
import { api } from "./api.ts";
import { fake } from "./fake.ts";
import { clip } from "../log.ts";

const MAKERS: Record<AgentID, (settings: AgentSettings) => Agent> = { claude, codex, antigravity, api, fake };

/**
 * Whether each way in has answered on a real account. Each is false until the owner's own test
 * of it passes. Setup offers only the ones that are true, unless HALFWILD_ALL_AGENTS=1.
 */
export const TRIED = {
  "claude-plan": true, // the person's own Claude Code, in a folder or without one. Tried on a Max plan, December 22, 2026
  claude: false, // with an API key, not tried on a real account yet
  "claude-folder": false, // with an API key, not tried on a real account yet
  "codex-plan": false, // the person's own Codex, signed in with ChatGPT, not tried on a real account yet
  codex: false, // with an API key, not tried on a real account yet
  antigravity: false, // not tried on a real account yet
  openai: false, // not tried on a real account yet
  gemini: false, // not tried on a real account yet
  local: false, // not tried on a real model yet
  fake: true,
};

/**
 * Looks at the folder before every check and every turn, since it can be moved or renamed any time,
 * and hands on where it really is.
 */
export function inFolder(agent: Agent): Agent {
  const { folder } = agent;
  if (!folder) return agent;
  return new Proxy(agent, {
    get(target, name) {
      if (name === "check") return async (signal: AbortSignal) => {
        const answer = checkFolder(folder);
        return answer.ok ? target.check(signal, answer.folder) : answer;
      };
      if (name === "run") return async function* (turn: Parameters<Agent["run"]>[0]) {
        const answer = checkFolder(folder);
        if (!answer.ok) throw new AgentError(answer.code, answer.detail, answer.variant);
        yield* target.run({ ...turn, folder: answer.folder });
      };
      const value = Reflect.get(target, name, target);
      return typeof value === "function" ? value.bind(target) : value;
    },
  });
}

/** What in config.json the server can't start with, as a sentence that says what it should be. */
export function settingsProblem({ agent, port }: Pick<Config, "agent" | "port">): string | undefined {
  const at = (name: string, given: unknown) => `"${name}" in server/config.json ${given === undefined ? "is missing" : `is ${clip(JSON.stringify(given), 60)}`}`;
  const ids = `${AGENTS.slice(0, -1).join(", ")} or ${AGENTS.at(-1)}`;
  if (agent != null && (typeof agent !== "object" || typeof agent.id !== "string")) {
    return `${at("agent", agent)}, and it should look like {"id": "${AGENTS.includes(agent as any) ? agent : "claude"}"}, with ${ids} as the id.`;
  }
  if (agent && !AGENTS.includes(agent.id)) return `"agent" in server/config.json names ${clip(JSON.stringify(agent.id), 60)}, which Halfwild doesn't know. It can be ${ids}.`;
  if (!Number.isInteger(port) || port < 1 || port > 65534) return `${at("port", port)}, and it should be a number like 8787.`;
  return undefined;
}

/** The agent for these settings. Nothing starts and nothing is asked until it's checked or run. */
export function makeAgent(settings: AgentSettings): Agent {
  const make = MAKERS[settings.id];
  if (!make) throw new Error(`config.json asks for an agent Halfwild doesn't know: "${settings.id}".`);
  return inFolder(make(settings));
}

/** Whose sessions are whose: another agent, sign-in, folder or level of access starts fresh. */
export const agentKey = (s: AgentSettings) =>
  [s.id, s.provider ?? "", s.auth ?? "", s.folder ?? "", s.folder ? s.access ?? "look" : ""].join("|");

/** The one line that names the model and who pays, the same in setup, the server and doctor. */
export const modelLine = ({ model, billing }: Pick<Agent, "model" | "billing">) => `Model: ${model} (${billing})`;

/** The same line for a config.json, as setup writes it. `env` may hold HALFWILD_MODEL. */
export const configModelLine = (config: Pick<Config, "agent" | "model">, env: { HALFWILD_MODEL?: string } = {}) =>
  modelLine(makeAgent(agentSettings(config, env)));
