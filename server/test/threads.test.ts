// Threads, more (rename, pin, archive, unread) and search, against a running server on the fake model.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { startServer, call, send, type Running } from "./helpers.ts";
import { searchWords, plainWords } from "../store.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

test("health lists threads.manage and search", async () => {
  const { body } = await call(s, "GET", "health");
  assert.ok(body.features.includes("threads.manage"));
  assert.ok(body.features.includes("search"));
});

test("a thread is renamed, pinned and archived, and answers as stored", async () => {
  const made = (await call(s, "POST", "threads", { title: "Garden" })).body;
  assert.equal(made.pinned, false);
  assert.equal(made.archived, false);
  assert.equal(made.unread, 0);

  const renamed = await call(s, "PATCH", `threads/${made.id}`, { title: "  Vegetable garden " });
  assert.equal(renamed.status, 200);
  assert.equal(renamed.body.title, "Vegetable garden");
  assert.equal(renamed.body.pinned, false);

  const pinned = await call(s, "PATCH", `threads/${made.id}`, { pinned: true, archived: true });
  assert.deepEqual([pinned.body.title, pinned.body.pinned, pinned.body.archived], ["Vegetable garden", true, true]);

  const listed = (await call(s, "GET", "threads")).body.threads.find((t: any) => t.id === made.id);
  assert.deepEqual([listed.pinned, listed.archived], [true, true]);
});

test("a rename without words, a flag that isn't true or false, and archiving home are refused in words", async () => {
  const made = (await call(s, "POST", "threads", {})).body;
  for (const [patch, words] of [[{ title: "  " }, /needs a name/], [{ pinned: "yes" }, /true or false/]] as const) {
    const res = await call(s, "PATCH", `threads/${made.id}`, patch);
    assert.equal(res.status, 400);
    assert.match(res.body.error, words);
  }
  const home = await call(s, "PATCH", "threads/messages", { archived: true });
  assert.equal(home.status, 400);
  assert.match(home.body.error, /home thread/);
  assert.equal((await call(s, "PATCH", "threads/messages", { pinned: true })).body.pinned, true);
  assert.equal((await call(s, "PATCH", "threads/t_missing", { title: "x" })).status, 410);
});

test("unseen counts a reply once, read clears it, and the badge leaves out archived threads", async () => {
  const a = (await call(s, "POST", "threads", { title: "Unread A" })).body;
  const b = (await call(s, "POST", "threads", { title: "Unread B" })).body;
  const before = (await call(s, "POST", `threads/${a.id}/unseen`, { message: "m_a1" })).body.badge;
  assert.equal((await call(s, "POST", `threads/${a.id}/unseen`, { message: "m_a1" })).body.badge, before);
  assert.equal((await call(s, "POST", `threads/${a.id}/unseen`, { message: "m_a2" })).body.badge, before + 1);
  assert.equal((await call(s, "POST", `threads/${b.id}/unseen`, { message: "m_b1" })).body.badge, before + 2);

  const unreadOf = async (id: string) => (await call(s, "GET", "threads")).body.threads.find((t: any) => t.id === id).unread;
  assert.equal(await unreadOf(a.id), 2);
  assert.equal(await unreadOf(b.id), 1);

  await call(s, "PATCH", `threads/${b.id}`, { archived: true });
  assert.equal((await call(s, "POST", `threads/${a.id}/unseen`, { message: "m_a2" })).body.badge, before + 1);

  assert.equal((await call(s, "POST", `threads/${a.id}/read`)).status, 200);
  assert.equal(await unreadOf(a.id), 0);
  assert.equal(await unreadOf(b.id), 1);
  assert.equal((await call(s, "POST", "threads/t_missing/read")).status, 410);
});

test("a reply nobody watched land counts as unread", async () => {
  const t = (await call(s, "POST", "threads", { title: "Away" })).body;
  const controller = new AbortController();
  const res = await fetch(`${s.base}threads/${t.id}/messages`, {
    method: "POST", signal: controller.signal,
    headers: { authorization: `Bearer ${s.token}`, "content-type": "application/json", accept: "text/event-stream" },
    body: JSON.stringify({ text: "slow one", clientId: "unread-away-0001" }),
  });
  const reader = res.body!.getReader();
  await reader.read();
  controller.abort();
  for (let i = 0; i < 40; i++) {
    const row = (await call(s, "GET", "threads")).body.threads.find((x: any) => x.id === t.id);
    if (row.unread === 1) return;
    await new Promise((r) => setTimeout(r, 250));
  }
  assert.fail("the reply wasn't counted unread");
});

test("search finds words in either side of a conversation, by the start of a word, with its thread", async () => {
  const t = (await call(s, "POST", "threads", { title: "Teeth" })).body;
  await send(s, t.id, { text: "The dentist moved me to Thursday", clientId: "search-0001" });
  const { status, body } = await call(s, "GET", "search/messages?q=dentis%20thurs&limit=5");
  assert.equal(status, 200);
  const mine = body.hits.find((h: any) => h.role === "person");
  assert.equal(mine.threadId, t.id);
  assert.equal(mine.threadTitle, "Teeth");
  assert.match(mine.messageId, /^m_/);
  assert.match(mine.snippet, /dentist moved me/);
  assert.ok(!Number.isNaN(Date.parse(mine.at)));
  // The fake model says the words back, so the reply is found too.
  assert.ok(body.hits.some((h: any) => h.role === "agent" && h.threadId === t.id));
});

test("search takes punctuation and quotes without breaking, and an empty search finds nothing", async () => {
  for (const q of ['"', "AND OR NOT", "dentist)", "*", "  ", "\0", "den\0tist"]) {
    const res = await call(s, "GET", `search/messages?q=${encodeURIComponent(q)}`);
    assert.equal(res.status, 200, q);
    assert.ok(Array.isArray(res.body.hits), q);
  }
  assert.deepEqual((await call(s, "GET", "search/messages?q=")).body.hits, []);
});

test("a limit that isn't a whole number still answers", async () => {
  for (const limit of ["2.5", "0.2", "-3", "Infinity", "many", ""]) {
    for (const path of ["search/messages?q=dentist&", "threads/messages/messages?"]) assert.equal((await call(s, "GET", `${path}limit=${limit}`)).status, 200, path + limit);
  }
});

test("search words: markdown marks and links are left out; each word is a quoted prefix", () => {
  assert.equal(plainWords("It opens at **8**. [Map](https://example.com)\n\n```card\n{}\n```"), "It opens at 8. Map");
  assert.equal(plainWords("[Wren](https://example.com/Wren_(bird)) sings (at dawn), and [so](https://example.com) (do) finches"), "Wren sings (at dawn), and so (do) finches", "an address may have brackets in it");
  assert.deepEqual(searchWords('den "tist'), { match: '"den"* "tist"*', inside: [] });
  assert.deepEqual(searchWords("   "), { match: "", inside: [] });
});

test("a name cut where an emoji sits keeps the whole emoji", async () => {
  const made = (await call(s, "POST", "threads", {})).body;
  const renamed = await call(s, "PATCH", `threads/${made.id}`, { title: "x".repeat(199) + "\u{1f331} and more" });
  assert.equal(renamed.body.title, "x".repeat(199) + "\u{1f331}");
  // The same as one that starts with a name.
  assert.equal((await call(s, "POST", "threads", { title: "x".repeat(199) + "\u{1f331} and more" })).body.title, renamed.body.title);
});
