// One turn per clientId, one turn at a time per thread, and a Stop that stores nothing.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { startServer, call, send, names, sleep, type Running, type Event } from "./helpers.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

const agentReplies = async (thread = "messages") =>
  (await call(s, "GET", `threads/${thread}/messages?limit=200`)).body.messages.filter((m: any) => m.role === "agent");

/** Resolves once the stream has sent an event matching `pick`. */
function waitFor(events: Event[], pick: (e: Event) => boolean): Promise<void> {
  return new Promise((resolve) => {
    const tick = setInterval(() => { if (events.some(pick)) { clearInterval(tick); resolve(); } }, 10);
  });
}

test("the same clientId after the answer replays it: same ids, no second turn", async () => {
  const first = await send(s, "messages", { text: "hello", clientId: "idem-0001" });
  const again = await send(s, "messages", { text: "hello", clientId: "idem-0001" });
  assert.deepEqual(names(again), ["accepted", "delta", "done"]);
  assert.equal(again[0].data.id, first[0].data.id);
  assert.equal(again.at(-1)!.data.id, first.at(-1)!.data.id);
  assert.equal(again[1].data.markdown, first.filter((e) => e.event === "delta").at(-1)!.data.markdown);
  const people = (await call(s, "GET", "threads/messages/messages?limit=200")).body.messages.filter((m: any) => m.role === "person" && m.text === "hello");
  assert.equal(people.length, 1);
  assert.equal((await agentReplies()).filter((m: any) => m.id === first.at(-1)!.data.id).length, 1);
});

test("the same clientId while its turn runs joins that turn instead of starting another", async () => {
  const before = (await agentReplies()).length;
  const a: Event[] = [];
  const first = send(s, "messages", { text: "slow one", clientId: "idem-0002" }, (e) => a.push(e));
  await waitFor(a, (e) => e.event === "delta");
  const second = await send(s, "messages", { text: "slow one", clientId: "idem-0002" });
  const firstEvents = await first;
  assert.equal(second[0].data.id, firstEvents[0].data.id);
  assert.equal(second.at(-1)!.event, "done");
  assert.equal(second.at(-1)!.data.id, firstEvents.at(-1)!.data.id);
  assert.equal((await agentReplies()).length, before + 1);
});

test("a second send on a busy thread waits its turn, then gets its own reply", async () => {
  const a: Event[] = [];
  const first = send(s, "messages", { text: "slow again", clientId: "idem-0003" }, (e) => a.push(e));
  await waitFor(a, (e) => e.event === "status");
  const second = await send(s, "messages", { text: "and this", clientId: "idem-0004" });
  const firstEvents = await first;
  assert.deepEqual(second.slice(0, 2).map((e) => e.event), ["accepted", "queued"]);
  assert.equal(second[1].data.behind, "home");
  assert.equal(second.at(-1)!.event, "done");
  assert.equal(firstEvents.at(-1)!.event, "done");
  const replies = await agentReplies();
  const order = replies.map((m: any) => m.id);
  assert.ok(order.indexOf(firstEvents.at(-1)!.data.id) < order.indexOf(second.at(-1)!.data.id), "the first reply lands first");
});

test("Stop ends a running turn and stores nothing, even when the model ends quietly", async () => {
  const before = (await agentReplies()).length;
  const a: Event[] = [];
  const running = send(s, "messages", { text: "slow and stopped", clientId: "idem-0005" }, (e) => a.push(e));
  await waitFor(a, (e) => e.event === "delta");
  assert.deepEqual((await call(s, "POST", "threads/messages/stop", { clientId: "idem-0005" })).body, { stopped: true });
  const events = await running;
  assert.equal(events.at(-1)!.event, "error");
  assert.equal(events.at(-1)!.data.stopped, true);
  await sleep(200);
  assert.equal((await agentReplies()).length, before);
  assert.deepEqual((await call(s, "POST", "threads/messages/stop", { clientId: "idem-0005" })).body, { stopped: false });
});

test("Stop on a send still waiting in line ends it at once, before the turn ahead finishes", async () => {
  const a: Event[] = [];
  const first = send(s, "messages", { text: "slow first", clientId: "idem-0006" }, (e) => a.push(e));
  await waitFor(a, (e) => e.event === "status");
  const b: Event[] = [];
  const waiting = send(s, "messages", { text: "never runs", clientId: "idem-0007" }, (e) => b.push(e));
  await waitFor(b, (e) => e.event === "queued");
  assert.equal((await call(s, "POST", "threads/messages/stop", { clientId: "idem-0007" })).body.stopped, true);
  const stopped = await waiting;
  assert.equal(stopped.at(-1)!.data.stopped, true);
  assert.ok(!stopped.some((e) => e.event === "delta"));
  assert.ok(!a.some((e) => e.event === "done"), "the stopped send ended while the slow one was still going");
  assert.equal((await first).at(-1)!.event, "done");
});

test("a retry after a failed turn runs again on the same stored message, without a copy", async () => {
  const failed = await send(s, "messages", { text: "fail:busy", clientId: "idem-0008" });
  assert.equal(failed.at(-1)!.event, "error");
  const retried = await send(s, "messages", { text: "fail:busy", clientId: "idem-0008" });
  assert.equal(retried[0].data.id, failed[0].data.id);
  const copies = (await call(s, "GET", "threads/messages/messages?limit=200")).body.messages.filter((m: any) => m.text === "fail:busy");
  assert.equal(copies.length, 1);
});
