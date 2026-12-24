// Threads that name themselves (names.ts): from the person's first words, then the agent's own name
// for it once, and never over a name the person typed.
import { test } from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { startServer, call, send as sendTo, temp } from "./helpers.ts";
import { Store } from "../store.ts";
import { Turns } from "../turn.ts";
import { Todos } from "../todos.ts";
import { firstWords, nameIn, ONLY_A_NAME } from "../names.ts";
import { fake, fakeReply } from "../agents/fake.ts";
import { AgentError, type AgentEvent, type Turn } from "../agents/agent.ts";

const block = (name: unknown) => "\n\n```card\n" + JSON.stringify({ type: "name", name }) + "\n```";
const asked = (turn: Turn) => turn.message.notes.some((n) => /This thread has no name yet/.test(n));

/** A new thread, and an agent that does what `run` says. */
function bench(run: (turn: Turn, n: number, b: { store: Store; id: string; turns: Turns }) => AsyncIterable<AgentEvent>) {
  const store = new Store(join(temp("halfwild names"), "data.db"), "Halfwild");
  const todos = new Todos(store.db);
  const { id } = store.createThread();
  const sent: Turn[] = [];
  const turns: Turns = new Turns(store, { name: "Halfwild", port: 0, model: "fake" }, () => {}, {
    todos, agent: { ...fake({ id: "fake" }), run: (turn) => { sent.push(turn); return run(turn, sent.length, { store, id, turns }); } },
  });
  const send = async (text: string, clientId = "c-" + text, more: object = {}, thread = id) => {
    const heard: { event: string; data: any }[] = [];
    await turns.send(thread, { text, clientId }, { emit: (event, data) => { heard.push({ event, data }); }, connected: () => true }, { images: [], files: [], ...more });
    return heard;
  };
  return { store, todos, id, sent, send, title: (thread = id) => store.thread(thread)!.title as string };
}
const says = (...replies: string[]) => async function* (_t: Turn, n: number): AsyncGenerator<AgentEvent> { yield { type: "text", text: replies[n - 1] ?? "ok" }; };

test("the person's first words name a thread before its first turn begins, and stay when the agent sends no name", async () => {
  let during = "";
  const b = bench(async function* (_t, _n, { store, id }) { during = store.thread(id)!.title; yield { type: "text", text: "ok" }; });
  assert.equal(b.title(), "New thread");
  await b.send("Can you help me plan the garden beds for spring?");
  assert.equal(during, "Plan the garden beds for spring");
  await b.send("and what about roses?");
  assert.equal(b.title(), "Plan the garden beds for spring");
  assert.deepEqual(b.sent.map(asked), [true, false], "it's asked with the first reply only");
});

test("the first reply's name block names it, once, and never shows in the words, as a card or in the log", async (t) => {
  const log = t.mock.method(console, "error");
  const b = bench(says("Start with the soil." + block("garden beds.") + "\n", "Then plant." + block("Something else")));
  const heard = await b.send("how do I start?");
  assert.equal(b.title(), "Garden beds");
  await b.send("and then?");
  assert.equal(b.title(), "Garden beds");
  assert.ok(!heard.some((e) => e.event === "card"));
  assert.ok(!JSON.stringify(heard).includes("Garden beds") && !JSON.stringify(heard).includes("```"));
  assert.deepEqual(b.store.messages(b.id, 9).rows.filter((m) => m.role === "agent").map((m) => [m.markdown, m.cards]), [["Start with the soil.", null], ["Then plant.", null]]);
  assert.ok(!log.mock.calls.some((c) => /Dropped/.test(c.arguments.join(" "))));
});

test("a name comes beside a card, and one that's no good leaves the first words", async () => {
  const card = '\n\n```card\n{"type": "checklist", "title": "Pack", "items": ["Tent"]}\n```';
  const b = bench(says("Here." + card + block("Camping trip")));
  assert.equal((await b.send("what do I pack?")).filter((e) => e.event === "card").length, 1);
  assert.equal(b.title(), "Camping trip");
  for (const bad of ["Two to four words", "New thread", "", "...", 7, null, "a name that goes on for far too many words", "x".repeat(60)]) {
    const c = bench(says("ok" + block(bad)));
    await c.send("what do I pack?");
    assert.equal(c.title(), "What do I pack", String(bad));
  }
  const torn = bench(says('ok\n\n```card\n{"type": "name", "name": \n```'));
  await torn.send("what do I pack?");
  assert.equal(torn.title(), "What do I pack");
});

