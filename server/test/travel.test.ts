// Away from the Mac: what someone asks for in another zone is read, kept and said back on their own clock.
import { test, before, after, mock } from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { call, makeHome, send as post, sleep, startIn, temp, type Running } from "./helpers.ts";
import { Store } from "../store.ts";
import { Turns } from "../turn.ts";
import { Todos, pingPayload, readDue, timeNote } from "../todos.ts";
import { Zone } from "../zone.ts";
import { fake } from "../agents/fake.ts";
import { AgentError, type AgentEvent, type Turn } from "../agents/agent.ts";

// The Mac stays in Denver, whatever zone the tests run in.
const own = process.env.TZ;
process.env.TZ = "America/Denver";
let s: Running;
before(async () => { s = await startIn(await makeHome()); });
after(async () => {
  await s.stop();
  mock.timers.reset();
  if (own === undefined) delete process.env.TZ; else process.env.TZ = own;
});

const utc = (at: string) => new Date(at).toISOString().slice(0, 16);

/** A thread at a moment that stands still, and an agent that does what `run` says. `sent` is each turn it was given. */
function bench(now: string, run: (turn: Turn, tool: (name: string, args: object) => string) => string | void | AsyncIterable<AgentEvent>) {
  mock.timers.reset();
  mock.timers.enable({ apis: ["Date"], now: new Date(now) });
  const store = new Store(join(temp("halfwild travel"), "data.db"), "Halfwild");
  const todos = new Todos(store.db);
  const sent: Turn[] = [];
  const turns = new Turns(store, { name: "Halfwild", port: 0, agent: { id: "fake" } }, () => {}, { todos, agent: { ...fake({ id: "fake" }), async *run(turn) {
    sent.push(turn);
    const said = run(turn, (name, args) => turn.tools.find((t) => t.name === name)!.run(args));
    if (said && typeof said !== "string") return yield* said;
    yield { type: "text", text: said || "ok" };
  } } });
  const send = async (text: string, timeZone?: unknown, more: object = {}) => {
    const heard: { event: string; data: any }[] = [];
    await turns.send("messages", { text, clientId: "c-" + text, ...(timeZone === undefined ? {} : { timeZone }), ...more } as any,
      { emit: (event, data) => { heard.push({ event, data }); }, connected: () => true });
    return heard;
  };
  return { store, todos, turns, sent, send };
}

// 6:15 PM on Thursday the 24th in Denver, and already Friday in most of these.
const EVENING = "2026-12-25T01:15:00Z";

test("'tomorrow at 6' is their tomorrow and their 6, wherever they are, and what the tool says back agrees", async () => {
  for (const [zone, day, note, tomorrow, moment, back] of [
    ["America/New_York", "Thursday, December 24, 2026", "2026-12-24T20:15:00-05:00", "2026-12-25", "2026-12-25T23:00", "2026-12-25T18:00:00-05:00"],
    ["Asia/Tokyo", "Friday, December 25, 2026", "2026-12-25T10:15:00+09:00", "2026-12-26", "2026-12-26T09:00", "2026-12-26T18:00:00+09:00"],
    ["Asia/Kolkata", "Friday, December 25, 2026", "2026-12-25T06:45:00+05:30", "2026-12-26", "2026-12-26T12:30", "2026-12-26T18:00:00+05:30"],
    ["Pacific/Honolulu", "Thursday, December 24, 2026", "2026-12-24T15:15:00-10:00", "2026-12-25", "2026-12-26T04:00", "2026-12-25T18:00:00-10:00"],
    // An older app says nothing, and one that says something odd is heard as saying nothing.
    [undefined, "Thursday, December 24, 2026", "2026-12-24T18:15:00-07:00", "2026-12-25", "2026-12-26T01:00", "2026-12-25T18:00:00-07:00"],
    ["Nowhere/Land", "Thursday, December 24, 2026", "2026-12-24T18:15:00-07:00", "2026-12-25", "2026-12-26T01:00", "2026-12-25T18:00:00-07:00"],
  ] as const) {
    const { send, sent, todos } = bench(EVENING, (_turn, tool) => tool("todo_add", { title: "Call Ana", due: `${tomorrow}T18:00` }) + tool("todo_list", {}));
    const heard = await send("remind me tomorrow at 6 to call Ana", zone);
    const [time] = sent[0].message.notes;
    assert.ok(time.startsWith(`It's now ${day} at `) && time.includes(`(${note}, `), `${zone}: ${time}`);
    assert.equal(time.includes("This Mac's own clock is on America/Denver time"), Boolean(zone && zone !== "Nowhere/Land"), time);
    const [row] = todos.list();
    assert.equal(utc(row.ping_at), moment, zone);
    assert.equal(heard.findLast((e) => e.event === "delta")!.data.markdown.split(back).length, 3, `${zone}: said when it's added and when it's listed`);
    // The card, the list the phone reads and the ping are one moment.
    const card = heard.find((e) => e.event === "card")!.data;
    assert.deepEqual([utc(card.due), utc(todos.json(row).moment!.at)], [moment, moment]);
  }
});

