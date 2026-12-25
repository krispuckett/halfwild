// Practice replies: free testing with no key, no account and no cost.
// CONTRACT.md sections: Send a message: the stream (the fake model, under its rules), and Connect.
//
// Turn it on with HALFWILD_MODEL=fake, or "agent": {"id": "fake"} in config.json. Every turn then gets
// a scripted reply through the same interface as any agent, so the rest of the server (cards,
// errors, Stop, the daily limit, pushes) runs exactly as it does with a real one.
//
// What it says back: the words it got, the message or the words they reply to, how many photos and
// the words read off them, the file names and what each became for the agent, and a voice memo's
// transcript (or that it had none), all from what the server saved. Words in the message steer it:
//   list, checklist, steps   a checklist card
//   choice, choose, pick     a choice card
//   search                   a "Searching the web" step first
//   slow                     a long reply, streamed slowly (for trying Stop and a second send)
//   name this thread ...     ends with those words as the thread's name, the way an agent's first reply may
//   earlier                  says back the messages it was given from before this one
//   remind me to ...         adds a to-do through Halfwild's own to-do tool, read from the words:
//                            "in 5 minutes", "in 2 hours", "tomorrow", "at 3pm", "tomorrow at 9:30am"
//   rename ... to ...        gives the to-do with those words new ones: "rename the dentist one to Call the vet"
//   let go of ...            takes the to-do with those words off the list: "let go of the dentist one"
//   fail:<code>              any code from CONTRACT.md, Connect: fail:auth, fail:billing, fail:busy,
//                            fail:model...; fail:empty sends no words; fail:crash throws
//
// Connecting goes wrong on purpose with HALFWILD_FAKE_CONNECT in the server's environment, or
// "fakeConnect" in config.json, which is read fresh so it can change while the server runs.
// Several go together with commas:
//   agent:<code>             the free check fails with that code
//   hello:<code>             the check passes and the hello fails
//   slow, slow:<seconds>     that long before the hello's first word (70 seconds when left out)
//   checking:<seconds>       the check takes that long
//   expired                  a new one time code has already run out (connect.ts)
//   drop                     the first try with each code loses its connection before `hello` (connect.ts)

import { randomUUID } from "node:crypto";
import { loadConfig, type AgentSettings } from "../config.ts";
import { AgentError, CODES, onStop, type Agent, type AgentEvent, type Code, type Turn } from "./agent.ts";
import { steps } from "./words.ts";
import { seconds } from "../media.ts";
import { Zone, zoneFrom } from "../zone.ts";
import { cut } from "../store.ts";

/** What connecting should do on purpose: `{agent: "auth"}`, `{slow: "70"}`. Empty most of the time. */
export function fakeConnect(): Record<string, string> {
  let asked = process.env.HALFWILD_FAKE_CONNECT;
  if (!asked) { try { asked = loadConfig().fakeConnect; } catch { /* no config.json, as in some tests */ } }
  const out: Record<string, string> = {};
  for (const part of String(asked ?? "").split(",")) {
    const [name, value = ""] = part.trim().split(":");
    if (name) out[name] = value;
  }
  return out;
}

const codeFrom = (word: string): Code => ((CODES as readonly string[]).includes(word) ? (word as Code) : "unknown");

/** Waits, or stops waiting early when the turn is stopped. */
function pause(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal.aborted) return resolve();
    const done = () => { clearTimeout(timer); over(); resolve(); };
    const timer = setTimeout(done, ms);
    const over = onStop(signal, done);
  });
}

const AS: Record<string, string> = { pdf: "a PDF", text: "text", image: "a picture", other: "its name only" };

/** Whether the words ask for the long, slow reply. "Plan a slow Saturday" (the app suggests it) doesn't. */
const isSlow = (text: string) => /(?<!\ban? )\bslow\b|\bslow reply\b/i.test(text);

