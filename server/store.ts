// Storage: threads, messages and push tokens, in SQLite built into Node (data.db). Also the
// agent's sessions and the day's count of replies.
// CONTRACT.md sections: Threads, Threads more (rename, pin, archive, unread), Messages, Search,
// Devices, and The daily limit under Connect.

import { DatabaseSync } from "node:sqlite";
import { randomUUID } from "node:crypto";
import { logError } from "./log.ts";

export type Row = Record<string, any>;

/** The message one of the person's answers: its id, whose it was, and its words. `passage`: only the words they picked out of it. */
export type Quote = { id: string; role: "person" | "agent"; excerpt: string; passage?: true };

/** What a person's message carries besides its words. */
export type PersonExtra = {
  images?: string[];
  /** The words the phone read off each photo, in the same order, "" where it read none. */
  imageText?: string[];
  files?: { name: string; ref: string }[];
  audio?: string;
  audioSeconds?: number;
  quote?: Quote;
  preview?: string;
};

export function threadJSON(t: Row) {
  return {
    id: t.id, kind: t.kind, title: t.title, updatedAt: t.updated_at, preview: t.preview ?? "",
    unread: t.unread ?? 0, pinned: Boolean(t.pinned), archived: Boolean(t.archived),
  };
}

/** The clientId of the first words on a new phone. There's only ever one in a server's life. */
export const HELLO = "hello";

/** A thread with no name yet. The app knows these words too (`ThreadSummary.unnamed`), so change both. */
const UNNAMED = "New thread";

/**
 * How far a thread's name has come (names.ts): nobody has named it, it has the person's first words
 * and its first reply may bring a better one, or it's settled. A name the person typed is settled.
 */
const NAMED = { not: 0, words: 1, settled: 2 };

