// Branching: a new thread from one message of another, against a running server on practice
// replies, and what the agent is given there. CONTRACT.md, Message actions.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { startServer, call, send, fixture, temp, type Running } from "./helpers.ts";
import { Store, messageJSON } from "../store.ts";
import { Turns } from "../turn.ts";
import { firstWords } from "../names.ts";
import { fake } from "../agents/fake.ts";
import type { Turn } from "../agents/agent.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

const page = async (id: string) => (await call(s, "GET", `threads/${id}/messages`)).body.messages as any[];
const branch = (thread: string, message: string) => call(s, "POST", `threads/${thread}/messages/${message}/branch`, {});

test("health lists branch, and the older name that means all four actions only beside all four", async () => {
  const { features } = (await call(s, "GET", "health")).body;
  assert.ok(features.includes("branch"));
  // An older app shows all four for the older name, so listed with fewer it would show ones that fail.
  if (features.includes("messageActions")) for (const name of ["reactions", "branch", "move", "followUp"]) assert.ok(features.includes(name), name);
});

test("a branch opens on a copy of the message, each side says where the other is, and the agent reads it there", async () => {
  const from = (await call(s, "POST", "threads", { title: "Errands" })).body;
  await send(s, from.id, { text: "give me a list", clientId: "branch-0001" });
  await send(s, from.id, { text: "thanks", clientId: "branch-0002" });
  const [, reply] = await page(from.id);
  const { status, body: made } = await branch(from.id, reply.id);
  assert.equal(status, 200);
  assert.deepEqual([made.kind, made.unread, made.archived], ["work", 0, false]);
  assert.equal(made.title, firstWords(reply.markdown));
  assert.equal((await call(s, "GET", "threads")).body.threads[0].id, made.id, "it's the newest thread");

  const [copy, ...rest] = await page(made.id);
  assert.deepEqual(rest, []);
  assert.notEqual(copy.id, reply.id);
  const { branches, ...was } = (await page(from.id))[1];
  assert.deepEqual(copy, { ...was, id: copy.id, branchedFrom: { threadId: from.id, title: "Errands" } });
  assert.deepEqual(branches, [{ threadId: made.id, title: made.title }]);
  assert.equal((await page(from.id)).length, 4, "nothing left the thread it came from");

  // It goes on by itself from there: the agent has the copy and nothing else.
  const heard = await send(s, made.id, { text: "what came earlier?", clientId: "branch-0003" });
  assert.match(heard.findLast((e) => e.event === "delta")!.data.markdown, /Before this: me, "[^"]*"\./);
  assert.equal((await page(from.id)).length, 4);

  // Both names are the ones the threads have now, and a second branch is listed after the first.
  await call(s, "PATCH", `threads/${made.id}`, { title: "Packing" });
  await call(s, "PATCH", `threads/${from.id}`, { title: "Chores" });
  const second = (await branch(from.id, reply.id)).body;
  assert.deepEqual((await page(from.id))[1].branches.map((b: any) => b.threadId), [made.id, second.id]);
  assert.equal((await page(from.id))[1].branches[0].title, "Packing");
  assert.equal((await page(made.id))[0].branchedFrom.title, "Chores");
});

test("the person's own message goes with its photo and file, and names the thread by its words", async () => {
  await send(s, "messages", { text: "Can you help me plan the garden?", clientId: "branch-photo", images: [fixture("sky.png")], files: [{ name: "plan.pdf", data: fixture("market.pdf") }] });
  const mine = (await page("messages")).at(-2);
  const made = (await branch("messages", mine.id)).body;
  assert.equal(made.title, "Plan the garden");
  const [copy] = await page(made.id);
  assert.deepEqual([copy.role, copy.text, copy.images, copy.files, copy.at], ["person", mine.text, mine.images, mine.files, mine.at]);
  await send(s, made.id, { text: "name this thread Spring beds", clientId: "branch-named" });
  assert.equal((await page("messages")).at(-2).branches[0].title, "Spring beds");
});

test("a branch is listed and named the way the message's own thread is: photos alone, a memo with no audio kept, words that only look like ours", async () => {
  const branched = async (clientId: string, body: object) => {
    const from = (await call(s, "POST", "threads", {})).body;
    await send(s, from.id, { clientId, ...body });
    const { title } = (await call(s, "GET", "threads")).body.threads.find((t: any) => t.id === from.id);
    const made = (await branch(from.id, (await page(from.id))[0].id)).body;
    return { from: title, title: made.title, preview: made.preview };
  };
  const sky = fixture("sky.png");
  assert.deepEqual(await branched("branch-one-photo", { text: "", images: [sky] }), { from: "New thread", title: "New thread", preview: "Photo" });
  assert.equal((await branched("branch-two-photos", { text: "", images: [sky, sky] })).preview, "2 photos");
  assert.deepEqual(await branched("branch-memo", { text: "", memo: { transcript: "Tell the plumber", seconds: 4 } }),
    { from: "Tell the plumber", title: "Tell the plumber", preview: "Voice memo: Tell the plumber" });
  assert.equal((await branched("branch-typed", { text: "Voice memo: or a call?" })).title, "Voice memo: or a call");
});

test("a message that isn't in that thread is refused in words, and never with the 404 that hides branching", async () => {
  const mine = (await page("messages"))[0];
  const other = (await call(s, "POST", "threads", { title: "Other" })).body;
  for (const [thread, message] of [["messages", "m_nope"], [other.id, mine.id], ["t_nope", mine.id]]) {
    const { status, body } = await branch(thread, message);
    assert.deepEqual([status, body.error], [410, "That message isn't on the server."]);
  }
  assert.equal((await call(s, "PUT", `threads/messages/messages/${mine.id}/reaction`, { reaction: "love" })).status, 404, "tapbacks aren't here");
});

test("a practice reply branched once a real agent answers is one the person meant, so the agent gets it", async () => {
  const store = new Store(join(temp("halfwild branch"), "data.db"), "Halfwild");
  const reply = store.addReply("messages", "Bring a trowel.", [], "hello", 1, { practice: true });
  const sent: Turn[] = [];
  const turns = new Turns(store, { name: "Halfwild", port: 0, agent: { id: "claude" } }, () => {}, { agent: { ...fake({ id: "fake" }), id: "claude", async *run(turn) { sent.push(turn); yield { type: "text", text: "ok" }; } } });
  const made = turns.branch(store.message(reply)!);
  await turns.send(made.id, { text: "why?", clientId: "c-1" }, { emit: () => {}, connected: () => true });
  assert.deepEqual(sent[0].history, [{ role: "agent", text: "Bring a trowel." }]);
  assert.equal(await turns.hello({ emit: () => {}, connected: () => true }), true, "and the hello is still owed at home");
});

test("a data.db from before branching gains what it needs", () => {
  const path = join(temp("halfwild branch"), "data.db");
  const old = new DatabaseSync(path);
  old.exec(`create table messages (id text primary key, thread_id text, role text, at text, text text, markdown text, cards text, client_id text, duration_ms integer);
    insert into messages (id, thread_id, role, at, text, client_id) values ('m_old', 'messages', 'person', '2026-11-10T15:30:00Z', 'hi', 'old-0001');`);
  old.close();
  const store = new Store(path, "Halfwild");
  const made = store.branch(store.message("m_old")!, { name: "Hi", preview: "hi", practice: false });
  assert.deepEqual(messageJSON(store.messages("messages", 1).rows[0]).branches, [{ threadId: made.id, title: "Hi" }]);
});
