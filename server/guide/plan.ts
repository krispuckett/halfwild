// What to say about the Claude Code or the Codex on this Mac when it answers on the person's own
// plan, for the guide and both doctors: what's wrong, and the one thing to do in that program.
// Halfwild names the command and never runs it. Signing in is between the person and its maker.

import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, dirname } from "node:path";
import type { AgentSettings } from "../config.ts";
import type { Check } from "../agents/agent.ts";
import { makeAgent } from "../agents/index.ts";
import { claudePlan, findClaude, mayCost, passedOver, PLAN_MODEL } from "../agents/claude/plan.ts";
import { find } from "./this-mac.ts";
import { ANYWHERE, PRODUCT } from "./words.ts";

/** Runs on the person's own Claude plan. */
export const onPlan = (s: AgentSettings) => s.id === "claude" && s.auth === "plan";

/** Runs on the person's own ChatGPT plan, through their Codex. */
export const onChatGPT = (s: AgentSettings) => s.id === "codex" && s.auth === "chatgpt";
/** Either of them: replies use a plan's limits, and the sign-in is a program's own. */
export const withPlan = (s: AgentSettings) => onPlan(s) || onChatGPT(s);
/** The plan's name, who answers on it, its program's name, and whose key is the other way. */
export const planOf = (s: AgentSettings) => (onChatGPT(s) ? { plan: "ChatGPT plan", name: "Codex", program: "Codex", key: "OpenAI" } : { plan: "Claude plan", name: "Claude", program: "Claude Code", key: "Anthropic" });

/** Who answers, and on what: the plan or the key. A switch between the two would read as Claude to Claude. */
export const runsOn = (s: AgentSettings, label: string) => (s.id !== "claude" && s.id !== "codex" ? label : withPlan(s) ? `${label} with your plan` : `${label} with an API key`);

const DAY = 86_400_000;

/** How they'd type it: by its full path when their Terminal wouldn't find it by name, as right after it's installed. */
const byName = (name: string, path: string | undefined, words: string) => {
  const known = !path || (process.env.PATH ?? "").split(delimiter).includes(dirname(path));
  return `${known ? name : path.replace(homedir(), "~")} ${words}`;
};
const claude = (words: string) => byName("claude", findClaude(), words);
const codex = (words: string) => byName("codex", find("codex"), words);