/** Today by this computer's clock, midnight to midnight: "2026-11-10". */
export function dayOf(date: Date): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** A message's words as search reads them: markdown marks and link targets taken out. */
export function plainWords(text: string): string {
  return text
    .replace(/```card[\s\S]*?```/g, " ")
    .replace(/!?\[([^\]]*)\]\([^()]*(?:\([^()]*\)[^()]*)*\)/g, "$1")
    .replace(/[*_`#>~]/g, "")
    .replace(/\s+/g, " ")
    .trim();
}

const letters = new Intl.Segmenter();

/** How many bytes words take up in JSON. */
const bytesOf = (text: string) => Buffer.byteLength(JSON.stringify(text)) - 2;

/**
 * The first `most` characters as a person counts them, and the phone too. Half an emoji would leave
 * JSON the phone can't read. With `bytes`, no more than fit in that many: a push has only so much room.
 */
export function cut(text: string, most: number, bytes = Infinity): string {
  const whole = text.toWellFormed();
  if (whole.length <= most && bytesOf(whole) <= bytes) return whole;
  let kept = "", n = 0, room = bytes;
  for (const { segment } of letters.segment(whole)) {
    room -= bytesOf(segment);
    if (n++ === most || room < 0) break;
    kept += segment;
  }
  return kept;
}

/** Letters of the languages written without spaces between words: Chinese, Japanese and Thai. */
const UNSPACED = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]/u;

/**
 * The person's search as it's looked up, without the marks messages lose too. `match` is what FTS5
 * reads: each word a quoted prefix, all of them needed. FTS5 finds only how a word begins, and takes
 * a whole Chinese, Japanese or Thai clause for one word, so words of those are `inside`, to look
 * for anywhere: letters and digits alone, with nothing in them that LIKE reads its own way.
 */
export function searchWords(q: string): { match: string; inside: string[] } {
  // SQLite ends its words at a zero byte, which leaves a quote open.
  const words = plainWords(q.replaceAll("\0", " ")).split(/\s+/).flatMap((w) => (UNSPACED.test(w) ? w.split(/[^\p{L}\p{M}\p{N}]+/u) : [w.replace(/"/g, "")])).filter(Boolean);
  return {
    match: words.filter((w) => !UNSPACED.test(w)).map((w) => `"${w}"*`).join(" "),
    inside: words.filter((w) => UNSPACED.test(w)),
  };
}

/** The words around `word` in a message, with "..." where some are left out. */
function around(body: string, word: string): string {
  const at = Math.max(body.toLowerCase().indexOf(word.toLowerCase()), 0);
  const all = [...letters.segment(body.slice(0, at))].map((s) => s.segment);
  let before = all.slice(-16).join("");
  // A word with spaces around it that's cut in half goes; the others have no edge to cut at.
  if (all.length > 16) before = "..." + before.replace(/^\S+\s+/, (half) => (UNSPACED.test(half) ? half : ""));
  const rest = body.slice(at), after = cut(rest, 48);
  return before + after + (after === rest ? "" : "...");
}

export function messageJSON(m: Row) {
  return {
    id: m.id, role: m.role, via: "app", at: m.at,
    ...(m.role === "person" ? { text: m.text } : { markdown: m.markdown }),
    ...(m.images ? { images: JSON.parse(m.images) } : {}),
    ...(m.files ? { files: JSON.parse(m.files) } : {}),
    ...(m.audio ? { audio: m.audio } : {}),
    ...(m.audio_seconds ? { audioSeconds: m.audio_seconds } : {}),
    ...(m.quote ? { quote: JSON.parse(m.quote) } : {}),
    ...(m.branches ? { branches: JSON.parse(m.branches) } : {}),
    ...(m.source ? { branchedFrom: JSON.parse(m.source) } : {}),
    ...(m.cards ? { cards: JSON.parse(m.cards) } : {}),
    ...(m.duration_ms ? { durationMs: m.duration_ms } : {}),
  };
}

export class Store {
  db: DatabaseSync;

  /** Opens (or makes) the database, with the home thread titled `homeTitle`. */
  constructor(path: string, homeTitle: string) {
    this.db = new DatabaseSync(path);
    this.db.exec(`
      create table if not exists threads (id text primary key, kind text, title text, updated_at text, preview text,
        named integer not null default ${NAMED.settled});
      create table if not exists messages (id text primary key, thread_id text, role text, at text,
        text text, markdown text, cards text, client_id text, duration_ms integer,
        images text, image_text text, files text, audio text, audio_seconds real, quote text,
        branched_from text, practice integer not null default 0);
      create table if not exists devices (token text primary key, added_at text, phone_id text not null default 'old');
      create table if not exists unseen (message_id text primary key, thread_id text, at text);
      create table if not exists agent_sessions (thread_id text, agent_key text, session_id text not null, upto text not null,
        primary key (thread_id, agent_key));
      create table if not exists reply_counts (day text primary key, replies integer not null);
    `);
    // A data.db from before rename, pin and archive gains their columns.
    const threadColumns = new Set((this.db.prepare(`pragma table_info(threads)`).all() as Row[]).map((c) => c.name));
    for (const name of ["pinned", "archived"]) {
      if (!threadColumns.has(name)) this.db.exec(`alter table threads add column ${name} integer not null default 0`);
    }
    // A data.db from before threads named themselves: one still called New thread is waiting for a name.
    if (!threadColumns.has("named")) {
      this.db.exec(`alter table threads add column named integer not null default ${NAMED.settled};
        update threads set named = ${NAMED.not} where kind = 'work' and title = '${UNNAMED}';`);
    }
    // A data.db from before photos, the words read off them, files, memos, quotes and branches gains their columns.
    const columns = new Set((this.db.prepare(`pragma table_info(messages)`).all() as Row[]).map((c) => c.name));
    for (const [name, type] of [["images", "text"], ["image_text", "text"], ["files", "text"], ["audio", "text"], ["audio_seconds", "real"], ["quote", "text"], ["branched_from", "text"]]) {
      if (!columns.has(name)) this.db.exec(`alter table messages add column ${name} ${type}`);
    }
    // A data.db from before practice was told apart: a practice reply is known by the words each
    // version began with, and what it answered by its clientId. A message that never got a reply was
    // practice's too when no real reply came before it in its thread and a practice one did, or
    // when nothing in here is a real reply.
    if (!columns.has("practice")) {
      this.db.exec(`alter table messages add column practice integer not null default 0;
        update messages set practice = 1 where role = 'agent' and (markdown like 'This is the **fake model**: practice replies, free%'
          or markdown like 'These are practice replies, free, with no AI behind them.%'
          or (client_id = '${HELLO}' and markdown like '%These are practice replies, free, until you connect an agent.%'));
        update messages set practice = 1 where client_id in (select client_id from messages where practice = 1);
        update messages as m set practice = 1 where role = 'person'
          and not exists (select 1 from messages where client_id = m.client_id and role = 'agent')
          and (not exists (select 1 from messages where role = 'agent' and practice = 0) or (
            exists (select 1 from messages where thread_id = m.thread_id and rowid < m.rowid and role = 'agent' and practice = 1)
            and not exists (select 1 from messages where thread_id = m.thread_id and rowid < m.rowid and role = 'agent' and practice = 0)));`);
    }
    // A data.db from before each phone had its own token: its push tokens belong to the phones paired before.
    if (!(this.db.prepare(`pragma table_info(devices)`).all() as Row[]).some((c) => c.name === "phone_id")) {
      this.db.exec(`alter table devices add column phone_id text not null default 'old'`);
    }
    // One person message and one reply per clientId. An older data.db with doubles keeps working without it.
    try { this.db.exec(`create unique index if not exists messages_client on messages (client_id, role)`); }
    catch { logError("data.db has a message stored twice from an older server; resends are still kept to one turn."); }
    this.db.exec(`create index if not exists messages_branched on messages (branched_from) where branched_from is not null`);
    // Search: every message's words in an FTS5 index, filled from what's stored the first time.
    const indexed = this.db.prepare(`select name from sqlite_master where name = 'messages_fts'`).get();
    if (!indexed) {
      this.db.exec(`create virtual table messages_fts using fts5(message_id unindexed, thread_id unindexed, body)`);
      const add = this.db.prepare(`insert into messages_fts values (?, ?, ?)`);
      for (const m of this.db.prepare(`select id, thread_id, text, markdown from messages`).all() as Row[]) {
        add.run(m.id, m.thread_id, plainWords(m.text ?? m.markdown ?? ""));
      }
    }
    // The app's home thread always exists, under the id the app looks for.
    this.db.prepare(`insert or ignore into threads (id, kind, title, updated_at, preview) values ('messages', 'home', ?, ?, '')`)
      .run(homeTitle, new Date().toISOString());
  }

  // MARK: Threads

  private static readonly THREAD = `select t.*, (select count(*) from unseen u where u.thread_id = t.id) as unread from threads t`;

  threads(): Row[] {
    return this.db.prepare(`${Store.THREAD} order by t.updated_at desc`).all() as Row[];
  }

  thread(id: string): Row | undefined {
    return this.db.prepare(`${Store.THREAD} where t.id = ?`).get(id) as Row | undefined;
  }

  /** Renames, pins or archives a thread; only the fields given change. */
  updateThread(id: string, change: { title?: string; pinned?: boolean; archived?: boolean }): Row | undefined {
    if (change.title !== undefined) this.db.prepare(`update threads set title = ?, named = ${NAMED.settled} where id = ?`).run(change.title, id);
    if (change.pinned !== undefined) this.db.prepare(`update threads set pinned = ? where id = ?`).run(change.pinned ? 1 : 0, id);
    if (change.archived !== undefined) this.db.prepare(`update threads set archived = ? where id = ?`).run(change.archived ? 1 : 0, id);
    return this.thread(id);
  }

  // MARK: Names

  /** Whether the thread's next reply may name it. */
  wantsName(id: string): boolean {
    return this.db.prepare(`select 1 from threads where id = ? and named < ${NAMED.settled}`).get(id) !== undefined;
  }

  /** The person's first words, for a thread nobody has named. */
  nameFromWords(id: string, words: string | undefined) {
    if (words) this.db.prepare(`update threads set title = ?, named = ${NAMED.words} where id = ? and named = ${NAMED.not}`).run(words, id);
  }

  /** A reply is in: the name it brought is the thread's, unless the person typed one meanwhile. Without one, the first words stay. */
  settleName(id: string, name: string | undefined) {
    if (name) this.db.prepare(`update threads set title = ?, named = ${NAMED.settled} where id = ? and named < ${NAMED.settled}`).run(name, id);
    else this.db.prepare(`update threads set named = ${NAMED.settled} where id = ? and named = ${NAMED.words}`).run(id);
  }

  // MARK: Unread

  /** Counts a reply as unread, once however often it's said. */
  markUnseen(threadId: string, messageId: string) {
    this.db.prepare(`insert or ignore into unseen values (?, ?, ?)`).run(messageId, threadId, new Date().toISOString());
  }

  /** The person opened the thread: nothing in it is unread. */
  markRead(threadId: string) {
    this.db.prepare(`delete from unseen where thread_id = ?`).run(threadId);
  }

  /** Unread replies across threads that aren't archived: the number on the app icon. */
  badge(): number {
    return (this.db.prepare(`select count(*) as n from unseen u join threads t on t.id = u.thread_id where t.archived = 0`).get() as Row).n;
  }

  createThread(title?: string): Row {
    const id = "t_" + randomUUID().slice(0, 8);
    this.db.prepare(`insert into threads (id, kind, title, updated_at, preview, named) values (?, 'work', ?, ?, '', ?)`)
      .run(id, title ?? UNNAMED, new Date().toISOString(), title ? NAMED.settled : NAMED.not);
    return this.thread(id)!;
  }

  /** Moves a thread to the top of the list, with its newest words as the preview. */
  touch(threadId: string, preview: string) {
    this.db.prepare(`update threads set updated_at = ?, preview = ? where id = ?`)
      .run(new Date().toISOString(), cut(preview, 140), threadId);
  }

  // MARK: Messages

  /**
   * A message with the threads branched off it, and on a branch's first message, where it came from.
   * The threads are looked up each time, so their names are the ones they have now.
   */
  private static readonly MESSAGE = `select m.*,
    (select nullif(json_group_array(json_object('threadId', id, 'title', title)), '[]') from
      (select t.id, t.title from messages b join threads t on t.id = b.thread_id where b.branched_from = m.id order by b.rowid)) as branches,
    (select json_object('threadId', t.id, 'title', t.title) from messages o join threads t on t.id = o.thread_id where o.id = m.branched_from) as source
    from messages m`;

  /** A page of a thread, oldest first, and the id to ask for the page before it (or null). Two from the same millisecond go in the order they were stored. */
  messages(threadId: string, limit: number, before?: string | null): { rows: Row[]; before: string | null } {
    const pivot = before ? this.db.prepare(`select at, rowid from messages where id = ?`).get(before) as Row | undefined : null;
    const rows = (pivot
      ? this.db.prepare(`${Store.MESSAGE} where m.thread_id = ? and (m.at, m.rowid) < (?, ?) order by m.at desc, m.rowid desc limit ?`).all(threadId, pivot.at, pivot.rowid, limit)
      : this.db.prepare(`${Store.MESSAGE} where m.thread_id = ? order by m.at desc, m.rowid desc limit ?`).all(threadId, limit)) as Row[];
    rows.reverse();
    return { rows, before: rows.length === limit ? rows[0].id : null };
  }

  message(id: string): Row | undefined {
    return this.db.prepare(`select * from messages where id = ?`).get(id) as Row | undefined;
  }

  /**
   * The newest messages in a thread that count for whoever answers now. What went to and fro with
   * the practice agent counts only for the practice agent.
   */
  counted(threadId: string, limit: number, practice: boolean): Row[] {
    return this.db.prepare(`select * from messages where thread_id = ? and practice <= ? order by at desc, rowid desc limit ?`).all(threadId, practice ? 1 : 0, limit) as Row[];
  }

  /** Who answers a message of the person's: the practice agent, or a real one. */
  setPractice(id: string, practice: boolean) {
    this.db.prepare(`update messages set practice = ? where id = ?`).run(practice ? 1 : 0, id);
  }

  /** The practice agent's hello stops being the hello, so a real one can say its own. */
  leavePracticeHello() {
    this.db.prepare(`update messages set client_id = '${HELLO}-' || id where client_id = '${HELLO}' and practice = 1`).run();
  }

  /** The person's message or the agent's reply that a send's clientId made, if any. */
  byClient(clientId: string, role: "person" | "agent"): Row | undefined {
    return this.db.prepare(`select * from messages where client_id = ? and role = ?`).get(clientId, role) as Row | undefined;
  }

  /**
   * The person's message. `extra` holds what came with it: photo refs, the words read off them, files as {name, ref}, a
   * voice memo's audio ref and length, and the message it answers. `preview` is the thread list's line when the text is empty.
   */
  addPerson(threadId: string, text: string, clientId: string, extra: PersonExtra = {}): string {
    const id = "m_" + randomUUID();
    this.db.prepare(`insert into messages (id, thread_id, role, at, text, client_id, images, image_text, files, audio, audio_seconds, quote)
      values (?, ?, 'person', ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
      .run(id, threadId, new Date().toISOString(), text, clientId,
        extra.images?.length ? JSON.stringify(extra.images) : null,
        extra.imageText?.some(Boolean) ? JSON.stringify(extra.imageText) : null,
        extra.files?.length ? JSON.stringify(extra.files) : null,
        extra.audio ?? null, extra.audioSeconds ?? null, extra.quote ? JSON.stringify(extra.quote) : null);
    this.index(id, threadId, text);
    this.touch(threadId, text || extra.preview || "");
    return id;
  }

  /** The agent's reply. `at` is when it was said, for one that shouldn't land at the end. `practice`: the practice agent said it. */
  addReply(threadId: string, markdown: string, cards: object[], clientId: string, durationMs: number, { at = new Date(), practice = false } = {}): string {
    const id = "m_" + randomUUID();
    this.db.prepare(`insert into messages (id, thread_id, role, at, markdown, cards, client_id, duration_ms, practice) values (?, ?, 'agent', ?, ?, ?, ?, ?, ?)`)
      .run(id, threadId, at.toISOString(), markdown, cards.length ? JSON.stringify(cards) : null, clientId, durationMs, practice ? 1 : 0);
    this.index(id, threadId, markdown);
    this.touch(threadId, markdown);
    return id;
  }

  /**
   * A new thread that opens on a copy of one message, for the person to go on from. It's called by
   * the message's first words (`name`) until its first reply, like any thread. `practice`: who
   * answers now, since a practice reply they branch from later is one they meant.
   */
  branch(from: Row, { name, preview, practice }: { name?: string; preview: string; practice: boolean }): Row {
    const { id } = this.createThread();
    this.nameFromWords(id, name);
    const copy = "m_" + randomUUID();
    // No clientId: a send makes one message and one reply, and this is neither.
    this.db.prepare(`insert into messages (id, thread_id, role, at, text, markdown, cards, duration_ms, images, image_text, files, audio, audio_seconds, quote, branched_from, practice)
      select ?, ?, role, at, text, markdown, cards, duration_ms, images, image_text, files, audio, audio_seconds, quote, id, ? from messages where id = ?`)
      .run(copy, id, practice ? 1 : 0, from.id);
    this.index(copy, id, from.text ?? from.markdown ?? "");
    this.touch(id, preview);
    return this.thread(id)!;
  }

  /**
   * The conversation strictly before one of the person's messages, oldest first: the newest
   * `limit` of it. Messages go by the order they were sent, and a reply counts with the message it
   * answers, whenever it landed. So a message that waited in line sees the reply ahead of it and
   * nothing sent after itself. The hello comes before everything. What was said with the practice
   * agent is left out unless it's asking (`practice`): nobody meant it.
   */
  history(threadId: string, beforeId: string, { practice = false, limit = 30 } = {}): Row[] {
    return (this.db.prepare(`
      select * from (
        select m.*, m.rowid as row, case when m.client_id = '${HELLO}' then 0 else coalesce(
          (select p.rowid from messages p where p.client_id = m.client_id and p.role = 'person'), m.rowid) end as turn
        from messages m where m.thread_id = ? and m.practice <= ?)
      where turn < (select rowid from messages where id = ?) order by turn desc, row desc limit ?`)
      .all(threadId, practice ? 1 : 0, beforeId, limit) as Row[]).reverse();
  }

  // MARK: The agent's sessions

  /** The session to pick up in this thread: only when `upto`, the last message it saw, is the last one there is. */
  session(threadId: string, agentKey: string, upto: string | undefined): string | undefined {
    if (!upto) return undefined;
    return (this.db.prepare(`select session_id from agent_sessions where thread_id = ? and agent_key = ? and upto = ?`)
      .get(threadId, agentKey, upto) as Row | undefined)?.session_id;
  }

  keepSession(threadId: string, agentKey: string, sessionId: string, upto: string) {
    this.db.prepare(`insert or replace into agent_sessions values (?, ?, ?, ?)`).run(threadId, agentKey, sessionId, upto);
  }

  dropSession(threadId: string, agentKey: string) {
    this.db.prepare(`delete from agent_sessions where thread_id = ? and agent_key = ?`).run(threadId, agentKey);
  }

  // MARK: The daily limit

  /** Counts one more reply today, unless that would pass `limit`. False: today's are used up. */
  countReply(limit: number, now = new Date()): boolean {
    const day = dayOf(now);
    this.db.prepare(`delete from reply_counts where day <> ?`).run(day);
    this.db.prepare(`insert or ignore into reply_counts values (?, 0)`).run(day);
    return Number(this.db.prepare(`update reply_counts set replies = replies + 1 where day = ? and replies < ?`).run(day, limit).changes) === 1;
  }

  // MARK: Search

  private index(messageId: string, threadId: string, words: string) {
    this.db.prepare(`insert into messages_fts values (?, ?, ?)`).run(messageId, threadId, plainWords(words));
  }

  /**
   * Messages whose words hold every word searched for, each as the start of a word, best first. A
   * Chinese, Japanese or Thai word may be anywhere, and with nothing else to go by the newest is first.
   */
  search(q: string, limit: number): Row[] {
    const { match, inside } = searchWords(q);
    if (!match && !inside.length) return [];
    const rows = this.db.prepare(`
      select f.message_id, f.thread_id, t.title as thread_title, m.role, m.at,
        ${inside.length ? "f.body" : "snippet(messages_fts, 2, '', '', '...', 16)"} as snippet
      from messages_fts f join messages m on m.id = f.message_id join threads t on t.id = f.thread_id
      where ${[...(match ? ["messages_fts match ?"] : []), ...inside.map(() => "f.body like ?")].join(" and ")}
      order by ${match ? "rank" : "m.at desc, m.rowid desc"} limit ?`)
      .all(...(match ? [match] : []), ...inside.map((w) => `%${w}%`), limit) as Row[];
    return inside.length ? rows.map((r) => ({ ...r, snippet: around(r.snippet, inside[0]) })) : rows;
  }

  // MARK: Devices

  devices(): string[] {
    return (this.db.prepare(`select token from devices`).all() as Row[]).map((r) => r.token);
  }

  /** Keeps a push token with the phone it came from. The same one from a newer pairing moves to that one. */
  addDevice(token: string, phoneId = "old") {
    this.db.prepare(`insert into devices (token, added_at, phone_id) values (?, ?, ?)
      on conflict (token) do update set phone_id = excluded.phone_id`).run(token, new Date().toISOString(), phoneId);
  }

  removeDevice(token: string) {
    this.db.prepare(`delete from devices where token = ?`).run(token);
  }

  /** Whether a phone can get notifications. */
  hasDevice(phoneId: string): boolean {
    return this.db.prepare(`select 1 from devices where phone_id = ? limit 1`).get(phoneId) !== undefined;
  }

  removeDevicesOf(phoneId: string) {
    this.db.prepare(`delete from devices where phone_id = ?`).run(phoneId);
  }
}