/** The reply's words, before streaming: what came in, said back. */
export function fakeReply(message: Turn["message"], history: Turn["history"] = []): string {
  const text = message.memo ? "" : message.text.trim();
  const lines: string[] = ["These are practice replies, free, with no AI behind them."];
  if (text) lines.push(`You said: "${cut(text, 300) === text ? text : cut(text, 300) + "..."}"`);
  const { quote } = message;
  if (quote) lines.push(`${quote.passage ? "You asked about these words of" : "You replied to"} ${quote.role === "agent" ? "mine" : "your own"}: "${quote.excerpt}"`);
  const images = message.images.length;
  if (images) lines.push(`You sent ${images} photo${images === 1 ? "" : "s"}.`);
  const read = message.images.map((i) => i.words).filter(Boolean);
  if (read.length) lines.push(`Words read off them: ${read.join(" / ")}`);
  if (message.files.length) lines.push(`Files: ${message.files.map((f) => `${f.name} (as ${AS[f.kind]})`).join(", ")}.`);
  if (message.memo) {
    const { transcript, seconds: length } = message.memo;
    lines.push(transcript
      ? `Voice memo, ${seconds(length)}: "${transcript}"`
      : `Voice memo, ${seconds(length)}, with no words. I can't hear audio, so type it or try again.`);
  }
  if (/\bearlier\b/i.test(text)) {
    lines.push(history.length ? `Before this: ${history.map((m) => `${m.role === "person" ? "you" : "me"}, "${cut(m.text.split("\n")[0], 60)}"`).join("; ")}.` : "Nothing came before this.");
  }
  if (isSlow(text)) {
    for (let i = 1; i <= 8; i++) lines.push(`Line ${i} of a long, slow reply, so there's time to press Stop.`);
  }
  let reply = lines.join("\n\n");
  if (/\b(list|checklist|steps)\b/i.test(text)) {
    reply += '\n\n```card\n{"type": "checklist", "title": "Three things to do", "items": ["First thing", "Second thing", "Third thing"]}\n```';
  } else if (/\b(choice|choose|pick)\b/i.test(text)) {
    reply += '\n\n```card\n{"type": "choice", "question": "Which one?", "options": ["One", "Two", "Three"]}\n```';
  }
  const name = text.match(/\bname (?:this|the) thread (.+)/i)?.[1];
  if (name) reply += `\n\n\`\`\`card\n${JSON.stringify({ type: "name", name })}\n\`\`\``;
  return reply;
}

