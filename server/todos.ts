// To-dos: the agent keeps its person's to-do list, in SQLite (data.db), with a ping at each one's
// time. CONTRACT.md sections: To-dos, and under Pushes the AGENT_REMINDER alert and the
// `reminders` wake.
//
// A to-do comes up at a time, or on a day (a bare date, pinged at 9 in the morning where its person is). Places and
// "at your desk" aren't kept here, and neither is the Reminders Inbox drop box.
//
// Three ways in:
//   - the app's calls (server.ts routes them here): typed to-dos, Done, Later, Let go, edits;
//   - the model's tools (todoTools), so the agent adds, lists, completes, moves, renames and lets go
//     of to-dos in conversation, each change shown as a card in the reply;
//   - the ping clock (startPings), which reads the table every 15 seconds, so a restart loses nothing.
// Times are read in the zone the phone names, or this computer's when it names none (zone.ts), and
// kept as one moment, written on this computer's clock.

import { DatabaseSync } from "node:sqlite";
import { createHash, randomUUID } from "node:crypto";
import { z } from "zod";
import type { AgentTool } from "./agents/agent.ts";
import { logError } from "./log.ts";
import { cut } from "./store.ts";
import { brief } from "./apns.ts";
import { Zone } from "./zone.ts";

type Row = Record<string, any>;

/** A call the app made that can't be done, with words for the person. */
export class TodoError extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

/** A typed to-do's id: "t-" and the first 12 hex digits of the SHA-1 of its clientId, as the phone works it out. */
export const typedId = (clientId: string) => "t-" + createHash("sha1").update(clientId).digest("hex").slice(0, 12);

// MARK: Time

/** A moment on this computer's clock, the one way a time is kept: "2026-11-12T09:00:00-07:00". */
export const localISO = (date: Date): string => new Zone().iso(date);

/** The hour a to-do on a bare date pings. */
const DAY_PING_HOUR = 9;

/**
 * A due as the app or the model writes it: a date and time with or without an offset (without
 * one it's the time in `zone`), or a bare date for the whole day, which pings by the clock where the
 * phone is now. Answers what's stored and when it pings.
 */
export function readDue(due: string, zone = new Zone()): { due: string; pingAt: Date } {
  const raw = due.trim();
  const day = raw.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (day) {
    const pingAt = new Date(Date.UTC(Number(day[1]), Number(day[2]) - 1, Number(day[3]), DAY_PING_HOUR));
    if (!Number.isNaN(pingAt.getTime())) {
      const nine = zone.now.moment(pingAt);
      // Asked for ahead of 9, and sent after a flight on past it: it pings at once.
      const missed = nine.getTime() <= Date.now() && zone.moment(pingAt).getTime() > Date.now();
      return { due: raw, pingAt: missed ? new Date(Date.now() + 1000) : nine };
    }
  }
  const time = raw.match(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?$/);
  if (time) {
    const at = new Date(time[1] ? raw : raw + "Z");
    if (!Number.isNaN(at.getTime())) {
      const pingAt = time[1] ? at : zone.moment(at, new Date());
      return { due: localISO(pingAt), pingAt };
    }
  }
  throw new TodoError(400, "The time on that to-do isn't one the server can read.");
}

/** A moment from the app: only a time is kept here. */
function readMoment(moment: any, zone?: Zone): { due: string; pingAt: Date } {
  if (moment?.kind !== "time" || typeof moment.at !== "string") {
    throw new TodoError(400, "This server keeps to-dos by time only, not by place or desk.");
  }
  return readDue(moment.at, zone);
}

/** A due as the agent reads it: a time on the person's clock, or the day as it is. */
export const dueIn = (due: string, zone: Zone) => (due.length > 10 ? zone.iso(new Date(due)) : due);

/**
 * The next moments a to-do can move to, soonest first. Later on a notification takes the first. They're
 * on this computer's clock: nobody says where they are when a ping goes, and where they were when it
 * was set may be a trip that's over. The phone tells by their offset, and works them out on its own:
 * ReminderLater in app/Agent/Brain/Models.swift has these words and hours too, so change both.
 */
