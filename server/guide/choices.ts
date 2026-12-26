// Who can answer: the names on the menu, whose key each takes, where to get one, and the settings
// each one is saved as. A way in that hasn't answered on a real account yet (TRIED in
// agents/index.ts) says so beside its name.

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
    "On a paid Google AI plan? It includes some API credit each month. Claim it in AI Studio first.",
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
  id: "claude" | "codex" | "gemini" | "practice" | "folder" | "local" | "key" | "openai";
  words: string;
  /** Which of TRIED it is. A folder's isn't known until its program is. */
  way?: keyof typeof TRIED;
  settings?: AgentSettings;
  /** Has no number of its own: it's typed, by its id. */
  typed?: true;
};

const CHOICES: Choice[] = [
  { id: "claude", words: "Claude, with your Claude plan, like Pro or Max", way: "claude-plan", settings: { id: "claude", auth: "plan" } },
  { id: "codex", words: "Codex, with your ChatGPT plan, like Plus or Pro", way: "codex-plan", settings: { id: "codex", auth: "chatgpt" } },
  { id: "gemini", words: "Gemini, with a Google API key", way: "gemini", settings: { id: "api", auth: "key", provider: "gemini" } },
  { id: "practice", words: "Practice replies, free, to see it work first", way: "fake", settings: { id: "fake" } },
  { id: "folder", words: "An agent I already have, in a folder (Claude, Codex or Antigravity)" },
  { id: "local", words: "A model on this Mac", way: "local", settings: { id: "api", auth: "none", provider: "local" } },
  { id: "key", words: "Claude, with an Anthropic API key", way: "claude", settings: { id: "claude", auth: "key" }, typed: true },
  { id: "openai", words: "OpenAI, with an API key", way: "openai", settings: { id: "api", auth: "key", provider: "openai" }, typed: true },
];

/** What's said beside a way in that nobody has tried on a real account yet. */
export const mark = (way?: keyof typeof TRIED) => (way && !TRIED[way] ? " (untested)" : "");

/** What can be picked. A model on this Mac is there only when an app with one is open. */
export const choices = (local: boolean): Choice[] => CHOICES.filter((c) => c.id !== "local" || local);
