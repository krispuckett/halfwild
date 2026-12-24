// The store on its own (store.ts): threads, messages a page at a time, one row per clientId, phones, and an older data.db brought up to date.
import { test } from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { temp } from "./helpers.ts";
import { Store, threadJSON, messageJSON } from "../store.ts";

const fresh = () => new Store(join(temp("halfwild store"), "data.db"), "Halfwild");

test("the home thread exists from the start, titled with the agent's name", () => {
  const store = fresh();
  const home = store.thread("messages")!;
  assert.equal(home.kind, "home");
  assert.deepEqual(threadJSON(home), { id: "messages", kind: "home", title: "Halfwild", updatedAt: home.updated_at, preview: "", unread: 0, pinned: false, archived: false });
});

test("a new thread is a work thread, called New thread without a title, and listed newest first", async () => {
  const store = fresh();
  await new Promise((r) => setTimeout(r, 5));
  const plain = store.createThread();
  assert.equal(plain.title, "New thread");
  assert.equal(plain.kind, "work");
  await new Promise((r) => setTimeout(r, 5));
  const named = store.createThread("Garden");
  assert.deepEqual(store.threads().map((t) => t.id).slice(0, 2), [named.id, plain.id]);
});

test("messages are stored with their clientId and come back oldest first, a page at a time", async () => {
  const store = fresh();
  const ids: string[] = [];
  for (let i = 0; i < 5; i++) {
    ids.push(store.addPerson("messages", `question ${i}`, `client-${i}`));
    await new Promise((r) => setTimeout(r, 2));
    ids.push(store.addReply("messages", `answer ${i}`, i === 4 ? [{ type: "checklist", title: "t", items: ["a"] }] : [], `client-${i}`, 100 + i));
    await new Promise((r) => setTimeout(r, 2));
  }
  const last = store.messages("messages", 4);
  assert.deepEqual(last.rows.map((m) => m.id), ids.slice(6));
  assert.equal(last.before, ids[6]);
  const earlier = store.messages("messages", 4, last.before);
  assert.deepEqual(earlier.rows.map((m) => m.id), ids.slice(2, 6));
  const first = store.messages("messages", 4, earlier.before);
  assert.equal(first.before, null);

  assert.equal(store.byClient("client-3", "person")!.text, "question 3");
  assert.equal(store.byClient("client-3", "agent")!.markdown, "answer 3");
  const reply = messageJSON(store.byClient("client-4", "agent")!);
  assert.deepEqual(reply.cards, [{ type: "checklist", title: "t", items: ["a"] }]);
  assert.equal(reply.durationMs, 104);
  assert.equal(store.thread("messages")!.preview, "answer 4");
});

test("messages from the same millisecond keep the order they came in, across pages too", () => {
  const store = fresh();
  const at = new Date("2026-11-10T15:30:00Z");
  const ids = [1, 2, 3, 4].map((n) => store.addReply("messages", `reply ${n}`, [], `c-${n}`, 1, { at }));
  const last = store.messages("messages", 2);
  assert.deepEqual(last.rows.map((m) => m.id), ids.slice(2));
  assert.deepEqual(store.messages("messages", 2, last.before).rows.map((m) => m.id), ids.slice(0, 2));
  assert.deepEqual(store.counted("messages", 1, false).map((m) => m.id), ids.slice(3));
});

test("one person message and one reply per clientId", () => {
  const store = fresh();
  store.addPerson("messages", "hello", "same-client");
  assert.throws(() => store.addPerson("messages", "hello", "same-client"));
});

test("phones are kept once each and can be dropped", () => {
  const store = fresh();
  store.addDevice("ab".repeat(32));
  store.addDevice("ab".repeat(32));
  assert.equal(store.devices().length, 1);
  store.removeDevice("ab".repeat(32));
  assert.equal(store.devices().length, 0);
});