export function laterChoices(now = new Date()): { label: string; moment: { kind: "time"; at: string } }[] {
  const zone = new Zone();
  const at = (date: Date) => ({ kind: "time" as const, at: zone.iso(date) });
  const choices = [];
  const five = 5 * 60_000;
  // Its minutes are the same in every zone, rounded up to a five.
  const hour = new Date(Math.ceil((Math.floor(now.getTime() / 60_000) * 60_000 + 60 * 60_000) / five) * five);
  choices.push({ label: "In an hour", moment: at(hour) });
  const today = zone.wall(now);
  if (today.getUTCHours() < 16) choices.push({ label: "This evening", moment: at(zone.on(now, 0, 18)) });
  choices.push({ label: "Tomorrow morning", moment: at(zone.on(now, 1, 9)) });
  const weekday = today.getUTCDay(); // 0 is Sunday
  if (weekday >= 1 && weekday <= 4) choices.push({ label: "This weekend", moment: at(zone.on(now, 6 - weekday, 10)) });
  else choices.push({ label: "Next week", moment: at(zone.on(now, weekday === 0 ? 1 : 8 - weekday, 9)) });
  return choices;
}

/**
 * The moment the app's Later asks for, or an hour from now when that has passed: a ping holds its
 * choices from when it went, and Later may be pressed, or reach this server, hours after.
 */
export function stillAhead(moment: any, now = new Date(), zone = new Zone()): any {
  return readMoment(moment, zone).pingAt > now ? moment : laterChoices(now)[0].moment;
}

// MARK: The list

/** The most of a to-do's words that's kept. */
const TITLE_LIMIT = 300;

/** What a reminder-update card does to a to-do. */
export type Action = "complete" | "move" | "rename" | "letgo";

/**
 * What a change can touch, saved before and after so a card's Undo and Redo can put it back. Each
 * group goes back together, and only when the change touched it, which its first field says: undoing
 * a rename never opens a to-do that was done since. The same day in another zone pings at another moment,
 * so a due is touched by that too.
 */
const GROUPS = [["title"], ["state", "done_at"], ["due", "ping_at", "pinged"]];
const SNAPSHOT = GROUPS.flat();
const touched = (before: Row, after: Row) => GROUPS.filter(([first]) => before[first] !== after[first] || (first === "due" && before.ping_at !== after.ping_at));

export class Todos {
  db: DatabaseSync;

  constructor(db: DatabaseSync) {
    this.db = db;
    db.exec(`
      create table if not exists todos (id text primary key, client_id text, title text not null, state text not null,
        due text, ping_at text, pinged integer not null default 0, notes text, next_step text, why text,
        thread_id text, origin text, created_at text not null, done_at text);
      create table if not exists todo_changes (key text primary key, todo_id text, before text, after text, undone integer not null default 0);
    `);
  }

  /** Any to-do kept under that id, one that was taken back too. */
  private kept(id: string): Row | undefined {
    return this.db.prepare(`select * from todos where id = ?`).get(id) as Row | undefined;
  }

  /** A to-do. One that was taken back isn't there, for anything but `reopen`. */
  get(id: string): Row | undefined {
    const row = this.kept(id);
    return row?.state === "removed" ? undefined : row;
  }

  private need(id: string): Row {
    const row = this.get(id);
    if (!row) throw new TodoError(404, "That to-do isn't on the server.");
    return row;
  }

  /** Open to-dos, soonest first, then those done in the last two days. */
  list(now = new Date()): Row[] {
    const since = new Date(now.getTime() - 2 * 24 * 60 * 60_000).toISOString();
    return this.db.prepare(`select * from todos where state = 'open' or (state = 'done' and done_at > ?)
      order by state = 'done', ping_at is null, ping_at, created_at`).all(since) as Row[];
  }

  /** A to-do as the app reads it (CONTRACT.md, To-dos). */
  json(r: Row, now = new Date()) {
    const timed = typeof r.due === "string" && r.due.length > 10;
    return {
      id: r.id, title: r.title, state: r.state,
      ...(r.due ? { due: r.due } : {}),
      ...(timed ? { moment: { kind: "time", at: r.due } } : {}),
      ...(r.notes ? { notes: r.notes } : {}),
      ...(r.why ? { why: r.why } : {}),
      ...(r.next_step ? { nextStep: r.next_step } : {}),
      ...(r.thread_id ? { threadId: r.thread_id } : {}),
      ...(r.origin ? { origin: JSON.parse(r.origin) } : {}),
      at: r.created_at, firstSeen: r.created_at,
      ...(r.done_at ? { doneAt: r.done_at } : {}),
      later: r.state === "open" ? laterChoices(now) : [],
    };
  }

