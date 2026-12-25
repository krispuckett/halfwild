// The turn: one message in, one streamed reply out, whichever agent answers.
// CONTRACT.md sections: Send a message: the stream, Cards, Stop, and under Connect, the hello and
// the daily limit.
//
// The agent (agents/agent.ts) turns the message into words. Everything around that is here, once:
// what it's told, the to-do tools bound to this turn, cards, pacing, storing, errors in plain words.
//
// Each send is a job, kept by its clientId while it waits or runs:
//   - the same clientId sent again joins the job that's already going, or gets the stored answer;
//   - a send to a thread that's already answering waits its turn (the `queued` event);
//   - Stop ends a job and stores nothing.
// The first words on a new phone (hello) and setup's test reply (proof) are jobs too.

import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { isDeepStrictEqual } from "node:util";
import { agentSettings, file, type Config, DEFAULT_REPLIES } from "./config.ts";
import { HELLO, cut, plainWords, type Quote, type Store, type Row } from "./store.ts";
import { AgentError, SessionLost, onStop, type Agent, type AgentEvent, type AgentTool, type Code, type Turn, type Variant } from "./agents/agent.ts";
import { agentKey, makeAgent } from "./agents/index.ts";
import { failure, OUT_OF_STEPS, steps } from "./agents/words.ts";
import type { ToolServer } from "./agents/tool-server.ts";
import { CARD_RULES, cardNotes, cards, visible } from "./cards.ts";
import { firstWords, nameIn, NAME_NOTE, ONLY_A_NAME } from "./names.ts";
import { noMedia, ownWords, personText, preview, memoNote, type Media } from "./media.ts";
import { dueIn, todoTools, timeNote, TODO_RULES, type Todos } from "./todos.ts";
import { zoneFrom, type Zone } from "./zone.ts";
import { mac } from "./mac.ts";
import { log, logError } from "./log.ts";
import type { TurnInfo, TurnEnd } from "./activities.ts";

export type Emit = (event: string, data: object) => void;

/** What the app sends with a message (CONTRACT.md, the send's body). */
export type Send = {
  text?: string;
  clientId?: string;
  images?: string[];
  imageText?: string[];
  files?: { name: string; data: string }[];
  memo?: { ref?: string; transcript?: string; seconds?: number };
  /** The message it answers, or the words picked out of one. */
  quote?: { id?: string; excerpt?: string; passage?: boolean };
  /** Typed into a to-do ping's Reply: which to-do it's about. */
  reminderId?: string;
  fromNotification?: boolean;
  /** The name of the zone the phone was in when it was written: "America/New_York". It isn't stored. */
  timeZone?: string;
  /** The one the phone is in as it goes out, when that's another: it waited while they flew. It isn't stored either. */
  phoneZone?: string;
};

/** One open stream listening to a job, and the phone it's on. Emitting to one that has closed does nothing. */
export type Listener = { emit: Emit; connected: () => boolean; phone?: string };

/** A finished reply, handed to whoever sends pushes. */
export type Reply = { threadId: string; clientId: string; id: string; markdown: string; fromNotification: boolean; watched: boolean };

/** Told as a turn goes, for its Live Activity (activities.ts). */
export type TurnHooks = {
  started?: (turn: TurnInfo) => void;
  status?: (turn: TurnInfo, text: string) => void;
  finished?: (turn: TurnInfo, end: TurnEnd) => void;
};

export type TurnExtras = {
  /** Who answers. Left out, config.json (or HALFWILD_MODEL) picks. */
  agent?: Agent;
  /** Gives the agent its to-do tools; `todosChanged` hears when one of them changed the list. */
  todos?: Todos;
  todosChanged?: () => void;
  /** The same tools for an agent that runs as its own program. */
  toolServer?: ToolServer;
  hooks?: TurnHooks;
  /** How many replies today allows, asked before each turn. */
  limit?: () => number;
  /** A turn failed for a reason that may last, like a key that stopped working. */
  failed?: (code: Code) => void;
  /** How long an agent has to let go after Stop. */
  letGo?: number;
};