test("a day with no time pings at 9 in the morning where it was asked for", async () => {
  for (const [zone, moment] of [["America/New_York", "2026-12-26T14:00"], ["Asia/Tokyo", "2026-12-26T00:00"], ["Asia/Kathmandu", "2026-12-26T03:15"], [undefined, "2026-12-26T16:00"]] as const) {
    const { send, todos } = bench(EVENING, (_turn, tool) => tool("todo_add", { title: "Buy film", due: "2026-12-26" }));
    await send("buy film on Saturday", zone);
    assert.deepEqual([todos.list()[0].due, utc(todos.list()[0].ping_at)], ["2026-12-26", moment], zone);
  }
});

test("the night the clocks change where they are, and not at home", async () => {
  // London goes forward on March 28, 2027 at 1:00, and back on October 31 at 2:00. Denver does neither then.
  for (const [now, due, back] of [
    ["2027-03-27T20:00:00Z", "2027-03-28T01:30", "2027-03-28T02:30:00+01:00"], ["2027-03-27T20:00:00Z", "2027-03-28T09:00", "2027-03-28T09:00:00+01:00"],
    ["2027-10-30T20:00:00Z", "2027-10-31T01:30", "2027-10-31T01:30:00+01:00"], ["2027-10-30T20:00:00Z", "2027-10-31T09:00", "2027-10-31T09:00:00+00:00"],
  ]) {
    const { send, todos } = bench(now, (_turn, tool) => tool("todo_add", { title: "Catch the ferry", due }));
    const heard = await send("the ferry", "Europe/London");
    assert.equal(utc(todos.list()[0].ping_at), utc(back), due);
    assert.ok(heard.findLast((e) => e.event === "delta")!.data.markdown.includes(`(due ${back})`), due);
  }
});

test("an alert that's set keeps its moment when they travel, and is said on the clock where they are now", async () => {
  const { send, sent, todos } = bench(EVENING, (turn, tool) => (turn.message.text === "home" ? tool("todo_add", { title: "Call Mom", due: "2026-12-25T18:00" }) : tool("todo_list", {})));
  await send("home");
  const [{ id, ping_at }] = todos.list();
  assert.equal(utc(ping_at), "2026-12-26T01:00");
  const heard = await send("what's on?", "Asia/Tokyo", { reminderId: id });
  assert.match(heard.findLast((e) => e.event === "delta")!.data.markdown, /Call Mom \(due 2026-12-26T10:00:00\+09:00\)/);
  assert.match(sent[1].message.notes.join("\n"), /ping for their to-do "Call Mom" \(id t-\w+, due 2026-12-26T10:00:00\+09:00, open\)/);
  assert.equal(todos.get(id)!.ping_at, ping_at);
});