  /** Makes a to-do, or answers the one already under that id (a resend makes no second row). */
  create(t: { id?: string; clientId?: string; title: string; due?: string | null; notes?: string; why?: string;
              threadId?: string; origin?: object; zone?: Zone }): Row {
    const title = t.title.trim();
    if (!title) throw new TodoError(400, "A to-do needs words.");
    const id = t.id ?? (t.clientId ? typedId(t.clientId) : "t-" + createHash("sha1").update(randomUUID()).digest("hex").slice(0, 12));
    const existing = this.kept(id);
    if (existing) return existing.state === "removed" ? this.reopen(id, null, t.zone) : existing;
    const when = t.due ? readDue(t.due, t.zone) : null;
    this.db.prepare(`insert into todos (id, client_id, title, state, due, ping_at, pinged, notes, why, thread_id, origin, created_at)
      values (?, ?, ?, 'open', ?, ?, ?, ?, ?, ?, ?, ?)`)
      .run(id, t.clientId ?? null, cut(title, TITLE_LIMIT), when?.due ?? null, when?.pingAt.toISOString() ?? null,
        when && when.pingAt.getTime() <= Date.now() ? 1 : 0, t.notes ?? null, t.why ?? null, t.threadId ?? null,
        t.origin ? JSON.stringify(t.origin) : null, new Date().toISOString());
    return this.get(id)!;
  }

  /** A new time: it pings again when that's still ahead. */
  private setTime(id: string, when: { due: string; pingAt: Date } | null) {
    this.db.prepare(`update todos set due = ?, ping_at = ?, pinged = ? where id = ?`)
      .run(when?.due ?? null, when?.pingAt.toISOString() ?? null, when && when.pingAt.getTime() > Date.now() ? 0 : 1, id);
  }

  done(id: string): Row {
    this.need(id);
    this.db.prepare(`update todos set state = 'done', done_at = ? where id = ?`).run(new Date().toISOString(), id);
    return this.get(id)!;
  }

  later(id: string, moment: any, zone?: Zone): Row {
    if (this.need(id).state === "letgo") throw new TodoError(400, "That to-do was let go.");
    const when = readMoment(moment, zone);
    this.db.prepare(`update todos set state = 'open', done_at = null where id = ?`).run(id);
    this.setTime(id, when);
    return this.get(id)!;
  }

  /** Undo of Done or Let go, and Add after a card's Undo: open again, at `moment` or its own time, which doesn't ping if it has passed. */
  reopen(id: string, moment: any, zone?: Zone): Row {
    if (!this.kept(id)) this.need(id);
    const when = moment ? readMoment(moment, zone) : null;
    this.db.prepare(`update todos set state = 'open', done_at = null where id = ?`).run(id);
    if (when) this.setTime(id, when);
    else {
      if (zone?.given) this.morning(id, zone);
      this.letPass(id);
    }
    return this.get(id)!;
  }

  /** A time that has passed doesn't ping when its to-do is opened again. */
  private letPass(id: string) {
    this.db.prepare(`update todos set pinged = 1 where id = ? and ping_at <= ?`).run(id, new Date().toISOString());
  }

  letgo(id: string): Row {
    this.need(id);
    this.db.prepare(`update todos set state = 'letgo' where id = ?`).run(id);
    return this.get(id)!;
  }

  /** Taken back: off the list and never pinged. The row stays, since a card's Undo offers Add, which reopens it. */
  remove(id: string) {
    this.db.prepare(`update todos set state = 'removed', done_at = null where id = ?`).run(id);
  }