test("a data.db from before photos, files, memos and quotes gains their columns and keeps its messages", async () => {
  const { DatabaseSync } = await import("node:sqlite");
  const path = join(temp("halfwild store"), "data.db");
  const old = new DatabaseSync(path);
  old.exec(`create table threads (id text primary key, kind text, title text, updated_at text, preview text);
    create table messages (id text primary key, thread_id text, role text, at text, text text, markdown text, cards text, client_id text, duration_ms integer);
    insert into messages (id, thread_id, role, at, text, client_id) values ('m_old', 'messages', 'person', '2026-11-10T15:30:00Z', 'hi', 'old-0001');`);
  old.close();
  const store = new Store(path, "Halfwild");
  assert.deepEqual(messageJSON(store.byClient("old-0001", "person")!), { id: "m_old", role: "person", via: "app", at: "2026-11-10T15:30:00Z", text: "hi" });
  const id = store.addPerson("messages", "Voice memo", "memo-0001", { audio: "/app/v1/uploads/memo-0001-memo.m4a", audioSeconds: 3 });
  const memo = messageJSON(store.byClient("memo-0001", "person")!);
  assert.equal(memo.id, id);
  assert.equal(memo.audio, "/app/v1/uploads/memo-0001-memo.m4a");
  assert.equal(memo.audioSeconds, 3);
  store.addPerson("messages", "why?", "quote-0001", { quote: { id: "m_old", role: "person", excerpt: "hi" } });
  assert.deepEqual(messageJSON(store.byClient("quote-0001", "person")!).quote, { id: "m_old", role: "person", excerpt: "hi" });
  store.addPerson("messages", "the menu", "words-0001", { images: ["/app/v1/uploads/a.jpg"], imageText: ["Pie 6"] });
  assert.equal(store.byClient("words-0001", "person")!.image_text, '["Pie 6"]');
  assert.equal(store.byClient("old-0001", "person")!.image_text, null);
});

test("a data.db from before practice was told apart knows its practice replies, what they answered, and its hello", () => {
  const path = join(temp("halfwild store"), "data.db");
  const old = new DatabaseSync(path);
  old.exec(`create table messages (id text primary key, thread_id text, role text, at text, text text, markdown text, cards text, client_id text, duration_ms integer)`);
  const add = old.prepare(`insert into messages (id, thread_id, role, at, text, markdown, client_id) values (?, 'messages', ?, ?, ?, ?, ?)`);
  // The words those versions used, whatever practice says now.
  add.run("m_1", "agent", "2026-11-10T15:00:00Z", null, "Hi, I'm here. These are practice replies, free, until you connect an agent. What's first today?", "hello");
  add.run("m_2", "person", "2026-11-10T15:01:00Z", "a list", null, "c-1");
  add.run("m_3", "agent", "2026-11-10T15:02:00Z", null, 'This is the **fake model**: practice replies, free, with no AI behind them.\n\nYou said: "a list"', "c-1");
  add.run("m_4", "person", "2026-11-10T15:03:00Z", "what's a fake model?", null, "c-2");
  add.run("m_5", "agent", "2026-11-10T15:04:00Z", null, "One that says: This is the **fake model**.", "c-2");
  add.run("m_6", "agent", "2026-11-10T15:05:00Z", null, "These are practice replies, free, with no AI behind them.", "c-3");
  old.close();
  const store = new Store(path, "Halfwild");
  assert.deepEqual(store.messages("messages", 9).rows.map((m) => m.practice), [1, 1, 1, 0, 0, 1]);
  assert.deepEqual(store.counted("messages", 9, false).map((m) => m.id), ["m_5", "m_4"]);
});

test("in that older data.db, a message practice never answered isn't a real conversation, and one a real agent never answered is", () => {
  const upgraded = (rows: [id: string, thread: string, role: string, words: string, clientId: string][]) => {
    const path = join(temp("halfwild store"), "data.db");
    const old = new DatabaseSync(path);
    old.exec(`create table messages (id text primary key, thread_id text, role text, at text, text text, markdown text, cards text, client_id text, duration_ms integer)`);
    const add = old.prepare(`insert into messages (id, thread_id, role, at, text, markdown, client_id) values (?, ?, ?, ?, ?, ?, ?)`);
    for (const [i, [id, thread, role, words, clientId]] of rows.entries()) {
      add.run(id, thread, role, `2026-11-10T15:0${i}:00Z`, role === "person" ? words : null, role === "agent" ? words : null, clientId);
    }
    old.close();
    const store = new Store(path, "Halfwild");
    return (store.db.prepare(`select id from messages where practice = 1 order by rowid`).all() as { id: string }[]).map((m) => m.id).join(" ");
  };
  const practice = "These are practice replies, free, with no AI behind them.";
  // Only ever practice: stopped, failed, and one alone in a thread.
  assert.equal(upgraded([["a", "messages", "agent", practice, "hello"], ["b", "messages", "person", "slow", "c-1"], ["c", "messages", "person", "fail:busy", "c-2"], ["d", "t_1", "person", "slow", "c-3"]]), "a b c d");
  // A real agent since: what it never answered stays, in a thread of its own and after its replies.
  assert.equal(upgraded([["a", "messages", "agent", practice, "hello"], ["b", "messages", "person", "slow", "c-1"], ["c", "messages", "person", "hi", "c-2"], ["d", "messages", "agent", "Hello.", "c-2"],
    ["e", "messages", "agent", practice, "c-4"], ["f", "messages", "person", "are you there?", "c-5"], ["g", "t_1", "person", "are you there?", "c-6"]]), "a b e");
});

