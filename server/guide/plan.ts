// What to say about the Claude Code on this Mac, for the guide and both doctors: what's wrong, and
// the one thing to do in Claude's own program. Halfwild names that command and never runs it.
// Signing in is between the person and Claude.

import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, dirname } from "node:path";
import type { AgentSettings } from "../config.ts";
import type { Check } from "../agents/agent.ts";
import { claudePlan, findClaude, mayCost, passedOver, PLAN_MODEL } from "../agents/claude/plan.ts";
import { ANYWHERE, PRODUCT } from "./words.ts";

/** Runs on the person's own Claude plan. */
export const onPlan = (s: AgentSettings) => s.id === "claude" && s.auth === "plan";

/** Who answers, and which Claude: the plan's or the key's. A switch between the two would read as Claude to Claude. */
export const runsOn = (s: AgentSettings, label: string) => (s.id !== "claude" ? label : onPlan(s) ? "Claude with your plan" : "Claude with an API key");

const DAY = 86_400_000;

/** How they'd type it: by its full path when their Terminal wouldn't find it by name, as right after it's installed. */
const claude = (words: string) => {
  const path = findClaude();
  const known = !path || (process.env.PATH ?? "").split(delimiter).includes(dirname(path));
  return `${known ? "claude" : path.replace(homedir(), "~")} ${words}`;
};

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
/** The same on two lines, for the doctors. */
export function planFix(problem: Extract<Check, { ok: false }>): [what: string, how: string] {
  const [what, how, command] = planProblem(problem);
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
  const theirs = passedOver(settings);
  return [
    "Replies use your Claude plan's limits, the same ones Claude itself uses.",
    "If you've turned on usage credits, going past a limit costs money: claude.ai/settings/usage",
    ...(theirs ? [`Your Claude settings pick ${theirs}, which some plans bill to usage credits, so this uses ${PLAN_MODEL}.`] : []),
    ...(settings.model && mayCost(settings.model) ? [`Some plans bill ${settings.model} to usage credits from the first reply. To pick another, stop here and run ${ANYWHERE} setup --model ${PLAN_MODEL}`] : []),
  ];
}

export const askPlan = (settings: AgentSettings): Promise<Check> => claudePlan(settings).check(AbortSignal.timeout(20_000), settings.folder)
  .catch((err) => ({ ok: false as const, code: err?.code ?? "unknown", detail: String(err?.message ?? err), variant: err?.variant }));