  /** New words or a new time; only what's given changes. An empty next step clears it. */
  patch(id: string, p: { title?: unknown; notes?: unknown; nextStep?: unknown; due?: unknown }, zone?: Zone): Row {
    this.need(id);
    if (p.title !== undefined && p.title !== null) {
      if (typeof p.title !== "string" || !p.title.trim()) throw new TodoError(400, "A to-do needs words.");
      this.db.prepare(`update todos set title = ? where id = ?`).run(cut(p.title.trim(), TITLE_LIMIT), id);
    }
    if (typeof p.notes === "string") this.db.prepare(`update todos set notes = ? where id = ?`).run(p.notes.trim() || null, id);
    if (typeof p.nextStep === "string") this.db.prepare(`update todos set next_step = ? where id = ?`).run(p.nextStep.trim() || null, id);
    if (typeof p.due === "string") this.setTime(id, readDue(p.due, zone));
    return this.get(id)!;
  }

  // MARK: Changes the agent made (reminder-update cards)

  private snapshot(id: string): Row {
    const row = this.get(id)!;
    return Object.fromEntries(SNAPSHOT.map((k) => [k, row[k]]));
  }

  /**
   * Takes what a change touched from one side of it to the other. A time that has passed doesn't ping over it,
   * and a day's to-do pings by the clock where the person is now, wherever the change was made.
   */
  private restore(id: string, from: Row, to: Row, zone?: Zone) {
    const groups = touched(from, to);
    for (const k of groups.flat()) this.db.prepare(`update todos set ${k} = ? where id = ?`).run(to[k] ?? null, id);
    if (!groups.some((group) => group[0] !== "title")) return;
    if (zone?.given) this.morning(id, zone);
    this.letPass(id);
  }

  private static key(id: string, action: Action, card: { due?: string; title?: string }) {
    return [id, action, card.due ?? "", card.title ?? ""].join("|");
  }

  /**
   * Completes, moves, renames or lets go of a to-do, keeping what it was so a card's Undo can put
   * it back. A turn that's tried again makes the same change twice, and the second time touches
   * nothing: what was kept the first time stays, or Undo would put back the changed to-do.
   */
  change(id: string, action: Action, card: { due?: string; title?: string } = {}, zone?: Zone): Row {
    const before = this.snapshot(this.need(id).id);
    const key = Todos.key(id, action, card);
    if (action === "complete") this.done(id);
    else if (action === "letgo") this.letgo(id);
    else if (action === "move") {
      if (!card.due) throw new TodoError(400, "A move needs its new time.");
      this.later(id, { kind: "time", at: card.due }, zone);
    } else {
      if (!card.title) throw new TodoError(400, "A to-do needs words.");
      this.patch(id, { title: card.title });
    }
    const after = this.snapshot(id);
    const made = this.db.prepare(`select 1 from todo_changes where key = ? and undone = 0`).get(key);
    // The same day at another moment is the flight since, and no new change.
    if (!made || GROUPS.some(([first]) => before[first] !== after[first])) {
      this.db.prepare(`insert or replace into todo_changes values (?, ?, ?, ?, 0)`).run(key, id, JSON.stringify(before), JSON.stringify(after));
    }
    return this.get(id)!;
  }

  /**
   * POST reminders/update: what came of a reminder-update card (`op` state), or its Undo and Redo.
   * The card names its to-do by `id`, or without one by words from its title (`match`).
   */
  update(card: any, op: string, zone?: Zone): { state: "applied" | "undone" | "notFound"; reminder?: Row } {
    const action = card?.action as Action;
    if (!["complete", "move", "rename", "letgo"].includes(action)) throw new TodoError(400, "That card's action isn't one the server knows.");
    const words = typeof card.match === "string" ? card.match.trim().toLowerCase() : "";
    // A card that names its to-do means that one alone: with it gone, the words could be another's.
    const row = typeof card.id === "string" && card.id ? this.get(card.id)
      : words ? (this.db.prepare(`select * from todos where state = 'open' and instr(lower(title), ?) > 0 order by created_at desc`).get(words) as Row | undefined) : undefined;
    if (!row) return { state: "notFound" };
    const key = Todos.key(row.id, action, card);
    let record = this.db.prepare(`select * from todo_changes where key = ?`).get(key) as Row | undefined;
    if (!record) {
      // A card the agent wrote without its tool: asking about it makes the change.
      if (op !== "state" && op !== "redo") return { state: "notFound" };
      this.change(row.id, action, card, zone);
      return { state: "applied", reminder: this.get(row.id) };
    }
    if (op === "undo" && !record.undone) {
      this.restore(row.id, JSON.parse(record.after), JSON.parse(record.before), zone);
      this.db.prepare(`update todo_changes set undone = 1 where key = ?`).run(key);
      record = { ...record, undone: 1 };
    } else if (op === "redo" && record.undone) {
      this.restore(row.id, JSON.parse(record.before), JSON.parse(record.after), zone);
      this.db.prepare(`update todo_changes set undone = 0 where key = ?`).run(key);
      record = { ...record, undone: 0 };
    }
    return { state: record.undone ? "undone" : "applied", reminder: this.get(row.id) };
  }

