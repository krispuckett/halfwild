// The words a person reads, the same for every agent: why it can't answer, and what it's doing.
// CONTRACT.md section: Connect, When the agent can't answer (the table there and the one here match).

import type { Agent, AgentTool, Code, Variant } from "./agent.ts";
import type { Mac } from "../mac.ts";
import { cut } from "../store.ts";
import { Zone } from "../zone.ts";

export type Failure = { code: Code; message: string; retryable: boolean };

/** What the sentences are about: the agent, what the person calls it, and the command on their Mac. */
export type About = { agent: Pick<Agent, "label" | "model" | "who" | "folder">; name: string; mac: Mac; limit?: number; back?: Date; zone?: Zone };

const last = (path: string) => path.replace(/\/+$/, "").split("/").pop() || path;

/** A folder agent's folder by its own name, never its path. */
export const folderName = last;

const DAY = 86_400_000;

/** A time to come, by the clock where they are: "at 3:45 PM", "Monday at 12:00 AM", "January 4 at 9:00 AM". */
export function timeAt(at: Date, now = new Date(), zone = new Zone()): string {
  const time = `at ${zone.words(at, { hour: "numeric", minute: "2-digit" }).replace(/\s/g, " ")}`;
  if (zone.iso(at).slice(0, 10) === zone.iso(now).slice(0, 10)) return time;
  const soon = at.getTime() - now.getTime() < 6 * DAY;
  return `${zone.words(at, soon ? { weekday: "long" } : { month: "long", day: "numeric" })} ${time}`;
}

/** What the person reads when the agent can't answer, and whether Try again is worth offering: it is unless the
 * same message can't go through later either. A sign-in, a setting or the day's limit is mended, and then it does. */