test("each message goes by its own zone: one written before a flight, two at once, and one tried again", async () => {
  let fail = true;
  const { send, sent, todos } = bench(EVENING, async function* (turn: Turn) {
    await sleep(20);
    turn.tools.find((t) => t.name === "todo_add")!.run({ title: turn.message.text, due: "2026-12-26T09:00" });
    if (turn.message.text === "again" && fail) { fail = false; throw new Error("the line dropped"); }
    yield { type: "text", text: "ok" };
  } as any);
  // The first was written in New York and waited in the phone's outbox until Tokyo.
  await Promise.all([send("from the airport", "America/New_York"), send("on landing", "Asia/Tokyo"), send("from the Mac")]);
  assert.equal((await send("again", "Asia/Kathmandu")).at(-1)!.event, "error");
  assert.equal((await send("again", "Asia/Kathmandu")).at(-1)!.event, "done");
  assert.deepEqual(Object.fromEntries(todos.list().map((t) => [t.title, utc(t.ping_at)])),
    { "from the airport": "2026-12-26T14:00", "on landing": "2026-12-26T00:00", "from the Mac": "2026-12-26T16:00", again: "2026-12-26T03:15" });
  assert.deepEqual(sent.map((t) => t.message.notes[0].match(/, ([\w/]+)\)/)![1]).slice(0, 3), ["America/New_York", "Asia/Tokyo", "America/Denver"]);
});

test("a to-do set on a trip and pinging back home offers home's evening, and the trip is kept nowhere", async () => {
  const { send, todos, store } = bench(EVENING, (_turn, tool) => tool("todo_add", { title: "Call Ana", due: "2027-01-06T04:00" }));
  await send("remind me at 4 on Wednesday morning", "Asia/Tokyo");
  const [row] = todos.list();
  assert.equal(utc(row.ping_at), "2027-01-05T19:00", "noon on Tuesday in Denver");
  // Worked out in Tokyo, "This evening" was 2 AM at home. The offset is what the phone tells the clock by.
  const later = (pingPayload("Halfwild", todos.json(row, new Date(row.ping_at))) as any).later;
  assert.deepEqual(later.map((l: any) => [l.label, l.moment.at]), [
    ["In an hour", "2027-01-05T13:00:00-07:00"], ["This evening", "2027-01-05T18:00:00-07:00"],
    ["Tomorrow morning", "2027-01-06T09:00:00-07:00"], ["This weekend", "2027-01-09T10:00:00-07:00"],
  ]);
  const everything = JSON.stringify(["messages", "threads", "todos", "todo_changes", "agent_sessions"].map((t) => store.db.prepare(`select * from ${t}`).all()));
  assert.ok(everything.includes("Call Ana") && !everything.includes("Tokyo"));
});

test("in the hour that comes twice, a time still to come is the second one", async () => {
  // New York on November 7, 2027: 1:30 AM for the second time.
  const { send, todos } = bench("2027-11-07T06:30:00Z", (turn, tool) => tool("todo_add", { title: turn.message.text, due: turn.message.text }));
  const heard = await send("2027-11-07T01:50", "America/New_York");
  assert.equal(utc(todos.list()[0].ping_at), "2027-11-07T06:50");
  assert.match(heard.findLast((e) => e.event === "delta")!.data.markdown, /due 2027-11-07T01:50:00-05:00\)$/);
  // Before the first of them, it's the first.
  mock.timers.setTime(Date.parse("2027-11-07T04:00:00Z"));
  assert.equal(utc(readDue("2027-11-07T01:50", new Zone("America/New_York")).pingAt.toISOString()), "2027-11-07T05:50");
});

