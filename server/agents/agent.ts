// What an agent is, to the rest of the server. Every agent is one module that answers this
// interface: Claude, Codex, Antigravity, a model called with a key, and the free practice one.
// CONTRACT.md sections: Send a message: the stream, and under Connect, When the agent can't answer.
//
// turn.ts does everything else, the same for all of them: the line of messages in each thread,
// joining and replaying, Stop, cards, pacing, storing, pushes. An agent only turns one message
// into words.

import type { ZodRawShape } from "zod";
import type { Access, AgentID, AgentSettings } from "../config.ts";
import type { Quote } from "../store.ts";

/** Why an agent can't answer. words.ts has the person's words for each. */
export const CODES = [
  "auth", "billing", "rate_limit", "busy", "model", "offline", "not_installed", "no_folder", "unsafe", "daily_limit",
  "budget", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "empty", "unknown",
] as const;
export type Code = (typeof CODES)[number];

/** Which of a code's sentences fits, where there's more than one. */
export type Variant =
  | "no_key"       // auth: nothing saved yet
  | "signed_out"   // auth: the program's own sign-in is gone
  | "expired"      // auth: the program's own sign-in has run out
  | "billed"       // auth: the program is signed in, and to something that bills each reply
  | "enterprise"   // auth: the program is signed in with a plan that may bill each reply
  | "on_hold"      // auth: the account itself is on hold
  | "org_off"      // auth: the organization doesn't let its plan be used this way
  | "old"          // not_installed: its program is there, and too old
  | "account"      // unsafe: its settings point at another account
  | "unreadable"   // unsafe: one of its settings files can't be read, so it could say anything
  | "plan"         // rate_limit, budget and model: replies come out of a plan, with its limits and its models
  | "no_answer"    // unknown: its program is there, and says nothing
  | "not_built";   // unknown: a module that isn't written yet

/** Thrown by an agent that can't answer. `detail` goes in the log and never to the phone. */
export class AgentError extends Error {
  readonly code: Code;
  readonly variant?: Variant;
  /** When a plan's limit starts over, when that's known. */
  readonly back?: Date;
  constructor(code: Code, detail = "", variant?: Variant, back?: Date) {
    super(detail || code);
    this.name = "AgentError";
    this.code = code;
    this.variant = variant;
    this.back = back;
  }
}

/** Thrown when `turn.session` is gone. The same turn runs again, once, with no session. */
export class SessionLost extends Error {}

/** One of Halfwild's own tools, like adding a to-do. */
export type AgentTool = {
  name: string;
  /** The status line while it runs: "Adding a to-do". */
  status: string;
  /** What the app calls it when the steps are opened: "To-dos". */
  group: string;
  description: string;
  shape: ZodRawShape;
  run: (args: any) => string;
};

export type TurnImage = { path: string; mediaType: string; words: string };
export type TurnFile = { name: string; path: string; kind: "pdf" | "text" | "image" | "other"; mediaType: string };

export type Turn = {
  /** `hello`: the first words on a new phone. `proof`: one reply for the Mac's setup, stored nowhere. */
  purpose: "reply" | "hello" | "proof";
  threadId: string;
  /** The send's clientId: the same again when a turn is retried. */
  turnId: string;
  /** The person's time zone by name, "America/New_York"; this computer's when left out. The time there is in `notes`, and the to-do tools go by it already. */
  timeZone?: string;
  /** For the system or developer slot, and the same words every turn: the voice (left out for an agent in its own folder), cards, to-dos. */
  instructions: string;
  /** The conversation strictly before this message, oldest first. Use it all when there's no session. */
  history: { role: "person" | "agent"; text: string }[];
  message: {
    text: string;
    /** True now and not worth remembering: the time where they are, which message or to-do this answers, that this was a voice memo. */
    notes: string[];
    images: TurnImage[];
    files: TurnFile[];
    memo?: { transcript: string; seconds: number };
    /** The message this one answers. It's in `notes` too, in words. */
    quote?: Quote;
  };
  /** Your own id from the last turn's `session` event, when nothing has happened in the thread since. */
  session?: string;
  /** Halfwild's tools, to run directly. They stop working when the turn ends or is stopped. */
  tools: AgentTool[];
  /** The same tools over MCP, for an agent that runs as its own program (tool-server.ts). A turn with no `session` has a new token, so give it to the session you start. */
  toolServer: { url: string; token: string };
  /** For an agent in a folder: where to run, with links already followed. Use this one, since a link can change after it was checked. */
  folder?: string;
  /**
   * Stop (listen with onStop). Let go within 5 seconds: after that the turn ends without you. A
   * program that doesn't let go has to be ended (rpc.ts endUnless), or it goes on working.
   */
  signal: AbortSignal;
};