export function failure(code: Code, about: About, variant?: Variant): Failure {
  const { agent, name, mac } = about;
  const { provider, creditAt, signIn, local, plan } = agent.who;
  // "The practice agent" and "The model's app" start a sentence as they are; inside one they don't.
  const inside = provider.replace(/^The /, "the "), bare = provider.replace(/^The /, "");
  const halfwild = mac.command;
  const say = (message: string, retryable = true): Failure => ({ code, message, retryable });
  switch (code) {
    case "auth":
      if (variant === "signed_out" && signIn) return say(`${agent.label} is signed out on your Mac. Run ${signIn} there.`);
      if (variant === "expired" && signIn) return say(`${agent.label}'s sign-in on your Mac has run out. Run ${signIn} there.`);
      if (variant === "billed" && signIn) return say(`${agent.label} on your Mac isn't signed in with a plan, so each reply would be billed. Run ${signIn} there.`);
      if (variant === "enterprise") return say(`${agent.label} on your Mac is signed in with ${plan ? "a work or school plan" : "an Enterprise plan"}, which may bill for each reply, so ${name} stopped. On your Mac, run ${halfwild}.`);
      if (variant === "on_hold") return say(`Your ${agent.label} account is on hold. See claude.ai/restricted.`);
      if (variant === "org_off") return say(`Your organization has turned off ${agent.label} Code for its plan. Ask its admin, or run ${halfwild} agent on your Mac to use a key.`);
      if (variant === "no_key") return say(`${name} has no ${bare} key yet. On your Mac, run ${halfwild} key.`);
      return say(`${provider} didn't accept the key. On your Mac, run ${halfwild} key.`);
    case "billing": return say(`Your ${bare} account is out of credit.${creditAt ? ` Add some at ${creditAt}.` : ""}`);
    case "rate_limit":
      if (variant === "plan") return say(`Your ${plan ?? agent.label} plan's limit is used up. ${about.back ? `It comes back ${timeAt(about.back, new Date(), about.zone)}. Try again then.` : "Try again later."}`);
      return say(`${provider} asked for a short break. Try again in a minute.`);
    case "busy": return say(`${provider} is having trouble right now. Try again in a minute.`);
    case "model":
      if (variant === "plan") return say(`Your ${plan ?? agent.label} plan doesn't include ${agent.model}. On your Mac, run ${plan ? `${halfwild} agent` : `${halfwild} setup --model sonnet, then ${halfwild}`}.`);
      return say(`${provider} doesn't have a model called ${agent.model}. On your Mac, run ${halfwild} agent.`);
    case "offline":
      return local ? say(`${provider} isn't running on your Mac. Open it, then try again.`)
        : say(`Your Mac couldn't reach ${inside}. Check its internet connection.`);
    case "not_installed":
      if (variant === "old") return say(`${agent.label} on your Mac is too old for this. Update it there, then try again.`);
      return say(`${agent.label} isn't on your Mac any more. On your Mac, run ${halfwild}.`);
    case "no_folder": return say(`${name} can't open its folder${agent.folder ? `, ${last(agent.folder)}` : ""}. On your Mac, run ${halfwild}.`);
    case "unsafe":
      if (variant === "account") return say(`${agent.label}'s settings on your Mac point it at another account, so ${name} stopped. On your Mac, run ${halfwild}.`);
      if (variant === "unreadable") return say(`One of ${agent.label}'s settings files on your Mac can't be read, so ${name} stopped. On your Mac, run ${halfwild}.`);
      return say(`${agent.label}'s settings on your Mac would let ${name} do more than you allowed, so it stopped. On your Mac, run ${halfwild}.`);
    case "daily_limit":
      return say(`${name} has reached today's limit of ${about.limit ?? 0} ${about.limit === 1 ? "reply" : "replies"}. It starts again at midnight. To change it, run ${halfwild} limit on your Mac.`);
    case "budget":
      if (variant === "plan") return say("That reply used as much of your plan as one reply may, and stopped. Ask for a smaller piece.", false);
      return say("That reply reached its 2 dollar limit and stopped. Ask for a smaller piece.", false);
    case "too_long": return say("This thread has grown too long for one reply. Start a new thread.", false);
    case "too_many_steps": return say("That took more steps than one reply allows. Ask for a smaller piece.");
    case "cut_off": return say("The reply ran too long and was cut off. Ask for something shorter.");
    case "refused": return say(`${provider} declined to answer that. Try saying it another way.`);
    case "bad_request": return say(`${provider} couldn't take that message. Try again, or say it another way.`);
    case "empty": return say("The reply came back empty. Try again.");
    default:
      if (variant === "no_answer") return say(`${agent.label} on your Mac didn't answer. Try again in a minute.`);
      if (variant === "not_built") return say(`${name} can't talk to ${agent.label} yet. On your Mac, run ${halfwild} agent to pick another.`);
      return { code: "unknown", message: "That one didn't go through. Try again.", retryable: true };
  }
}

/** Under what a reply had already said when it ran out of steps, in place of the error that would throw it away. */
export const OUT_OF_STEPS = "That's as far as this reply got before it ran out of steps. Ask for the rest, and it goes on from here.";

// MARK: Status lines

/** A status line: its words, and the name the app shows when the steps are opened. */
export type Step = { type: "step"; words: string; tool?: string };
const step = (words: string, tool?: string): Step => ({ type: "step", words, ...(tool ? { tool } : {}) });

/** A name from someone's folder or settings, made safe for one short line. */
const short = (name: string) => cut(name.replace(/[\u0000-\u001f\u007f]+/g, " ").trim(), 40);

/** What an agent is doing, said the same way whichever agent it is. */
export const steps = {
  search: () => step("Searching the web", "Web search"),
  page: () => step("Reading a page", "Web page"),
  files: () => step("Looking through files", "Files"),
  edit: () => step("Editing a file", "Files"),
  command: () => step("Running a command", "Commands"),
  skill: (name = "") => step(short(name) ? `Using the ${short(name)} skill` : "Using a skill", "Skills"),
  helper: () => step("Handing part of it to a helper", "Helper"),
  /** Another tool server, by its name: "linear" reads "Using Linear". */
  server: (name: string) => {
    const title = short(name).replace(/^./, (c) => c.toUpperCase());
    return title ? step(`Using ${title}`, title) : step("Working");
  },
  /** One of Halfwild's own tools. */
  halfwild: (tool: AgentTool) => step(tool.status, tool.group),
  retry: () => step("Trying again"),
  working: () => step("Working"),
};
