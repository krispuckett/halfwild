// A whole turn over the event stream, with the fake model, against a running server.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { startServer, call, send, names, fixture, type Running } from "./helpers.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

test("health names the fake model and lists the features this server answers", async () => {
  const { status, body } = await call(s, "GET", "health");
  assert.equal(status, 200);
  assert.equal(body.ok, true);
  assert.equal(body.name, "Halfwild");
  assert.equal(body.model, "fake");
  for (const name of ["threads.manage", "search", "images", "files", "memos"]) assert.ok(body.features.includes(name), name);
  assert.ok(!Number.isNaN(Date.parse(body.now)));
});

test("a wrong token gets a plain 404", async () => {
  assert.equal((await call(s, "GET", "health", undefined, "nope")).status, 404);
});

test("a send streams accepted, status, the reply, a card and done, and the reply is stored", async () => {
  const events = await send(s, "messages", {
    text: "give me a checklist", clientId: "turn-test-0001",
    images: [fixture("sky.jpg"), fixture("sky.png")], imageText: ["EXIT", ""], files: [{ name: "plan.pdf", data: fixture("market.pdf") }],
  });
  assert.deepEqual(names(events), ["accepted", "status", "delta", "card", "done"]);
  const final = events.filter((e) => e.event === "delta").at(-1)!.data.markdown as string;
  assert.match(final, /practice replies/);
  assert.match(final, /give me a checklist/);
  assert.match(final, /2 photos/);
  assert.match(final, /EXIT/);
  assert.match(final, /plan\.pdf \(as a PDF\)/);
  assert.doesNotMatch(final, /```/);
  assert.equal(events.find((e) => e.event === "card")!.data.type, "checklist");

  const { body } = await call(s, "GET", "threads/messages/messages?limit=10");
  const done = events.at(-1)!.data;
  const stored = body.messages.find((m: any) => m.id === done.id);
  assert.equal(stored.role, "agent");
  assert.equal(stored.markdown, final);
  assert.equal(stored.cards[0].type, "checklist");
  assert.equal(body.messages.find((m: any) => m.id === events[0].data.id).text, "give me a checklist\n\nAttached: plan.pdf");
});

test("a reply to a message says back what it answers, and the quote is there on reload", async () => {
  const id = (await call(s, "GET", "threads/messages/messages?limit=1")).body.messages[0].id;
  const quote = { id, role: "agent", excerpt: "practice replies", passage: true };
  const events = await send(s, "messages", { text: "what's this?", clientId: "turn-quote-0001", quote });
  assert.match(events.filter((e) => e.event === "delta").at(-1)!.data.markdown, /You asked about these words of mine: "practice replies"/);
  const { body } = await call(s, "GET", "threads/messages/messages?limit=2");
  assert.deepEqual(body.messages[0].quote, quote);
});

test("a choice card, and a search step with its tool", async () => {
  const events = await send(s, "messages", { text: "search, then pick one", clientId: "turn-test-0002" });
  assert.ok(events.some((e) => e.event === "status" && e.data.tool === "Web search" && e.data.text === "Searching the web"));
  assert.equal(events.find((e) => e.event === "card")!.data.type, "choice");
});

test("errors from the agent arrive as the error event in plain words, and store no reply", async () => {
  const cases: [string, RegExp, boolean][] = [
    ["fail:auth", /didn't accept the key/, true],
    ["fail:billing", /^Your practice agent account is out of credit\.$/, true],
    ["fail:offline", /^Your Mac couldn't reach the practice agent\./, true],
    ["fail:busy", /having trouble right now/, true],
    ["fail:rate_limit", /asked for a short break/, true],
    ["fail:model", /doesn't have a model called fake/, true],
    ["fail:empty", /came back empty/, true],
    ["fail:crash", /didn't go through/, true],
  ];
  for (const [text, words, retryable] of cases) {
    const events = await send(s, "messages", { text, clientId: `turn-err-${text.slice(5)}` });
    const last = events.at(-1)!;
    assert.equal(last.event, "error", text);
    assert.match(last.data.message, words, text);
    assert.equal(last.data.retryable, retryable, text);
    assert.equal(last.data.code, text === "fail:crash" ? "unknown" : text.slice(5), text);
    assert.ok(!events.some((e) => e.event === "done"), text);
  }
  const { body } = await call(s, "GET", "threads/messages/messages?limit=200");
  assert.ok(!body.messages.some((m: any) => m.role === "agent" && /API Error|Invalid API key/.test(m.markdown)));
});

test("threads: make one, list it, send into it; a send to a missing thread is refused", async () => {
  const made = await call(s, "POST", "threads", { title: "Garden" });
  assert.equal(made.body.title, "Garden");
  const list = await call(s, "GET", "threads");
  assert.equal(list.body.threads[0].id, made.body.id);
  const events = await send(s, "messages".replace("messages", made.body.id), { text: "hello", clientId: "turn-test-0003" });
  assert.equal(events.at(-1)!.event, "done");
  assert.equal((await call(s, "POST", "threads/t_missing/messages", { text: "x", clientId: "turn-test-0004" })).status, 410);
});

test("a body that isn't JSON gets 400 with words", async () => {
  const res = await fetch(s.base + "threads", { method: "POST", headers: { authorization: `Bearer ${s.token}` }, body: "{nope" });
  assert.equal(res.status, 400);
  assert.ok((await res.json()).error);
});

test("devices: a hex token is kept, anything else is refused", async () => {
  assert.equal((await call(s, "POST", "devices", { apnsToken: "a1".repeat(32) })).status, 200);
  assert.equal((await call(s, "POST", "devices", { apnsToken: "not hex" })).status, 400);
});