  // MARK: Pings

  /**
   * The person is in this zone now: a to-do for a day, still to ping, does at 9 in the morning there.
   * When that has passed there it pings at once. Only the moments are kept, never the zone.
   */
  mornings(zone: Zone, now = new Date()) {
    const days = this.db.prepare(`select id from todos where pinged = 0 and length(due) = 10 and ping_at > ?`).all(now.toISOString()) as Row[];
    for (const { id } of days) this.morning(id, zone);
  }

  /** One to-do's ping, when it's for a day and still to come. */
  private morning(id: string, zone: Zone) {
    const { due, pinged } = this.kept(id)!;
    if (!pinged && due?.length === 10) this.db.prepare(`update todos set ping_at = ? where id = ?`).run(readDue(due, zone).pingAt.toISOString(), id);
  }

  /**
   * Open to-dos whose time has come and haven't pinged. Each stays on this list until `pinged` says
   * its ping is done with. One more than a day late (the server was off) is let pass without one.
   */
  duePings(now = new Date()): Row[] {
    const rows = this.db.prepare(`select * from todos where state = 'open' and pinged = 0 and ping_at <= ?`).all(now.toISOString()) as Row[];
    const late = (r: Row) => now.getTime() - Date.parse(r.ping_at) >= 24 * 60 * 60_000;
    for (const r of rows) if (late(r)) this.pinged(r);
    return rows.filter((r) => !late(r));
  }

  /** Its ping is done with, for the time it had then: moved since, it still pings at its new one. */
  pinged(row: Row) {
    this.db.prepare(`update todos set pinged = 1 where id = ? and ping_at = ?`).run(row.id, row.ping_at);
  }
}

/** The AGENT_REMINDER alert for a to-do whose time has come (CONTRACT.md, Alerts). */
export function pingPayload(name: string, todo: ReturnType<Todos["json"]>): object {
  const title = brief(todo.title, TITLE_LIMIT, 1000); // it's in there twice
  return {
    aps: {
      alert: { title: name, body: title },
      category: "AGENT_REMINDER",
      "thread-id": todo.threadId ?? "messages",
      "interruption-level": "time-sensitive",
      sound: "default",
    },
    reminderId: todo.id,
    threadId: todo.threadId ?? "messages",
    title,
    ...(todo.why ? { why: brief(todo.why, 500, 800) } : {}),
    ...(todo.moment ? { moment: todo.moment } : {}),
    later: todo.later,
  };
}

/**
 * A ping's own name, for one time of one to-do. Apple may have taken a ping whose answer never got
 * back, so it goes again: under the same name, it takes the first one's place on the phone.
 */
export const pingName = (row: Row) => "ping-" + createHash("sha1").update(`${row.id}|${row.ping_at}`).digest("hex");

/** The longest a ping that didn't go waits before it's tried again. */
const LONGEST_WAIT = 60_000;

/**
 * Reads the table every 15 seconds and pings each to-do whose time has come. `ping` answers true
 * when no phone took it and trying again could help, as when a Mac wakes before its Wi-Fi does. It
 * goes again then, waiting twice as long each time up to a minute, until it's a day late. The row
 * is marked only once its ping is done with, so a server that stops halfway hasn't lost it.
 */