test("a place with the Mac's own time is not spoken of as away", () => {
  const now = new Date(EVENING);
  assert.match(timeNote(now, new Zone("Asia/Tokyo")), /This Mac's own clock is on America\/Denver time/);
  for (const same of ["US/Mountain", "America/Boise"]) assert.doesNotMatch(timeNote(now, new Zone(same)), /This Mac/, same);
});

test("a day moved to the same day in another zone pings at the new 9 in the morning, and Undo puts the old one back", async () => {
  const { send, todos } = bench(EVENING, (turn, tool) => (turn.message.text === "add" ? tool("todo_add", { title: "Buy film", due: "2026-12-26" })
    : tool("todo_move", { id: todos.list()[0].id, due: "2026-12-26" })));
  await send("add");
  const heard = await send("make that my Saturday here", "Asia/Tokyo");
  assert.equal(utc(todos.list()[0].ping_at), "2026-12-26T00:00");
  const card = heard.find((e) => e.event === "card")!.data;
  assert.equal(todos.update(card, "undo").state, "undone");
  assert.equal(utc(todos.list()[0].ping_at), "2026-12-26T16:00");
  assert.equal(todos.update(card, "redo").state, "applied");
  assert.equal(utc(todos.list()[0].ping_at), "2026-12-26T00:00");
});

test("a day's to-do pings at 9 in the morning where they are by then, and one with a time keeps its moment", () => {
  const { todos } = bench("2027-01-04T03:00:00Z", () => {});
  const zone = (name: string) => new Zone(name);
  const day = todos.create({ title: "Pay the rent", due: "2027-01-05", zone: zone("Asia/Tokyo") });
  const timed = todos.create({ title: "Call Mom", due: "2027-01-05T18:00", zone: zone("Asia/Tokyo") });
  const done = todos.create({ title: "Buy film", due: "2027-01-05", zone: zone("Asia/Tokyo") });
  todos.done(done.id);
  const at = (row: { id: string }) => utc(todos.get(row.id)!.ping_at);
  assert.equal(at(day), "2027-01-05T00:00");
  // Home: that was 5 PM the day before.
  todos.mornings(zone("America/Denver"));
  assert.deepEqual([at(day), at(timed)], ["2027-01-05T16:00", "2027-01-05T09:00"]);
  todos.reopen(done.id, null);
  assert.equal(at(done), "2027-01-05T16:00", "done on the trip and opened again at home");
  // Landed in London after 9 on the day: it pings at once, and only once.
  mock.timers.setTime(Date.parse("2027-01-05T12:00:00Z"));
  todos.mornings(zone("Europe/London"));
  const ringing = todos.duePings();
  assert.deepEqual(ringing.map((r) => r.title).sort(), ["Buy film", "Call Mom", "Pay the rent"]);
  // One on its way isn't moved to another morning, or it would ping twice.
  todos.mornings(zone("Pacific/Honolulu"));
  for (const row of ringing) todos.pinged(row);
  todos.mornings(zone("Pacific/Honolulu"));
  mock.timers.setTime(Date.parse("2027-01-05T20:00:00Z"));
  assert.deepEqual(todos.duePings(), []);
});

test("an Undo at home of a change made on a trip is a morning at home", async () => {
  const { send, todos } = bench("2027-01-04T03:00:00Z", (_turn, tool) => tool("todo_move", { id: todos.list()[0].id, due: "2027-01-07" }));
  todos.create({ title: "Pay the rent", due: "2027-01-06", zone: new Zone("Asia/Tokyo") });
  const card = (await send("make it Thursday", "Asia/Tokyo")).find((e) => e.event === "card")!.data;
  todos.update(card, "undo", new Zone("America/Denver"));
  assert.deepEqual([todos.list()[0].due, utc(todos.list()[0].ping_at)], ["2027-01-06", "2027-01-06T16:00"]);
  todos.update(card, "redo", new Zone("America/Denver"));
  assert.deepEqual([todos.list()[0].due, utc(todos.list()[0].ping_at)], ["2027-01-07", "2027-01-07T16:00"]);
});

test("a day asked for before a flight and sent after it pings at 9 in the morning where they landed", async () => {
  const run = (_turn: Turn, tool: (name: string, args: object) => string) => tool("todo_add", { title: "Pay the rent", due: "2027-01-06" })
    + tool("todo_move", { id: tool("todo_list", {}).split(":")[0], due: "2027-01-07" }) + tool("todo_add", { title: "Call Ana", due: "2027-01-08T18:00" });
  for (const [from, to, morning] of [
    ["America/Denver", "Asia/Tokyo", "2027-01-07T00:00"],
    // 9 has passed in Tokyo on the 7th, and is still to come where they are.
    ["Asia/Tokyo", "America/Los_Angeles", "2027-01-07T17:00"],
    [undefined, "Asia/Tokyo", "2027-01-07T00:00"],
    ["Asia/Tokyo", "Nowhere/Land", "2027-01-07T00:00"],
  ] as const) {
    const { send, sent, todos } = bench(from === "Asia/Tokyo" && to !== "Nowhere/Land" ? "2027-01-07T00:30:00Z" : "2027-01-05T20:00:00Z", run);
    await send("pay the rent on the 7th", from, { phoneZone: to });
    const [rent, call] = todos.list();
    assert.deepEqual([rent.due, utc(rent.ping_at), rent.pinged], ["2027-01-07", morning, 0], `${from} to ${to}`);
    // The words were written there: a time in them is on that clock, and so is what the agent's told.
    assert.equal(utc(call.ping_at), from === "Asia/Tokyo" ? "2027-01-08T09:00" : "2027-01-09T01:00");
    assert.match(sent[0].message.notes[0], new RegExp(from ?? "America/Denver"));
  }
});

test("a day asked for before a flight on past its 9 pings as it lands", async () => {
  for (const [name, run] of [
    ["added", (_turn, tool) => tool("todo_add", { title: "Pay the rent", due: "2027-01-06" })],
    ["moved", (_turn, tool) => tool("todo_add", { title: "Pay the rent", due: "2027-01-09" }) && tool("todo_move", { id: tool("todo_list", {}).split(":")[0], due: "2027-01-06" })],
  ] as [string, (turn: Turn, tool: (name: string, args: object) => string) => string][]) {
    // 4 PM on the 6th in Tokyo, and still the 5th in Los Angeles, where it was written.
    const { send, todos } = bench("2027-01-06T07:00:00Z", run);
    const heard = await send("pay the rent on the 6th", "America/Los_Angeles", { phoneZone: "Asia/Tokyo" });
    assert.doesNotMatch(heard.findLast((e) => e.event === "delta")!.data.markdown, /won't ping/, name);
    mock.timers.setTime(Date.parse("2027-01-06T07:00:15Z"));
    assert.deepEqual(todos.duePings().map((r) => r.due), ["2027-01-06"], name);
  }
});

test("a to-do put back after a flight home pings for the morning still ahead there", () => {
  const { todos } = bench("2027-01-04T03:00:00Z", () => {});
  const { id } = todos.create({ title: "Pay the rent", due: "2027-01-06", zone: new Zone("Asia/Tokyo") });
  todos.remove(id);
  // 6 PM on the 5th in Denver, and 9 on the 6th has passed in Tokyo.
  mock.timers.setTime(Date.parse("2027-01-06T01:00:00Z"));
  const back = todos.reopen(id, null, new Zone("America/Denver"));
  assert.deepEqual([utc(back.ping_at), back.pinged], ["2027-01-06T16:00", 0]);
});

test("an Undo after 9 where they are now never pings for the morning it puts back", async () => {
  const { send, todos } = bench("2027-01-04T03:00:00Z", (_turn, tool) => tool("todo_move", { id: todos.list()[0].id, due: "2027-01-20" }));
  todos.create({ title: "Pay the rent", due: "2027-01-06", zone: new Zone("America/Denver") });
  const card = (await send("make it the 20th", "America/Denver")).find((e) => e.event === "card")!.data;
  // 2 PM on the 6th in Tokyo, where 9 has passed. In Denver it's still ahead.
  mock.timers.setTime(Date.parse("2027-01-06T05:00:00Z"));
  todos.mornings(new Zone("Asia/Tokyo"));
  todos.update(card, "undo", new Zone("Asia/Tokyo"));
  assert.equal(todos.list()[0].due, "2027-01-06");
  assert.deepEqual(todos.duePings(), []);
});

test("a move tried again after a flight still puts back the day before the first one", () => {
  const { todos } = bench("2027-01-04T03:00:00Z", () => {});
  const denver = new Zone("America/Denver");
  const { id } = todos.create({ title: "Pay the rent", due: "2027-01-06", zone: denver });
  const card = { action: "move", id, due: "2027-01-20" };
  todos.change(id, "move", card, denver);
  todos.mornings(new Zone("Asia/Tokyo"));
  todos.change(id, "move", card, denver);
  todos.update(card, "undo", new Zone("Asia/Tokyo"));
  assert.deepEqual([todos.list()[0].due, utc(todos.list()[0].ping_at)], ["2027-01-06", "2027-01-06T00:00"]);
});

test("when a plan's limit comes back is said on their clock too", async () => {
  const { send } = bench(EVENING, async function* () { throw new AgentError("rate_limit", "", "plan", new Date("2026-12-25T05:30:00Z")); } as any);
  assert.match((await send("hi", "Asia/Tokyo")).at(-1)!.data.message, /It comes back at 2:30 PM\./);
  assert.match((await send("hello")).at(-1)!.data.message, /It comes back at 10:30 PM\./);
});

test("the first hello goes by the phone's clock", async () => {
  const { turns, sent } = bench(EVENING, () => "Hi.");
  await turns.hello({ emit: () => {}, connected: () => true }, "Asia/Tokyo");
  assert.match(sent[0].message.notes[0], /^It's now Friday, December 25, 2026 at 10:15 AM/);
});

// MARK: Over the wire

test("a send over HTTP is answered on the phone's clock, and the log never says where that is", async () => {
  mock.timers.reset();
  for (const [zone, offset] of [["Asia/Tokyo", "+09:00"], ["Asia/Kathmandu", "+05:45"], ["America/Phoenix", "-07:00"]]) {
    const events = await post(s, "messages", { text: "remind me to call Ana tomorrow at 9:30am", clientId: `travel-${zone}`, timeZone: zone });
    const { due } = events.find((e) => e.event === "card")!.data;
    assert.equal(new Date(Date.parse(due) + minutes(offset)).toISOString().slice(11, 16), "09:30", `${zone}: ${due}`);
  }
  assert.doesNotMatch(s.log(), /Tokyo|Kathmandu|Phoenix/);
});

/** An offset like "+05:45" in milliseconds. */
const minutes = (offset: string) => (offset[0] === "-" ? -1 : 1) * (Number(offset.slice(1, 3)) * 60 + Number(offset.slice(4))) * 60_000;

test("a to-do typed on the phone: its day and a time without an offset are the phone's", async () => {
  const typed = async (clientId: string, body: object) => (await call(s, "POST", "reminders", { clientId, title: "Pack", ...body })).body.reminder;
  const pingAt = (id: string) => {
    const db = new DatabaseSync(join(s.home, "data.db"), { readOnly: true });
    try { return utc((db.prepare("select ping_at from todos where id = ?").get(id) as any).ping_at); } finally { db.close(); }
  };
  const day = await typed("travel-typed-1", { due: "2030-05-04", timeZone: "Asia/Tokyo" });
  assert.deepEqual([day.due, pingAt(day.id)], ["2030-05-04", "2030-05-04T00:00"]);
  assert.equal(utc((await typed("travel-typed-2", { due: "2030-05-04T17:00", timeZone: "Asia/Kolkata" })).due), "2030-05-04T11:30");
  assert.equal(utc((await typed("travel-typed-3", { due: "2030-05-04T17:00-04:00", timeZone: "Asia/Kolkata" })).due), "2030-05-04T21:00", "an offset wins");
  assert.equal(utc((await typed("travel-typed-4", { due: "2030-05-04T17:00" })).due), "2030-05-04T23:00", "an older app");

  // A new day from its page, Later, and an Undo, each from where the phone is then.
  await call(s, "PATCH", `reminders/${day.id}`, { due: "2030-05-05", timeZone: "America/New_York" });
  assert.equal(pingAt(day.id), "2030-05-05T13:00");
  const later = (await call(s, "POST", `reminders/${day.id}/later`, { moment: { kind: "time", at: "2030-05-06T08:00" }, timeZone: "Pacific/Auckland" })).body.reminder;
  assert.equal(utc(later.due), "2030-05-05T20:00");
  await call(s, "POST", `reminders/${day.id}/done`, {});
  const back = (await call(s, "POST", `reminders/${day.id}/reopen`, { moment: null, timeZone: "Asia/Tokyo" })).body.reminder;
  assert.equal(utc(back.due), "2030-05-05T20:00", "an Undo keeps the moment it had");

  // The phone's token brings the zone it's in now. An older app's doesn't, and moves nothing.
  await call(s, "PATCH", `reminders/${day.id}`, { due: "2030-05-06", timeZone: "Asia/Tokyo" });
  for (const [timeZone, moment] of [[undefined, "2030-05-06T00:00"], ["Nowhere/Land", "2030-05-06T00:00"], ["America/New_York", "2030-05-06T13:00"]]) {
    assert.equal((await call(s, "POST", "devices", { apnsToken: "ab".repeat(32), timeZone })).status, 200);
    assert.equal(pingAt(day.id), moment, String(timeZone));
  }
  assert.doesNotMatch(s.log(), /New_York|Tokyo/);
});