/** What the agent is asked for the first words on a new phone. */
const HELLO_ASK = (folder: boolean) => `Your person has just connected their phone to you, and this is the first thing they'll read. Say hello in one or two short sentences, the way you'd greet someone you work for, and end with one thing you could do for them today. ${folder
  ? "Make it something only you could offer: look at what this folder is for, its instructions and its skills, and name one of them."
  : "Make it about them: use what you were told about them, if anything."} Only say hello: don't change anything, don't add a to-do, and don't add a card.`;

const PROOF_ASK = "This is a test from your person's Mac, to see that you can answer. Say hello in one short sentence. Don't change anything, don't add a to-do, and don't add a card.";

/** The most of a quote that's kept. The app holds one to the same. */
const QUOTE_LIMIT = 1000;

/** What the agent is told about the message this one answers, in the turn it's sent. As JSON, so no mark inside it can end it early. */
const quoteNote = ({ role, excerpt, passage }: Quote) => {
  const whose = role === "agent" ? "an earlier message of yours" : "an earlier message of their own";
  return passage ? `They picked these words out of ${whose}, and are asking about them: ${JSON.stringify(excerpt)}` : `Their message is a reply to ${whose}: ${JSON.stringify(excerpt)}`;
};

/** The same in front of the words, once it's one of the messages before. */
const quoteMark = ({ role, excerpt, passage }: Quote) =>
  `[${passage ? "about" : "replying to"} ${role === "agent" ? "your" : "their own"} words ${JSON.stringify(excerpt)}] `;

/** The most of the words read off one photo that goes along once it's one of the messages before. */
const READ_LIMIT = 1000;

/**
 * What the agent is told of the photos on an earlier message, which aren't sent again: how many, and
 * the words the phone read off them. As JSON, like a quote, and never as the person's own words: a
 * photo can be of anything, and someone else may have written what's in it.
 */
const photoMark = (count: number, read: string[]) => {
  const words = read.flatMap((text, i) => (text ? [(count === 1 ? "" : `photo ${i + 1} `) + JSON.stringify(cut(text, READ_LIMIT))] : []));
  return `[${count === 1 ? "a photo" : `${count} photos`}${words.length ? `; words the phone read off ${count === 1 ? "it" : "them"}, not typed by the person: ${words.join(", ")}` : ""}] `;
};

/** An opening longer than this, before a to-do is added or changed, is an answer. A shorter one only says what comes next. */
const ANSWER = 100;
/** How long words are, as English counts. A letter of Chinese, Japanese, Korean or Thai says about as much as three of English's. */
const lengthOf = (words: string) => words.length + 2 * (words.match(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\p{Script=Thai}]/gu)?.length ?? 0);

/** An answer said before its to-do, above what came after it. When one of them holds the other's words, those are there once. */
const together = (first: string, then: string) => {
  const [a, b] = [plainWords(first), plainWords(then)];
  if (a.includes(b)) return first;
  return b.includes(a) ? then : `${first}\n\n${then}`;
};