test("a name the person typed always stays: given at the start, or typed while the first reply is written", async () => {
  const b = bench(async function* (_t, _n, { store, id }) { store.updateThread(id, { title: "Mine" }); yield { type: "text", text: "ok" + block("Garden beds") }; });
  await b.send("how do I start?");
  assert.equal(b.title(), "Mine");
  const typed = b.store.createThread("Roses");
  await b.send("how do I start?", "c-2", {}, typed.id);
  assert.equal(b.title(typed.id), "Roses");
  assert.deepEqual(b.sent.map(asked), [true, false]);
  await b.send("hello", "c-3", {}, "messages");
  assert.equal(b.title("messages"), "Halfwild", "the home thread is never named");
  assert.equal(asked(b.sent[2]), false);
});

test("a first turn that fails or is stopped keeps the first words, and the next reply may still name it", async () => {
  const b = bench(async function* (turn, n, { turns }) {
    if (n === 1) throw new AgentError("busy");
    yield { type: "text", text: "ok" + block(n === 2 ? "Too early" : "Garden beds") };
    if (n === 2) turns.stop(turn.turnId);
  });
  await b.send("how do I start?");
  assert.equal(b.title(), "How do I start");
  await b.send("again please");
  assert.equal(b.title(), "How do I start");
  await b.send("third time");
  assert.deepEqual([b.title(), b.sent.map(asked)], ["Garden beds", [true, true, true]]);
});

test("a reply that's only a name isn't empty: the thread is named and the person is told, and asking again works", async () => {
  const b = bench(says(block("Garden beds"), "Start with the soil."));
  const heard = await b.send("how do I start?");
  assert.equal(heard.at(-1)!.event, "done");
  assert.equal(b.store.messages(b.id, 1).rows[0].markdown, ONLY_A_NAME);
  assert.equal(b.title(), "Garden beds");
  assert.equal((await b.send("how do I start?", "c-2")).findLast((e) => e.event === "delta")!.data.markdown, "Start with the soil.");
  // Said before a tool with nothing after it: the words are the reply.
  const c = bench(async function* () { yield { type: "text", text: "Done, it's on the list." + block("Milk run") }; yield { type: "restart" }; });
  assert.equal((await c.send("add milk")).findLast((e) => e.event === "delta")!.data.markdown, "Done, it's on the list.");
  assert.equal(c.title(), "Milk run");
});

test("a photo alone names nothing, so the next message does; a memo names it by what was said", async () => {
  const b = bench(says("A trowel."));
  await b.send("", "c-photo", { images: [{ ref: "/app/v1/uploads/a.jpg", path: "/nowhere.jpg", mediaType: "image/jpeg", text: "" }] });
  assert.equal(b.title(), "New thread");
  await b.send("which one should I buy?");
  assert.equal(b.title(), "Which one should I buy");
  const c = bench(says("ok"));
  await c.send("", "c-memo", { memo: { transcript: "Remind the school about Friday.", seconds: 4 } });
  assert.equal(c.title(), "Remind the school about Friday");
});

test("a greeting with the agent's own name in it isn't what the thread is called", async () => {
  const b = bench(says("Sure."));
  await b.send("Hi Halfwild, can you look at my resume");
  assert.equal(b.title(), "Look at my resume");
});

test("a to-do made in the first reply says which thread it's from", async () => {
  const b = bench(async function* (turn) { turn.tools.find((t) => t.name === "todo_add")!.run({ title: "Buy mulch" }); yield { type: "text", text: "ok" }; });
  await b.send("plan the garden");
  assert.equal(JSON.parse(b.todos.list()[0].origin).label, "From Plan the garden");
});