export function startPings(todos: Todos, ping: (row: Row) => Promise<boolean>, every = 15_000): NodeJS.Timeout {
  const tries = new Map<string, { next: number; wait: number }>(); // a to-do at one time -> when to try next
  const tick = () => {
    const due = new Map(todos.duePings().map((row) => [`${row.id}|${row.ping_at}`, row]));
    for (const [key, { next }] of tries) if (!due.has(key) && next !== Infinity) tries.delete(key);
    for (const [key, row] of due) {
      const { next, wait } = tries.get(key) ?? { next: 0, wait: every };
      if (Date.now() < next) continue;
      tries.set(key, { next: Infinity, wait }); // on its way
      ping(row).catch((err) => { logError("A to-do's ping didn't go:", err); return false; }).then((again) => {
        // A little under the wait, or a look that comes a moment early would skip it.
        if (again) return void tries.set(key, { next: Date.now() + wait * 0.9, wait: Math.min(wait * 2, Math.max(every, LONGEST_WAIT)) });
        todos.pinged(row);
        tries.delete(key);
      }).catch(logError);
    }
  };
  tick();
  const timer = setInterval(tick, every);
  timer.unref();
  return timer;
}

// MARK: The agent's tools

/** What a tool needs from the turn it runs in. */
export type TodoContext = {
  /** The send's clientId: the same again when a turn is retried. */
  turnId: string;
  threadId: string;
  threadTitle: string;
  messageId: string;
  /** The person's zone for this turn; this computer's when left out. Times without an offset are read in it, and every time is said in it. */
  zone?: Zone;
  /** Adds a card under the reply. */
  card: (card: object) => void;
  /** The list changed on the server's side: the phone should catch up. */
  changed: () => void;
};

const DUE = "The person's local time with no offset, like 2026-12-16T09:00, or a date like 2026-12-16 for the whole day. A date alone pings at 9 in the morning, so for later today give a time.";