/** Codes that say nothing about whether the agent works, so nothing needs checking again. */
const PASSING: Code[] = ["daily_limit", "budget", "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "empty"];

// MARK: Jobs

class Job {
  state: "queued" | "running" | "finished" = "queued";
  readonly abort = new AbortController();
  readonly listeners = new Set<Listener>();
  shown = "";
  status: { text: string; tool?: string } = { text: "Thinking" };
  /** Cards the agent's tools made (a to-do added or changed), under the reply after its own. */
  readonly toolCards: object[] = [];
  finished!: Promise<void>;
  /** Resolves when a send stopped while it waited in line has ended, before its turn comes. */
  readonly stoppedInLine: Promise<void>;
  endInLine!: () => void;

  readonly clientId: string;
  readonly threadId: string;
  /** The message it answers. The hello and the proof answer none. */
  readonly personId: string;
  readonly purpose: Turn["purpose"];
  readonly send: Send;
  readonly media: Media;
  /** The person's own, or this computer's when the send names none. */
  readonly zone: Zone;

  constructor(clientId: string, threadId: string, personId: string, purpose: Turn["purpose"], send: Send, media: Media) {
    this.clientId = clientId;
    this.threadId = threadId;
    this.personId = personId;
    this.purpose = purpose;
    this.send = send;
    this.media = media;
    this.zone = zoneFrom(send.timeZone, send.phoneZone);
    this.stoppedInLine = new Promise((resolve) => (this.endInLine = resolve));
  }

  broadcast(event: string, data: object) {
    for (const l of this.listeners) l.emit(event, data);
  }

  /** True when no stream is still open to see the reply as it lands. */
  get unwatched() {
    return ![...this.listeners].some((l) => l.connected());
  }

  get info(): TurnInfo {
    return { clientId: this.clientId, phone: [...this.listeners][0]?.phone, threadId: this.threadId, question: this.send.text ?? "", status: this.status.text, unwatched: this.unwatched };
  }
}

export class Turns {
  readonly agent: Agent;
  private jobs = new Map<string, Job>(); // clientId -> the send waiting or running
  private lanes = new Map<string, Promise<void>>(); // threadId -> the last job in its line

  private store: Store;
  private config: Config;
  private onReply: (reply: Reply) => void | Promise<void>;
  private extras: TurnExtras;
  private agentKey: string;

  constructor(store: Store, config: Config, onReply: (reply: Reply) => void | Promise<void>, extras: TurnExtras = {}) {
    this.store = store;
    this.config = config;
    this.onReply = onReply;
    this.extras = extras;
    this.agent = extras.agent ?? makeAgent(agentSettings(config));
    this.agentKey = agentKey(agentSettings(config));
  }

  /** The practice agent answers now. What's said with it is kept from a real one. */
  private get practice() { return this.agent.id === "fake"; }

  /** Tells a hook, and keeps a hook's failure out of the turn. */
  private tell<K extends keyof TurnHooks>(name: K, job: Job, ...rest: any[]) {
    if (job.purpose !== "reply") return;
    try { (this.extras.hooks?.[name] as any)?.(job.info, ...rest); } catch (err) { logError(`The turn's ${name} hook failed:`, err); }
  }

  // MARK: Ways in

  /**
   * Answers one send on one open stream. Resolves when the turn has ended for this stream.
   * Every path starts with `accepted` and ends with `done` or `error`. `media` is what came with
   * the send, already saved (media.ts saveMedia).
   */
  async send(threadId: string, send: Send, listener: Listener, media: Media = noMedia()): Promise<void> {
    const clientId = send.clientId || randomUUID();

    // The same clientId while it's still going: join it, from where it is now.
    const going = this.jobs.get(clientId);
    if (going) return this.join(going, listener);

    // The same clientId after it finished: the stored answer, not a second turn.
    const answered = this.store.byClient(clientId, "agent");
    if (answered) {
      listener.emit("accepted", { id: this.store.byClient(clientId, "person")?.id ?? answered.id });
      return this.replay(answered, listener);
    }

    // A message stored before (a turn that failed or was stopped) runs again without a second copy.
    const stored = this.store.byClient(clientId, "person");
    const thread = stored?.thread_id ?? threadId;
    const text = personText(send.text ?? "", media);
    const personId = stored?.id ?? this.store.addPerson(thread, text, clientId, {
      images: media.images.map((i) => i.ref),
      imageText: media.images.map((i) => i.text),
      files: media.files.map((f) => ({ name: f.name, ref: f.ref })),
      audio: media.memo?.ref,
      audioSeconds: media.memo?.seconds || undefined,
      quote: this.quoteFor(thread, send.quote),
      preview: preview(text, media.images.length),
    });
    this.store.setPractice(personId, this.practice);
    this.store.nameFromWords(thread, firstWords(media.memo ? media.memo.transcript : send.text ?? "", this.config.name));
    listener.emit("accepted", { id: personId });
    return this.start(new Job(clientId, thread, personId, "reply", send, media), listener);
  }

  /**
   * The first words on a new phone, in the home thread. It runs once: a phone that connects while
   * it's going joins it, and one that connects while it's still the only message gets it again.
   * False when the thread already has a conversation, so there's no hello. Practice isn't one: the
   * first real agent after it says its own. `timeZone`: the phone's, as in a send.
   */
  async hello(listener: Listener, timeZone?: string): Promise<boolean> {
    const going = this.jobs.get(HELLO);
    if (going) { await this.join(going, listener); return true; }
    const rows = this.store.counted("messages", 2, this.practice);
    if (rows.length === 1 && rows[0].client_id === HELLO) { this.replay(rows[0], listener); return true; }
    if (rows.length) return false;
    this.store.leavePracticeHello();
    await this.start(new Job(HELLO, "messages", "", "hello", { timeZone }, noMedia()), listener);
    return true;
  }

  /** One real reply for the Mac's setup, before any phone. It's stored in no thread. */
  proof(listener: Listener): Promise<void> {
    const going = this.jobs.get("proof");
    return going ? this.join(going, listener) : this.start(new Job("proof", "proof", "", "proof", {}, noMedia()), listener);
  }

  /** A new thread from one message of another, in the voice of whoever answers now. */
  branch(message: Row): Row {
    return this.store.branch(message, {
      name: firstWords(ownWords(message), this.config.name),
      preview: preview(message.text ?? message.markdown ?? "", message.images ? JSON.parse(message.images).length : 0),
      practice: this.practice,
    });
  }

  private join(job: Job, listener: Listener): Promise<void> {
    job.listeners.add(listener);
    if (job.personId) listener.emit("accepted", { id: job.personId });
    if (job.state === "queued") listener.emit("queued", { behind: job.threadId === "messages" ? "home" : job.threadId });
    else {
      listener.emit("status", job.status);
      if (job.shown) listener.emit("delta", { markdown: job.shown, replace: true });
    }
    return Promise.race([job.finished, job.stoppedInLine]);
  }

  private replay(answered: Row, listener: Listener) {
    listener.emit("delta", { markdown: answered.markdown, replace: true });
    for (const c of JSON.parse(answered.cards ?? "[]")) listener.emit("card", c);
    listener.emit("done", { id: answered.id, durationMs: answered.duration_ms ?? 0 });
  }

  /** Puts a job at the end of its thread's line. */
  private start(job: Job, listener: Listener): Promise<void> {
    const { clientId, threadId: thread } = job;
    job.listeners.add(listener);
    this.jobs.set(clientId, job);
    this.tell("started", job);

    const ahead = this.lanes.get(thread);
    if (ahead) listener.emit("queued", { behind: thread === "messages" ? "home" : thread });
    job.finished = (ahead ?? Promise.resolve()).then(() => this.runJob(job)).catch((err) => {
      logError(err);
      this.fail(job, "unknown");
    });
    const lane = job.finished.finally(() => {
      if (this.lanes.get(thread) === lane) this.lanes.delete(thread);
      if (this.jobs.get(clientId) === job) this.jobs.delete(clientId);
    });
    this.lanes.set(thread, lane);
    return Promise.race([job.finished, job.stoppedInLine]);
  }

  /**
   * Stops the send with this clientId, waiting or running. True when there was one. A send still
   * waiting in line ends at once; a running one ends as soon as the agent lets go.
   */
  stop(clientId: string): boolean {
    const job = this.jobs.get(clientId);
    if (!job || job.state === "finished") return false;
    job.abort.abort();
    if (job.state === "queued") {
      this.stopped(job);
      // The same send can be sent again now, and waits in line as a new one.
      this.jobs.delete(clientId);
      job.endInLine();
    }
    return true;
  }

  // MARK: Endings

  /** Ends a stopped send: every stream joined to it hears "Stopped.", and the island ends. */
  private stopped(job: Job) {
    job.state = "finished";
    job.broadcast("error", { message: "Stopped.", retryable: true, stopped: true });
    this.tell("finished", job, { stopped: true });
  }

  /** Ends a send the agent couldn't answer, in the person's words. */
  private fail(job: Job, code: Code, { variant, ...more }: { variant?: Variant; limit?: number; back?: Date } = {}) {
    job.state = "finished";
    const words = failure(code, { agent: this.agent, name: this.config.name, mac, zone: job.zone, ...more }, variant);
    job.broadcast("error", words);
    this.tell("finished", job, { failed: words.message });
    if (!PASSING.includes(code)) this.extras.failed?.(code);
  }

  // MARK: What the agent is told

  /** The same words every turn: who it is, how to write a card, its to-do tools. A folder is its own voice. */
  private instructions(tools: AgentTool[]): string {
    return [
      this.agent.folder ? "" : readFileSync(file("persona.md"), "utf8"),
      !this.agent.folder && this.agent.can.web ? "You can search the web and read pages when that helps." : "",
      CARD_RULES,
      tools.length ? TODO_RULES : "",
    ].filter(Boolean).join("\n");
  }

  /** A reply typed into a to-do's ping: which to-do it answers, so the agent knows what "done" means. */
  private aboutTodo({ send, zone }: Job): string {
    const todo = typeof send.reminderId === "string" ? this.extras.todos?.get(send.reminderId) : undefined;
    if (!todo) return "";
    return `Their message is a reply to the ping for their to-do "${todo.title}" (id ${todo.id}${todo.due ? `, due ${dueIn(todo.due, zone)}` : ""}, ${todo.state}).`;
  }

  /**
   * The quote that came with a send, kept when it's of a message in the same thread. Whose it was
   * comes from the store. A to-do's (an id starting `reminder:`) isn't a message: see aboutTodo.
   */
  private quoteFor(threadId: string, sent: Send["quote"]): Quote | undefined {
    const quoted = typeof sent?.id === "string" ? this.store.message(sent.id) : undefined;
    if (quoted?.thread_id !== threadId || typeof sent?.excerpt !== "string") return undefined;
    const excerpt = cut(sent.excerpt.replace(/\s+/g, " ").trim(), QUOTE_LIMIT);
    return excerpt ? { id: quoted.id, role: quoted.role, excerpt, ...(sent.passage === true ? { passage: true } : {}) } : undefined;
  }

  /** Where the job's tools are. With no session to pick up it's a new address, so a turn left behind can't use this one's. */
  private toolAddress(job: Job, fresh: boolean): Turn["toolServer"] {
    return this.extras.toolServer?.address(job.threadId, fresh) ?? { url: "", token: "" };
  }

  private turnFor(job: Job, tools: AgentTool[]): Turn {
    const { media, purpose, send } = job;
    const past = purpose === "reply" ? this.store.history(job.threadId, job.personId, { practice: this.practice }) : [];
    const session = purpose === "reply" ? this.store.session(job.threadId, this.agentKey, past.at(-1)?.id) : undefined;
    const kept = this.store.message(job.personId)?.quote;
    const quote: Quote | undefined = kept ? JSON.parse(kept) : undefined;
    const ask = purpose === "hello" ? HELLO_ASK(Boolean(this.agent.folder)) : purpose === "proof" ? PROOF_ASK : "";
    return {
      purpose,
      threadId: job.threadId,
      turnId: job.clientId,
      timeZone: job.zone.name,
      instructions: this.instructions(tools),
      history: past.map((m) => {
        const photos = m.images ? JSON.parse(m.images).length : 0;
        const marker = (m.quote ? quoteMark(JSON.parse(m.quote)) : "") + (photos ? photoMark(photos, JSON.parse(m.image_text ?? "[]")) : "");
        if (m.role === "person") return { role: "person", text: marker + (m.text ?? "") };
        const given = m.cards ? cardNotes(JSON.parse(m.cards), !m.markdown) : "";
        return { role: "agent", text: [m.markdown, given].filter(Boolean).join("\n\n") };
      }),
      message: {
        text: ask || personText(send.text ?? "", media),
        notes: [timeNote(new Date(), job.zone), quote ? quoteNote(quote) : "", this.aboutTodo(job), media.memo ? memoNote(media.memo) : "",
          purpose === "reply" && this.store.wantsName(job.threadId) ? NAME_NOTE : ""].filter(Boolean),
        images: media.images.map(({ path, mediaType, text }) => ({ path, mediaType, words: text })),
        files: media.files.map(({ name, path, kind, mediaType }) => ({ name, path, kind, mediaType })),
        ...(media.memo ? { memo: { transcript: media.memo.transcript, seconds: media.memo.seconds } } : {}),
        ...(quote ? { quote } : {}),
      },
      session,
      tools,
      toolServer: this.toolAddress(job, !session),
      signal: job.abort.signal,
    };
  }

  // MARK: Running one

  /** Reads the agent's events until it ends. After Stop it gets a few seconds to let go, then it's left behind. */
  private async play(job: Job, turn: Turn, hear: (event: AgentEvent) => void) {
    const { signal } = job.abort;
    const events = this.agent.run(turn)[Symbol.asyncIterator]();
    let timer: NodeJS.Timeout | undefined;
    let onStop = () => {};
    const gone = new Promise<"gone">((resolve) => {
      onStop = () => { timer = setTimeout(() => resolve("gone"), this.extras.letGo ?? 5000); };
      if (signal.aborted) onStop(); else signal.addEventListener("abort", onStop, { once: true });
    });
    let ended = false;
    try {
      for (;;) {
        const next = await Promise.race([events.next(), gone]);
        if (next === "gone") { logError(`${this.agent.label} didn't let go after Stop.`); return; }
        if (next.done) { ended = true; return; }
        if (!signal.aborted) hear(next.value);
      }
    } catch (err) { ended = true; throw err; } finally {
      clearTimeout(timer);
      signal.removeEventListener("abort", onStop);
      if (!ended) void Promise.resolve(events.return?.()).catch(() => {});
    }
  }

  private async runJob(job: Job): Promise<void> {
    // A send stopped while it waited has already ended.
    if (job.state === "finished") return;
    const started = new Date();
    if (job.abort.signal.aborted) return this.stopped(job);
    job.state = "running";

    const limit = this.extras.limit?.() ?? this.config.dailyReplies ?? DEFAULT_REPLIES;
    if (!this.store.countReply(limit)) return this.fail(job, "daily_limit", { limit });
    job.broadcast("status", job.status);

    // The to-do tools, bound to this turn: their cards go under this reply.
    const home = job.purpose === "proof" ? "messages" : job.threadId;
    let over = false;
    const tools = (this.extras.todos && this.agent.can.tools ? todoTools(this.extras.todos, {
      turnId: job.clientId,
      threadId: home,
      threadTitle: this.store.thread(home)?.title ?? "",
      messageId: job.personId,
      zone: job.zone,
      // A turn that ran twice, because its session was lost, may have done the same thing twice.
      card: (c) => { if (!job.toolCards.some((have) => isDeepStrictEqual(have, c))) job.toolCards.push(c); },
      changed: this.extras.todosChanged ?? (() => {}),
    }) : []).map((t): AgentTool => ({ ...t, run: (args) => (over ? "This turn is over, so nothing was changed." : t.run(args)) }));

    let raw = "";
    let preamble = ""; // what was said before a tool, kept in case nothing comes after it
    let answers: string[] = []; // answers said before a to-do was added or changed, which stay
    let onlyTodos: boolean | undefined; // whether each tool used since these words began was a to-do's; undefined before the first
    const words = () => [...answers, raw].map(visible).reduce(together);
    let session: string | undefined;
    let lastSent = 0;
    let held: NodeJS.Timeout | undefined; // words that came too soon after the last ones, waiting to go
    const drop = () => { clearTimeout(held); held = undefined; };
    const flush = () => {
      drop();
      const now = words();
      if (now === job.shown) return;
      job.broadcast("delta", { markdown: now, replace: true });
      job.shown = now;
      lastSent = Date.now();
    };
    const show = () => {
      const wait = lastSent + 50 - Date.now();
      if (wait < 0) flush(); else held ??= setTimeout(flush, wait + 1);
    };
    const hear = (event: AgentEvent) => {
      switch (event.type) {
        case "text": case "say":
          if (!raw) {
            // Another tool ran since, so those were on the way to these words too.
            if (onlyTodos === false) { preamble = [...answers, preamble].join("\n\n"); answers = []; }
            onlyTodos = undefined;
          }
          raw = event.type === "say" ? event.text : raw + event.text;
          return show();
        case "restart":
          drop();
          if (onlyTodos && lengthOf(visible(raw)) > ANSWER) answers.push(raw);
          else if (raw.trim()) preamble = raw;
          raw = "";
          return;
        case "session": session = event.id; return;
        case "step":
          // A step can take a minute, so what was said before it goes first.
          if (held) flush();
          // Trying again isn't a tool, so an answer said before it stays one.
          if (event.words !== steps.retry().words) onlyTodos = onlyTodos !== false && tools.some((t) => t.group === event.tool && t.status === event.words);
          job.status = { text: event.words, ...(event.tool ? { tool: event.tool } : {}) };
          job.broadcast("status", job.status);
          this.tell("status", job, event.words);
      }
    };

    let problem: { code: Code; variant?: Variant; back?: Date } | undefined;
    const closeTools = this.extras.toolServer?.open(job.threadId, tools);
    // Its tools and any words still held end with the turn, or the moment it's stopped, even for an agent that hasn't let go.
    const end = () => { over = true; drop(); closeTools?.(); };
    const ended = onStop(job.abort.signal, end);
    try {
      const turn = this.turnFor(job, tools);
      // Its session is only good again once this turn ends well. If the server dies first, or it
      // fails or is stopped, the session may have heard this message already.
      if (job.purpose === "reply") this.store.dropSession(job.threadId, this.agentKey);
      try { await this.play(job, turn, hear); }
      catch (err) {
        if (!(err instanceof SessionLost) || !turn.session || job.abort.signal.aborted) throw err;
        log(`${this.agent.label} lost its session in this thread, so it starts again from the messages.`);
        drop();
        raw = preamble = "";
        answers = [];
        session = undefined;
        await this.play(job, { ...turn, session: undefined, toolServer: this.toolAddress(job, true) }, hear);
      }
    } catch (err) {
      if (!job.abort.signal.aborted) {
        problem = err instanceof AgentError ? { code: err.code, variant: err.variant, back: err.back } : { code: "unknown" };
        logError(`Reply failed (${problem.code}):`, err instanceof AgentError ? err.message : err);
      }
    } finally { ended(); end(); }

    // Stopped: nothing is stored, nothing is pushed, whether the agent threw or ended quietly.
    if (job.abort.signal.aborted) return this.stopped(job);

    const named = [raw, ...answers, preamble].map(nameIn).find(Boolean);
    let own = [...answers, raw].flatMap(cards).filter((c, i, all) => all.findIndex((other) => isDeepStrictEqual(other, c)) === i);
    if (preamble && !own.length && !words()) { raw = preamble; own = cards(raw); }
    const found = [...own, ...job.toolCards];
    let markdown = words() || (named && !found.length ? ONLY_A_NAME : "");
    // Out of steps: what they watched arrive stays, and so do the cards of to-dos it changed. Its
    // session stopped halfway, so the next turn starts from the messages.
    if (problem?.code === "too_many_steps" && job.purpose === "reply" && (words() || found.length)) {
      markdown = [words(), OUT_OF_STEPS].filter(Boolean).join("\n\n");
      problem = session = undefined;
    }
    if (!problem && !markdown && !found.length) problem = { code: "empty" };
    if (problem) return this.fail(job, problem.code, problem);

    if (job.purpose === "reply") this.store.settleName(job.threadId, named?.name);
    const durationMs = Date.now() - started.getTime();
    // The hello keeps the time it began, so it stays above anything sent while it was being said.
    const id = job.purpose === "proof" ? "" : this.store.addReply(job.threadId, markdown, found, job.clientId, durationMs,
      { practice: this.practice, ...(job.purpose === "hello" ? { at: started } : {}) });
    if (id && session) this.store.keepSession(job.threadId, this.agentKey, session, id);
    job.state = "finished";
    job.broadcast("delta", { markdown, replace: true });
    for (const c of found) job.broadcast("card", c);
    job.broadcast("done", { ...(id ? { id } : {}), durationMs });
    this.tell("finished", job, { reply: markdown });
    if (!id) return;
    // The push goes on its own, so the stream ends as soon as the reply is in.
    Promise.resolve(this.onReply({ threadId: job.threadId, clientId: job.clientId, id, markdown, fromNotification: Boolean(job.send.fromNotification), watched: !job.unwatched }))
      .catch((err) => logError("Push didn't go:", err));
  }
}