/** The first words on a new phone, from what setup wrote in persona.md: the person's name and their line. */
export function fakeHello(instructions: string): string {
  const you = instructions.match(/^You are .+?, (.+?)'s personal agent/m)?.[1];
  const about = instructions.match(/^What .+? told you about themselves: (.+)$/m)?.[1]?.trim();
  const known = you && you !== "friend" ? `Hi ${you}, I'm here.` : "Hi, I'm here.";
  return `${known}${about ? ` You told me this about yourself: "${about}". I'll keep it in mind.` : ""} These are practice replies, free, until you connect an agent. What's first today?`;
}

/**
 * The to-do in "remind me to call the dentist tomorrow at 9": its words, and a due time when the
 * words give one (in N minutes or hours, tomorrow, at a time), on the clock in `zone`. Nil without "remind me".
 */
export function fakeTodo(text: string, now = new Date(), zone = new Zone()): { title: string; due?: string } | null {
  const asked = text.match(/\bremind me (?:to |about )?(.+)/i);
  if (!asked) return null;
  let rest = asked[1];
  let due: Date | undefined;
  const take = (pattern: RegExp) => {
    const found = rest.match(pattern);
    if (found) rest = rest.replace(pattern, " ");
    return found;
  };
  const after = take(/\bin (\d+) (minute|hour)s?\b/i);
  const tomorrow = take(/\btomorrow\b/i);
  const clock = take(/\bat (\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b/i);
  if (after) {
    due = new Date(now.getTime() + Number(after[1]) * (after[2].toLowerCase() === "hour" ? 3_600_000 : 60_000));
  } else if (tomorrow || clock) {
    let hour = 9;
    if (clock) {
      hour = Number(clock[1]) % 12;
      if (clock[3]?.toLowerCase() === "pm" || (!clock[3] && hour < 7)) hour += 12;
    }
    const on = (days: number) => zone.on(now, days, hour, Number(clock?.[2] ?? 0));
    due = on(tomorrow ? 1 : 0);
    if (clock && !tomorrow && due <= now) due = on(1);
  }
  const words = rest.replace(/\s+/g, " ").replace(/^[\s,]+|[\s,.!?]+$/g, "");
  const title = words ? words[0].toUpperCase() + words.slice(1) : "Something you asked about";
  return { title, ...(due ? { due: zone.iso(due) } : {}) };
}

/** The change asked for in "rename the dentist one to Call the vet" or "let go of the dentist one", as the to-do tool it needs. Nil without either. */
export function fakeChange(text: string): { tool: string; words: string; title?: string } | null {
  const words = (said: string) => said.replace(/^(the|my)\s+/i, "").replace(/[\s,.!?]+$/, "").replace(/\s+(one|to-?do)$/i, "");
  const rename = text.match(/\brename (.+?) to (.+)/i);
  if (rename) return { tool: "todo_rename", words: words(rename[1]), title: rename[2].trim() };
  const letgo = text.match(/\blet go of (.+)/i);
  return letgo ? { tool: "todo_letgo", words: words(letgo[1]) } : null;
}

/** Between two words of a slow reply. The tests make it short with HALFWILD_PACE. */
const slowly = () => Math.min(60, Number(process.env.HALFWILD_PACE) || 60);

async function* spoken(words: string, ms: number, signal: AbortSignal): AsyncGenerator<AgentEvent> {
  for (const text of words.match(/\S+\s*/g) ?? []) {
    if (signal.aborted) return; // ends quietly, the way a stopped turn can
    yield { type: "text", text };
    await pause(ms, signal);
  }
}

async function* answer(turn: Turn): AsyncGenerator<AgentEvent> {
  const { signal } = turn;
  const { text } = turn.message;
  yield { type: "session", id: turn.session ?? "fake-" + randomUUID() };
  await pause(150, signal);

  if (turn.purpose !== "reply") {
    const asked = fakeConnect();
    if ("slow" in asked) await pause((Number(asked.slow) || 70) * 1000, signal);
    if (asked.hello) throw new AgentError(codeFrom(asked.hello), "failed on purpose (HALFWILD_FAKE_CONNECT)");
    yield* spoken(fakeHello(turn.instructions), 40, signal);
    return;
  }

  const fail = text.match(/\bfail:([a-z_]+)/i)?.[1]?.toLowerCase();
  if (fail === "crash") throw new Error("The fake model crashed, as asked.");
  if (fail === "empty") return;
  if (fail) throw new AgentError(codeFrom(fail), "failed on purpose, as asked");

  if (/\bsearch\b/i.test(text)) {
    yield steps.search();
    await pause(400, signal);
  }

  // "remind me", "rename" and "let go of": the to-do tools, and what they answered said back.
  let answered = "";
  const use = async function* (name: string, args: (list: string) => object | undefined) {
    const tool = turn.tools.find((t) => t.name === name);
    if (!tool || signal.aborted) return;
    const given = args(turn.tools.find((t) => t.name === "todo_list")?.run({}) ?? "");
    yield steps.halfwild(tool);
    answered = given ? tool.run(given) : "No to-do has those words.";
    await pause(150, signal);
  };
  const todo = fakeTodo(text, new Date(), zoneFrom(turn.timeZone));
  const change = todo ? null : fakeChange(text);
  if (todo) yield* use("todo_add", () => todo);
  if (change) {
    yield* use(change.tool, (list) => {
      const id = list.split("\n").find((line) => line.toLowerCase().includes(change.words.toLowerCase()))?.split(":")[0];
      return id ? { id, ...(change.title ? { title: change.title } : {}) } : undefined;
    });
  }

  // Its words alone: the to-do's id and machine date after them are for a model to read.
  answered = answered.replace(/ t-[0-9a-f]+: .*$/s, "");
  const reply = fakeReply(turn.message, turn.history) + (answered ? `\n\nThe to-do tool said: ${answered}` : "");
  yield* spoken(reply, isSlow(text) ? slowly() : 15, signal);
}

export function fake(_settings: AgentSettings): Agent {
  return {
    id: "fake",
    label: "Practice replies",
    model: "fake",
    billing: "free, no API key used",
    who: { provider: "The practice agent" },
    can: { images: true, pdfs: true, web: true, tools: true },
    async check(signal) {
      const asked = fakeConnect();
      await pause("checking" in asked ? (Number(asked.checking) || 5) * 1000 : 100, signal);
      return asked.agent ? { ok: false, code: codeFrom(asked.agent), detail: "failed on purpose (HALFWILD_FAKE_CONNECT)" } : { ok: true };
    },
    run: answer,
  };
}