/** Homebrew's Claude Code is updated by Homebrew. Asked itself, it says it's up to date. */
function update(): string {
  let real = "";
  try { real = realpathSync(findClaude() ?? ""); } catch { /* it isn't here */ }
  const cask = real.match(/\/Caskroom\/(claude-code[^/]*)\//)?.[1];
  return cask ? `brew upgrade ${cask}` : claude("update");
}

/** Signing in where Halfwild looks. A shell can keep Claude's sign-in in another folder, which nothing here follows. */
const elsewhere = () => Boolean(process.env.CLAUDE_CONFIG_DIR);
const login = () => `${elsewhere() ? "env -u CLAUDE_CONFIG_DIR " : ""}${claude("auth login")}`;
const LOOKS = () => (elsewhere() ? `Your shell has CLAUDE_CONFIG_DIR set, and ${PRODUCT} looks only in the usual place. Sign in there with your Claude plan.` : "Sign in with your Claude plan.");

/** The problem in one sentence, what to do about it, and the command that does it when there is one. */
export function planProblem({ code, variant, detail }: Extract<Check, { ok: false }>): [what: string, how: string, command?: string] {
  if (code === "not_installed" && variant === "old") return ["The Claude Code on this Mac is too old for this.", "Update it. Type this in Terminal, and press Return", update()];
  if (code === "not_installed") return ["Claude Code isn't on this Mac.", "It's Claude's own program, and a paid Claude plan covers it. Get it here, and sign in to it with your plan", "https://code.claude.com/docs/en/setup"];
  if (variant === "signed_out") return ["Claude Code on this Mac is signed out.", `${LOOKS()} Type this in Terminal, and press Return`, login()];
  if (variant === "expired") return ["Claude Code's sign-in on this Mac has run out.", "That happens now and then. Sign in again with your Claude plan. Type this in Terminal, and press Return", login()];
  if (variant === "billed") return ["Claude Code on this Mac isn't signed in with a plan, so each reply would be billed.", "Sign in again with your Claude plan. Type this in Terminal, and press Return", login()];
  if (variant === "no_answer") return ["The Claude Code on this Mac didn't answer.", "It may be busy, or updating itself. Wait a minute"];
  if (variant === "enterprise") return ["Claude Code on this Mac is signed in with an Enterprise plan, and many of those bill for each reply.", "Sign in with a Pro, Max, Ultra or Team plan. Or, to use an API key", `${ANYWHERE} agent`];
  if (variant === "on_hold") return ["Your Claude account is on hold.", "See why, or appeal, here", "https://claude.ai/restricted"];
  if (variant === "org_off") return ["Your organization has turned off Claude Code for its plan.", "Ask its admin to turn it on. To use an API key instead", `${ANYWHERE} agent`];
  if (variant === "unreadable") return ["A settings file for Claude can't be read, so Claude wasn't started.", "Its JSON has a mistake in it. Fix it, or take the file away", detail];
  if (code === "unsafe") return ["Claude's settings point it at another account or address, so it wasn't started.", `Take that out: ${detail ?? "look in .claude/settings.json"}`];
  return ["I can't tell if the Claude Code on this Mac works.", detail ? `What it said: ${detail.slice(0, 200)}` : `In Terminal, run: ${claude("auth status")}`];
}

/** The same for Codex. */
export function codexProblem({ code, variant, detail }: Extract<Check, { ok: false }>): [what: string, how: string, command?: string] {
  if (code === "not_installed" && variant === "old") return ["The Codex on this Mac is too old for this.", "Update it. Type this in Terminal, and press Return", codexUpdate()];
  if (code === "not_installed") return ["Codex isn't on this Mac.", "It's OpenAI's own program, and a ChatGPT plan covers it. Get it here, and sign in to it with ChatGPT", "https://learn.chatgpt.com/docs/cli"];
  // Halfwild gives Codex no CODEX_HOME, so a shell that sets one signs in somewhere else.
  const signIn = `${process.env.CODEX_HOME ? "env -u CODEX_HOME " : ""}${codex("login")}`;
  if (variant === "signed_out" || variant === "expired") return [
    variant === "expired" ? "Codex's sign-in on this Mac has run out." : "Codex on this Mac is signed out.",
    `${process.env.CODEX_HOME ? `Your shell has CODEX_HOME set, and ${PRODUCT} looks only in ~/.codex. Sign in there with ChatGPT.` : "Sign in with ChatGPT."} Type this in Terminal, and press Return`, signIn];
  if (variant === "billed") return ["Codex on this Mac isn't signed in with a ChatGPT plan, so each reply would be billed.", "Sign in again, and pick ChatGPT. Type this in Terminal, and press Return", signIn];
  if (variant === "enterprise") return ["Codex on this Mac is signed in with a work or school plan, and many of those bill for each reply.", "Sign in with a plan of your own, like Plus or Pro. Type this in Terminal, and press Return", signIn];
  if (code === "offline") return ["This Mac couldn't reach OpenAI.", "Check its internet connection"];
  if (code === "unsafe" && variant === "account") return ["Codex's settings on this Mac point it at another account or address, so it wasn't started.", `Those settings are managed for this Mac, so ask whoever set it up. What it said: ${clip(detail)}`];
  if (code === "unsafe" && variant === "unreadable") return ["Codex can't read one of its settings files, so it wasn't started.", `Fix it, then try again. What it said: ${clip(detail)}`];
  if (code === "unsafe") return ["Codex can't be kept to what you allowed here, so it wasn't started.", `What it said: ${clip(detail)}`];
  return ["I can't tell if the Codex on this Mac works.", detail ? `What it said: ${clip(detail)}` : `In Terminal, run: ${codex("login status")}`];
}
const clip = (words = "nothing") => words.slice(0, 200);

/** How Codex is updated, which is up to where it came from. */
export function codexUpdate(): string {
  let real = "";
  try { real = realpathSync(find("codex") ?? ""); } catch { /* it isn't here */ }
  if (/\/Caskroom\/codex\//.test(real)) return "brew upgrade --cask codex";
  return /\/node_modules\//.test(real) ? "npm install -g @openai/codex@latest" : "curl -fsSL https://chatgpt.com/codex/install.sh | sh";
}

/** What's wrong with whichever program these settings use, or with the folder it works in. */
export const problemWith = (settings: AgentSettings, problem: Extract<Check, { ok: false }>): [what: string, how: string, command?: string] =>
  problem.code === "no_folder" ? ["The folder your agent works in isn't there anymore, or can't be used.", "Put it back where it was, or name its new place", `${ANYWHERE} ~/its-folder`]
    : (onChatGPT(settings) ? codexProblem : planProblem)(problem);

/** The same on two lines, for the doctors. */
export function planFix(problem: Extract<Check, { ok: false }>, settings: AgentSettings = { id: "claude", auth: "plan" }): [what: string, how: string] {
  // The guide looks for it again by itself. A doctor only says so.
  const here = onChatGPT(settings) && problem.code === "not_installed" ? find("codex") : undefined;
  if (here && settings.command && here !== settings.command) return ["Codex has moved on this Mac.", `${PRODUCT} finds it again when you run ${ANYWHERE}`];
  const [what, how, command] = problemWith(settings, problem);
  return [what, command ? `${how}: ${command}` : how];
}

/** When the sign-in ends, for a Claude that says. It can stop up to 3 days before its date, so this names the day it's safe until. Using Claude doesn't make it last longer. */
export function signInWords(ends: Date, now = new Date()): string {
  const safe = new Date(ends.getTime() - 3 * DAY);
  if (safe <= now) return `Claude Code's sign-in may end any day now. To renew it: ${login()}`;
  return `Claude Code's sign-in ends about ${safe.toLocaleDateString("en-US", { month: "long", day: "numeric" })}. To renew it: ${login()}`;
}

/** What replies use, before the first one. */
export function planLimits(settings: AgentSettings): string[] {
  if (onChatGPT(settings)) return [
    "Replies use your ChatGPT plan's limits, the same ones Codex itself uses.",
    "If you have credits there, going past a limit can spend them: chatgpt.com/settings/usage",
  ];
  const theirs = passedOver(settings);
  return [
    "Replies use your Claude plan's limits, the same ones Claude itself uses.",
    "If you've turned on usage credits, going past a limit costs money: claude.ai/settings/usage",
    ...(theirs ? [`Your Claude settings pick ${theirs}, which some plans bill to usage credits, so this uses ${PLAN_MODEL}.`] : []),
    ...(settings.model && mayCost(settings.model) ? [`Some plans bill ${settings.model} to usage credits from the first reply. To pick another, stop here and run ${ANYWHERE} setup --model ${PLAN_MODEL}`] : []),
  ];
}

/** The free check: whether the program is here, and signed in with a plan. */
export async function askPlan(settings: AgentSettings): Promise<Check> {
  const agent = onChatGPT(settings) ? makeAgent(settings) : claudePlan(settings);
  try { return await agent.check(AbortSignal.timeout(20_000), settings.folder); }
  catch (err: any) { return { ok: false, code: err?.code ?? "unknown", detail: String(err?.message ?? err), variant: err?.variant }; }
  finally { agent.close?.(); }
}