test("a data.db from before rename, pin, archive and search gains them, with its messages searchable", () => {
  const path = join(temp("halfwild store"), "data.db");
  const old = new DatabaseSync(path);
  old.exec(`
    create table threads (id text primary key, kind text, title text, updated_at text, preview text);
    create table messages (id text primary key, thread_id text, role text, at text, text text, markdown text, cards text,
      client_id text, duration_ms integer);
    insert into threads values ('messages', 'home', 'Halfwild', '2026-11-10T15:30:00Z', '');
    insert into messages (id, thread_id, role, at, text) values ('m_old', 'messages', 'person', '2026-11-10T15:29:00Z', 'Where is the farmers market?');
  `);
  old.close();
  const store = new Store(path, "Halfwild");
  assert.deepEqual([threadJSON(store.thread("messages")!).pinned, threadJSON(store.thread("messages")!).archived], [false, false]);
  assert.equal(store.search("farmer", 5)[0].message_id, "m_old");
  store.updateThread("messages", { pinned: true });
  assert.equal(new Store(path, "Halfwild").thread("messages")!.pinned, 1);
});

// MARK: Search

/** What a search of these messages finds, in order. */
function searching(...texts: string[]) {
  const store = fresh();
  texts.forEach((text, n) => store.addPerson("messages", text, `find-${n}`));
  return (q: string) => store.search(q, 20).map((h) => texts.findIndex((_t, n) => store.byClient(`find-${n}`, "person")!.id === h.message_id));
}

test("search finds a name with underscores, whole or by its start, the way it was typed", () => {
  const find = searching("Attached: IMG_1234.jpg, tax_form_2025.pdf", "The form for the tax");
  for (const q of ["IMG_1234", "img_12", "IMG_1234.jpg", "tax_form", "tax_form_2025.pdf", "**tax_form**"]) assert.deepEqual(find(q), [0], q);
  assert.deepEqual(find("tax form"), [1]);
  assert.deepEqual(find("_ * `"), [], "marks alone are no words");
});

test("search finds a word inside a Chinese, Japanese or Thai sentence, which has no spaces to go by", () => {
  const find = searching("明日の歯医者の予約は午前九時です", "我明天要去看牙医，然后买菜", "พรุ่งนี้ฉันมีนัดหมอฟันตอนเช้า", "내일 치과 예약이 있어요", "Ask the dentist about 牙医 fees, 100%果汁", "カレーとラーメン");
  const cases: [string, number[]][] = [["歯医者", [0]], ["予約", [0]], ["明日", [0]], ["买菜", [1]], ["我明天", [1]], ["หมอฟัน", [2]], ["치과", [3]], ["ラーメン", [5]], ["茶", []],
    ["牙医", [4, 1]], ["dentist 牙医", [4]], ["牙医 dent", [4]], ["牙医 买菜", [1]], ["牙医 歯医者", []],
    // Marks between words or after one are skipped, as they are for every other language.
    ["牙医，买菜", [1]], ["歯医者？", [0]], ["100%果汁", [4]], ["%果汁", [4]], ["看%菜", [1]], ["%", []], ["牙_医", [4, 1]]];
  for (const [q, found] of cases) assert.deepEqual(find(q), found, q);
});

test("such a hit's snippet is the words around it, cut between characters", () => {
  const store = fresh();
  store.addPerson("messages", "天".repeat(100) + "牙医" + "\u{1F331}".repeat(100), "long");
  store.addPerson("messages", "我要去看牙医", "short");
  const [short, long] = store.search("牙医", 5).map((h) => h.snippet as string);
  assert.equal(short, "我要去看牙医");
  assert.match(long, /^\.\.\.天+牙医(\u{1F331})+\.\.\.$/u);
  assert.ok([...long].length <= 70, long);
  store.addPerson("messages", "These are practice replies. You said: 歯医者", "mixed");
  assert.equal(store.search("歯医者", 5)[0].snippet, "...You said: 歯医者", "a word cut in half is left out");
});