/** The model's to-do tools: add, list, complete, move, rename and let go. Each change also shows as a card. */
export function todoTools(todos: Todos, ctx: TodoContext): AgentTool[] {
  // A to-do's id comes from its turn and its words, so a turn that's tried again finds the one it
  // already made. The same words for a second time ("take the pills" at 9 and at 9) make a second one.
  const added = new Map<string, string[]>();
  const idFor = (title: string, due = "") => {
    const words = title.trim().toLowerCase();
    const dues = added.get(words) ?? [];
    added.set(words, dues);
    if (!dues.includes(due)) dues.push(due);
    const nth = dues.indexOf(due);
    return typedId(`${ctx.turnId}|${words}${nth ? `|${nth}` : ""}`);
  };
  const zone = ctx.zone ?? new Zone();
  const line = (r: Row) => `${r.id}: ${r.title}${r.due ? ` (due ${dueIn(r.due, zone)})` : ""}${r.state === "done" ? " [done]" : ""}`;
  /** After a new time: the agent would promise a ping that can't come. */
  const noPing = (r: Row) => (r.state === "open" && r.ping_at && Date.parse(r.ping_at) <= Date.now()
    ? "\nIt won't ping, because that time has passed. For a reminder, set a time still ahead." : "");
  const guard = (run: (args: any) => string) => (args: any) => {
    try { return run(args); } catch (err) {
      if (err instanceof TodoError) return `Couldn't: ${err.message}`;
      throw err;
    }
  };
  const updateCard = (r: Row, action: Action, extra: object = {}) =>
    ctx.card({ type: "reminder-update", action, id: r.id, match: r.title, ...extra });
  return [
    {
      name: "todo_add",
      group: "To-dos",
      status: "Adding a to-do",
      description: "Add a to-do to the person's list. Give it a due time when they said when; it pings their phone then.",
      shape: { title: z.string().describe("The to-do, short, starting with a verb."), due: z.string().optional().describe(DUE),
               why: z.string().optional().describe("Why it matters, in a few words, when they said.") },
      run: guard(({ title, due, why }) => {
        const label = ctx.threadId === "messages" ? "From your chat" : `From ${ctx.threadTitle}`;
        // Read first, so a time that can't be read doesn't count as the first to-do of that name.
        const r = todos.create({ id: idFor(title, due && readDue(due, zone).due), title, due, why, threadId: ctx.threadId, zone,
          origin: { kind: "thread", label, threadId: ctx.threadId, messageId: ctx.messageId } });
        ctx.card({ type: "reminder", id: r.id, title: r.title, ...(r.due ? { due: r.due } : {}), ...(r.why ? { why: r.why } : {}), threadId: ctx.threadId });
        ctx.changed();
        return `Added. ${line(r)}${noPing(r)}`;
      }),
    },
    {
      name: "todo_list",
      group: "To-dos",
      status: "Checking the to-dos",
      description: "List the person's open to-dos, and those done in the last two days, with their ids.",
      shape: {},
      run: guard(() => {
        const rows = todos.list();
        return rows.length ? rows.map(line).join("\n") : "The list is empty.";
      }),
    },
    {
      name: "todo_complete",
      group: "To-dos",
      status: "Checking off a to-do",
      description: "Mark a to-do done, by its id from the list.",
      shape: { id: z.string().describe("The to-do's id, from todo_list.") },
      run: guard(({ id }) => {
        const r = todos.change(id, "complete");
        updateCard(r, "complete");
        ctx.changed();
        return `Done. ${line(r)}`;
      }),
    },
    {
      name: "todo_move",
      group: "To-dos",
      status: "Moving a to-do",
      description: "Move a to-do to a new due time, by its id from the list.",
      shape: { id: z.string().describe("The to-do's id, from todo_list."), due: z.string().describe(DUE) },
      run: guard(({ id, due }) => {
        const r = todos.change(id, "move", { due: readDue(due, zone).due }, zone);
        updateCard(r, "move", { due: r.due });
        ctx.changed();
        return `Moved. ${line(r)}${noPing(r)}`;
      }),
    },
    {
      name: "todo_rename",
      group: "To-dos",
      status: "Renaming a to-do",
      description: "Change a to-do's words, by its id from the list. It keeps its time.",
      shape: { id: z.string().describe("The to-do's id, from todo_list."), title: z.string().describe("Its new words, short, starting with a verb.") },
      run: guard(({ id, title }) => {
        const was = todos.get(id);
        // The card's title is how its Undo finds this change, so it's the very words that were saved.
        const words = cut(title.trim(), TITLE_LIMIT).trim();
        const r = todos.change(id, "rename", { title: words });
        ctx.card({ type: "reminder-update", action: "rename", id, match: was!.title, title: words });
        ctx.changed();
        return `Renamed. ${line(r)}`;
      }),
    },
    {
      name: "todo_letgo",
      group: "To-dos",
      status: "Letting go of a to-do",
      description: "Take a to-do off the list without doing it, by its id from the list, when the person doesn't want it any more. For one they've done, use todo_complete.",
      shape: { id: z.string().describe("The to-do's id, from todo_list.") },
      run: guard(({ id }) => {
        const r = todos.change(id, "letgo");
        updateCard(r, "letgo");
        ctx.changed();
        return `Let go, and off the list. ${line(r)}`;
      }),
    },
  ];
}

/** What the model is told about its to-do tools: the same words every turn. */
export const TODO_RULES = `
You keep your person's to-do list with the tools todo_add, todo_list, todo_complete, todo_move,
todo_rename and todo_letgo. When they ask you to remind them of something, or to add a to-do, add
it, with a due time when they said one. Check the list before you change one, and let one go only
when they say they don't want it. A to-do can't repeat: when they ask for that, say so, and add the
next one. Every time you give or read is on their own clock, which the note with each message says:
it changes when they travel. Use the tools first, then write your whole answer, once. The app shows
a card for each to-do you add or change, so say it in a few words and don't repeat its details.`;

/** The time now where the person is, which every turn gets, so the agent can work out due times. */
export function timeNote(now = new Date(), zone = new Zone()): string {
  const words = zone.words(now, { weekday: "long", year: "numeric", month: "long", day: "numeric", hour: "numeric", minute: "2-digit" });
  // A command run here, or a program's own idea of today, would say something else.
  const own = new Zone();
  const away = zone.iso(now) !== own.iso(now) ? ` That's where your person is. This Mac's own clock is on ${own.name} time, so go by theirs for today, tomorrow and any time.` : "";
  return `It's now ${words} (${zone.iso(now)}, ${zone.name}).${away}`;
}