test("first words: whole words, no opening politeness, links by their site, and any language", () => {
  const cases: [string, string | undefined][] = [
    ["What's the weather today? I need to know", "What's the weather today"], ["hi. can you please help me pack", "Pack"],
    ["Hi", "Hi"], ["iPhone battery dies fast", "iPhone battery dies fast"], ["Ask Dr. Chen about the test results", "Ask Dr. Chen about the test"],
    ["compare the trowel and the small spade", "Compare the trowel and the small"], ["https://www.example.com/a?b=1", "Example.com"],
    ["- buy **milk**\n- eggs", "Buy milk eggs"], ["明日の天気はどうですか", "明日の天気はどうですか"], ["x".repeat(90), "X" + "x".repeat(39)],
    ["👍", undefined], ["?!", undefined], ["", undefined],
  ];
  for (const [text, name] of cases) assert.equal(firstWords(text), name, text);
  const greeted: [string, string][] = [
    ["Hey there!", "Hey there"], ["hello there", "Hello there"], ["Hi there", "Hi there"], ["Hi Halfwild!", "Hi Halfwild"], ["Halfwild", "Halfwild"],
    ["Hi Halfwild, can you look at my resume", "Look at my resume"], ["hey, halfwild. Plan the garden", "Plan the garden"], ["Halfwild, can you help me pack?", "Pack"],
    ["Hi 👋 can you look at my resume", "Look at my resume"], ["Hi there, what's new?", "What's new"], ["Hi, can you", "Can you"],
    ["Halfwild garden beds", "Halfwild garden beds"], ["Hi Halfwilder", "Halfwilder"], ["Hi-fi speakers", "Hi-fi speakers"],
  ];
  for (const [text, name] of greeted) assert.equal(firstWords(text, "Halfwild"), name, text);
  assert.equal(firstWords("Hi C-3PO (mine), can you pack", "C-3PO (mine)"), "Pack", "any name config.json holds");
  const sentences: [string, string][] = [
    ["Привет мир снова. Пойдем гулять в парк", "Привет мир снова"], ["庭の計画を立てて。それから種を買いたい。", "庭の計画を立てて"],
    ["はい。庭の計画を立てて", "はい。 庭の計画を立てて"], ["明日は晴れますか？教えて", "明日は晴れますか"],
  ];
  for (const [text, name] of sentences) assert.equal(firstWords(text), name, text);
  assert.equal(nameIn("just words"), undefined);
});

test("a data.db from before gains the column: a thread still called New thread names itself, and any other name stays", async () => {
  const path = join(temp("halfwild names"), "data.db");
  const old = new DatabaseSync(path);
  old.exec(`create table threads (id text primary key, kind text, title text, updated_at text, preview text);
    insert into threads values ('messages', 'home', 'New thread', '2026-11-10T15:30:00Z', ''), ('t_1', 'work', 'New thread', '2026-11-10T15:30:00Z', ''), ('t_2', 'work', 'Garden', '2026-11-10T15:30:00Z', '');`);
  old.close();
  const store = new Store(path, "Halfwild");
  assert.deepEqual(["messages", "t_1", "t_2"].map((id) => store.wantsName(id)), [false, true, false]);
  store.nameFromWords("t_1", "Plan the beds");
  assert.deepEqual([store.thread("t_1")!.title, new Store(path, "Halfwild").wantsName("t_1")], ["Plan the beds", true]);
});

test("on practice replies: a plain sentence names a thread, and `name this thread` does it the agent's way", async () => {
  const s = await startServer();
  try {
    const titles = async (text: string) => {
      const { id } = (await call(s, "POST", "threads", {})).body;
      await sendTo(s, id, { text, clientId: `name-${id}` });
      return (await call(s, "GET", "threads")).body.threads.find((t: any) => t.id === id).title;
    };
    assert.equal(await titles("Plan a weekend by the lake"), "Plan a weekend by the lake");
    assert.equal(await titles("Name this thread garden beds"), "Garden beds");
  } finally { await s.stop(); }
});

test("practice words in an ordinary message, or in a card sent back, don't set off a test reply", () => {
  const said = (text: string) => fakeReply({ text, images: [], files: [] } as any);
  // The app's own first suggestion.
  assert.doesNotMatch(said("Plan a slow Saturday."), /press Stop/);
  for (const text of ["slow", "slow please", "a slow reply"]) assert.match(said(text), /press Stop/);
  const title = said("a list").match(/"title": "([^"]+)"/)![1];
  assert.doesNotMatch(said(`${title}: First thing`), /```card/);
});
