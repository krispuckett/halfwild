// Who can answer: the names on the menu, whose key each takes, where to get one, and the settings
// each one is saved as. A way in that hasn't answered on a real account yet (TRIED in
// agents/index.ts) stays off the menu, unless HALFWILD_ALL_AGENTS=1.

import type { AgentSettings } from "../config.ts";
import { TRIED } from "../agents/index.ts";

export type Key = {
  /** The name it's kept under in server/.env. */
  env: string;
  provider: string;
  /** What a key of theirs looks like. One that doesn't match is asked about before it's tried. */
  looks: RegExp;
  page: string;
  billing: string;
  /** What to click there, and what's worth knowing before paying. */
  help: string[];
};

const ANTHROPIC: Key = {
  env: "ANTHROPIC_API_KEY", provider: "Anthropic", looks: /^sk-ant-/,
  page: "https://platform.claude.com/settings/keys", billing: "https://platform.claude.com/spending/billing",
  help: [
    "New here? Make an account, buy a few dollars of credit, then make a key.",
    "On a Max or Ultra plan? It includes API credit once your plan is a week old. Claim it first: claude.ai/settings/billing",
    "On a Team plan? An owner claims it: claude.ai/admin-settings/billing",
  ],
};
const OPENAI: Key = {
  env: "OPENAI_API_KEY", provider: "OpenAI", looks: /^sk-/,
  page: "https://platform.openai.com/api-keys", billing: "https://platform.openai.com/settings/organization/billing/overview",
  help: ["New here? Make an account, buy some credit (5 dollars is the least), then make a key."],
};
const GOOGLE: Key = {
  env: "GEMINI_API_KEY", provider: "Google", looks: /^A[A-Za-z0-9_.-]{20,}$/,
  page: "https://aistudio.google.com/api-keys", billing: "https://aistudio.google.com/billing",
  help: [
    "New here? Sign in with Google, then make a key.",
    "On the free tier, people at Google may read your messages. For a personal agent, turn on billing first (usually 5 dollars at least).",
  ],
};

/** Whose key these settings use. None for the practice agent, a model on this Mac, or a program with a sign-in of its own. */
export function keyFor(settings: AgentSettings): Key | undefined {
  if (settings.auth && settings.auth !== "key") return undefined;
  if (settings.id === "claude") return ANTHROPIC;
  if (settings.id === "codex") return OPENAI;
  if (settings.id === "api") return settings.provider === "gemini" ? GOOGLE : settings.provider === "local" ? undefined : OPENAI;
  return undefined;
}

/** The names each provider's key goes by, so a server this starts reads the one that was saved. */
export const KEY_NAMES = [ANTHROPIC, OPENAI, GOOGLE].map((k) => k.env);
/** The provider whose key goes by this name. */
export const keyNamed = (env: string) => [ANTHROPIC, OPENAI, GOOGLE].find((k) => k.env === env);

export type Choice = {
  /** What a coding agent calls it: --agent <id>. */
  id: "claude" | "key" | "openai" | "gemini" | "practice" | "folder" | "local";
  words: string;
  tried: (keyof typeof TRIED)[];
  settings?: AgentSettings;
};

const CHOICES: Choice[] = [
  { id: "claude", words: "Claude, with your Claude plan, like Pro or Max", tried: ["claude-plan"], settings: { id: "claude", auth: "plan" } },
  { id: "key", words: "Claude, with an Anthropic API key", tried: ["claude"], settings: { id: "claude", auth: "key" } },
  { id: "openai", words: "OpenAI", tried: ["openai"], settings: { id: "api", auth: "key", provider: "openai" } },
  { id: "gemini", words: "Gemini, from Google", tried: ["gemini"], settings: { id: "api", auth: "key", provider: "gemini" } },
  { id: "practice", words: "Practice replies, free, to see it work first", tried: ["fake"], settings: { id: "fake" } },
  { id: "folder", words: "An agent I already have, in a folder", tried: ["claude-plan", "claude-folder", "codex", "antigravity"] },
  { id: "local", words: "A model on this Mac", tried: ["local"], settings: { id: "api", auth: "none", provider: "local" } },
];

/** Every way in, with HALFWILD_ALL_AGENTS=1. */
export const showAll = () => process.env.HALFWILD_ALL_AGENTS === "1";
export const isTried = (id: keyof typeof TRIED) => showAll() || TRIED[id];

/** What can be picked. A model on this Mac is there only when an app with one is open. The key way in has no number of its own while Claude with a plan is there: it's typed, as "key". */
export const choices = (local: boolean): Choice[] => CHOICES.filter((c) => c.tried.some(isTried) && (c.id !== "local" || local));