export type AgentEvent =
  | { type: "text"; text: string }                 // add this to the reply
  | { type: "say"; text: string }                  // this is the whole reply so far
  | { type: "restart" }                            // what came before was a preamble to a tool; the reply starts again (turn.ts keeps one that was an answer)
  | { type: "step"; words: string; tool?: string } // a status line (words.ts has the shared ones)
  | { type: "session"; id: string };               // resume with this next time

/** What it can take and do. Read each time it's needed, so an agent may change its mind after a check. */
export type Can = { images: boolean; pdfs: boolean; web: boolean; tools: boolean };

/** `signInEnds` is for a program that says when its sign-in runs out. */
export type Check = { ok: true; signInEnds?: Date } | { ok: false; code: Code; detail?: string; variant?: Variant };

/** The names the error words use. */
export type Who = {
  /** Whose key, bill and outage it is: "OpenAI". For a model on this Mac, its app: "Ollama". */
  provider: string;
  /** Where credit is added: "platform.openai.com". */
  creditAt?: string;
  /** The command that signs its program in: "agy login". */
  signIn?: string;
  /** The plan's name, when it isn't the agent's own: "ChatGPT". */
  plan?: string;
  /** The model runs on this Mac. */
  local?: boolean;
};

export interface Agent {
  readonly id: AgentID;
  /** Its name for a person: "Codex". */
  readonly label: string;
  readonly model: string;
  /** Who pays, for the line that names the model: "each reply bills your Anthropic key". */
  readonly billing: string;
  /** For one that can answer on a plan or on a key: which, by its name in config.json. */
  readonly auth?: "plan" | "chatgpt" | "key";
  readonly who: Who;
  readonly can: Can;
  /** Only for an agent in a folder: its full path, and what it may do there. */
  readonly folder?: string;
  readonly access?: Access;
  /** Whether it could answer right now. Always free: never a model turn. The signal is its 20 seconds; `folder` is as in a turn. */
  check(signal: AbortSignal, folder?: string): Promise<Check>;
  /**
   * Answers one message. Ending means done. Throwing AgentError means it failed; any other error
   * reads as `unknown`. Once `turn.signal` is aborted it was stopped, however it ends.
   */
  run(turn: Turn): AsyncIterable<AgentEvent>;
  /** Lets go of anything it keeps running, when the server stops. */
  close?(): void;
}

/**
 * Calls `stop` when the turn is stopped, or right now if it already was: Stop can come before an
 * agent starts to listen. Call the answer when the turn is over.
 */
export function onStop(signal: AbortSignal, stop: () => void): () => void {
  if (signal.aborted) { stop(); return () => {}; }
  signal.addEventListener("abort", stop, { once: true });
  return () => signal.removeEventListener("abort", stop);
}

/** Stands in for a module that isn't written yet: it says so, and never answers. */
export function notBuilt(settings: AgentSettings, label: string, who: Who): Agent {
  const problem = { code: "unknown" as const, detail: `${label}: not built yet`, variant: "not_built" as const };
  return {
    id: settings.id, label, model: settings.model ?? "none", billing: "not built yet", who,
    can: { images: false, pdfs: false, web: false, tools: false },
    ...(settings.folder ? { folder: settings.folder, access: settings.access ?? "look" } : {}),
    check: async () => ({ ok: false, ...problem }),
    async *run() { throw new AgentError(problem.code, problem.detail, problem.variant); },
  };
}
