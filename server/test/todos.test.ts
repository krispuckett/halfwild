// To-dos: the app's calls against a running server, the agent's tools in a turn, the pings, and the times.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { startServer, call, send, sleep, temp, type Running } from "./helpers.ts";
import { Todos, typedId, readDue, localISO, laterChoices, pingPayload, startPings, todoTools } from "../todos.ts";
import { fakeTodo } from "../agents/fake.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

const sha = (clientId: string) => "t-" + createHash("sha1").update(clientId).digest("hex").slice(0, 12);

// MARK: The app's calls

test("health lists todos", async () => {
  assert.ok((await call(s, "GET", "health")).body.features.includes("todos"));
});

test("a typed to-do lands under the id the phone works out, once however often it's sent", async () => {
  const id = sha("typed-0001");
  assert.equal(typedId("typed-0001"), id);
  const first = await call(s, "POST", "reminders", { clientId: "typed-0001", title: " Pick up the dry cleaning ", due: "2030-11-11T17:00", notes: "Two shirts" });
  assert.equal(first.status, 200);
  const r = first.body.reminder;
  assert.deepEqual([r.id, r.title, r.state, r.notes], [id, "Pick up the dry cleaning", "open", "Two shirts"]);
  assert.equal(r.moment.kind, "time");
  assert.equal(Date.parse(r.moment.at), new Date(2030, 10, 11, 17).getTime());
  assert.deepEqual(r.origin, { kind: "typed", label: "You added it" });
  assert.ok(r.later.length >= 3 && r.later.every((l: any) => l.label && l.moment.kind === "time"));

  const again = await call(s, "POST", "reminders", { clientId: "typed-0001", title: "Something else" });
  assert.equal(again.body.reminder.title, "Pick up the dry cleaning");
  const list = (await call(s, "GET", "reminders")).body.reminders;
  assert.equal(list.filter((x: any) => x.id === id).length, 1);
});

test("Done, Undo, Later, an edit and Let go, each answering the to-do as stored", async () => {
  const id = (await call(s, "POST", "reminders", { clientId: "typed-0002", title: "Water the plants", due: "2030-11-12" })).body.reminder.id;
  const listed = (await call(s, "GET", "reminders")).body.reminders.find((x: any) => x.id === id);
  assert.equal(listed.due, "2030-11-12");
  assert.equal(listed.moment, undefined);

  const done = (await call(s, "POST", `reminders/${id}/done`, {})).body.reminder;
  assert.equal(done.state, "done");
  assert.ok(done.doneAt);
  assert.ok((await call(s, "GET", "reminders")).body.reminders.some((x: any) => x.id === id && x.state === "done"));

  assert.equal((await call(s, "POST", `reminders/${id}/reopen`, { moment: null })).body.reminder.state, "open");
  const moved = (await call(s, "POST", `reminders/${id}/later`, { moment: { kind: "time", at: "2030-11-13T16:00:00Z" } })).body.reminder;
  assert.equal(Date.parse(moved.moment.at), Date.parse("2030-11-13T16:00:00Z"));

  const edited = (await call(s, "PATCH", `reminders/${id}`, { title: "Water the ferns", nextStep: "Fill the can" })).body.reminder;
  assert.deepEqual([edited.title, edited.nextStep, edited.moment.at], ["Water the ferns", "Fill the can", moved.moment.at]);
  assert.equal((await call(s, "PATCH", `reminders/${id}`, { nextStep: "" })).body.reminder.nextStep, undefined);

  assert.equal((await call(s, "POST", `reminders/${id}/letgo`, {})).body.reminder.state, "letgo");
  assert.ok(!(await call(s, "GET", "reminders")).body.reminders.some((x: any) => x.id === id));
  const late = await call(s, "POST", `reminders/${id}/later`, { moment: { kind: "time", at: "2030-11-14T09:00" } });
  assert.equal(late.status, 400);
  assert.match(late.body.error, /let go/);
});

test("Later pressed on a ping that has sat for hours moves to an hour from now, never into the past", async () => {
  const { reminder } = (await call(s, "POST", "reminders", { clientId: "todo-later-old", title: "Water the ferns", due: "2030-11-12T09:00" })).body;
  // The ping's own "In an hour", worked out when it went, two hours ago.
  const old = localISO(new Date(Date.now() - 60 * 60_000));
  const moved = (await call(s, "POST", `reminders/${reminder.id}/later`, { moment: { kind: "time", at: old } })).body.reminder;
  const ahead = (Date.parse(moved.due) - Date.now()) / 60_000;
  assert.ok(ahead > 55 && ahead <= 65, `${moved.due} is ${ahead} minutes away`);
  assert.equal(moved.moment.at, moved.due);
  // One still ahead is the one it moves to, and what can't be read is refused as before.
  const next = localISO(new Date(Date.now() + 10 * 60_000));
  assert.equal((await call(s, "POST", `reminders/${reminder.id}/later`, { moment: { kind: "time", at: next } })).body.reminder.due, next);
  assert.equal((await call(s, "POST", `reminders/${reminder.id}/later`, { moment: { kind: "place", placeId: "home" } })).status, 400);
});

test("places, the desk, a time it can't read and an unknown id are refused in words; the drop box isn't here", async () => {
  const id = (await call(s, "POST", "reminders", { clientId: "typed-0003", title: "Buy stamps" })).body.reminder.id;
  for (const moment of [{ kind: "desk" }, { kind: "place", place: "Home", arriving: true }]) {
    const res = await call(s, "POST", `reminders/${id}/later`, { moment });
    assert.equal(res.status, 400);
    assert.match(res.body.error, /time only/);
  }
  assert.equal((await call(s, "POST", "reminders", { clientId: "typed-0004", title: "At the store", placeId: "pl_1", arriving: true })).status, 400);
  const bad = await call(s, "PATCH", `reminders/${id}`, { due: "next Tuesday" });
  assert.equal(bad.status, 400);
  assert.match(bad.body.error, /isn't one the server can read/);
  assert.equal((await call(s, "POST", "reminders", { clientId: "typed-0005", title: "  " })).status, 400);
  assert.equal((await call(s, "POST", "reminders/t-000000000000/done", {})).status, 404);
  assert.equal((await call(s, "POST", "reminders/dropbox", { items: [] })).status, 404);
});

test("remove takes a to-do back; stop leaves it", async () => {
  const id = (await call(s, "POST", "reminders", { clientId: "typed-0006", title: "Return the library book" })).body.reminder.id;
  assert.equal((await call(s, "POST", `reminders/${id}/stop`, {})).body.reminder.id, id);
  assert.equal((await call(s, "POST", `reminders/${id}/remove`, {})).status, 200);
  assert.ok(!(await call(s, "GET", "reminders")).body.reminders.some((x: any) => x.id === id));
});

test("Add after Undo on a card: a to-do that was taken back comes back whole, and until then it's nowhere", async () => {
  const made = (await call(s, "POST", "reminders", { clientId: "typed-0007", title: "Oil the gate", due: "2030-11-12T09:00", notes: "Both hinges" })).body.reminder;
  const at = `reminders/${made.id}`;
  await call(s, "POST", `${at}/remove`, {});
  for (const [method, path, body] of [["POST", `${at}/done`, {}], ["POST", `${at}/letgo`, {}], ["PATCH", at, { title: "Paint the gate" }],
    ["POST", `${at}/later`, { moment: { kind: "time", at: "2030-11-13T09:00" } }]] as const) assert.equal((await call(s, method, path, body)).status, 404, path);
  const card = { type: "reminder-update", action: "complete", id: made.id, match: "Oil the gate" };
  assert.equal((await call(s, "POST", "reminders/update", { card, op: "state" })).body.state, "notFound");
  // Taken back twice, it's still there to add.
  assert.equal((await call(s, "POST", `${at}/remove`, {})).status, 200);

  const back = await call(s, "POST", `${at}/reopen`, { moment: null });
  assert.equal(back.status, 200);
  assert.deepEqual({ ...back.body.reminder, later: [] }, { ...made, later: [] });
  assert.ok((await call(s, "GET", "reminders")).body.reminders.some((x: any) => x.id === made.id));
});

// MARK: The agent's tools

test("the fake model's 'remind me' adds a to-do through the tool, with a reminder card under the reply", async () => {
  const thread = (await call(s, "POST", "threads", { title: "Errands" })).body;
  const events = await send(s, thread.id, { text: "Remind me to call the dentist tomorrow at 9:30am", clientId: "remind-0001" });
  assert.ok(events.some((e) => e.event === "status" && e.data.tool === "To-dos" && e.data.text === "Adding a to-do"));
  const card = events.find((e) => e.event === "card")!.data;
  assert.equal(card.type, "reminder");
  assert.equal(card.title, "Call the dentist");
  assert.equal(card.threadId, thread.id);
  const tomorrow = new Date();
  tomorrow.setDate(tomorrow.getDate() + 1);
  tomorrow.setHours(9, 30, 0, 0);
  assert.equal(Date.parse(card.due), tomorrow.getTime());

  const row = (await call(s, "GET", "reminders")).body.reminders.find((x: any) => x.id === card.id);
  assert.equal(row.title, "Call the dentist");
  assert.deepEqual([row.origin.kind, row.origin.label, row.origin.messageId], ["thread", "From Errands", events[0].data.id]);

  // The card is kept with the reply, and comes back on a resend.
  const stored = (await call(s, "GET", `threads/${thread.id}/messages`)).body.messages.at(-1);
  assert.equal(stored.cards[0].id, card.id);
  const replay = await send(s, thread.id, { text: "Remind me to call the dentist tomorrow at 9:30am", clientId: "remind-0001" });
  assert.equal(replay.find((e) => e.event === "card")!.data.id, card.id);
  assert.equal((await call(s, "GET", "reminders")).body.reminders.filter((x: any) => x.title === "Call the dentist").length, 1);
});

test("on practice replies, `rename ... to ...` and `let go of ...` do it through the agent's tools", async () => {
  const thread = (await call(s, "POST", "threads", { title: "Changes" })).body;
  const say = (text: string) => send(s, thread.id, { text, clientId: `change-${text.length}` });
  await say("Remind me to book the gym");
  const renamed = await say("Rename the gym one to Book the pool");
  assert.ok(renamed.some((e) => e.event === "status" && e.data.text === "Renaming a to-do"));
  const card = renamed.find((e) => e.event === "card")!.data;
  assert.deepEqual([card.action, card.match, card.title], ["rename", "Book the gym", "Book the pool"]);
  const gone = (await say("Let go of the pool one.")).find((e) => e.event === "card")!.data;
  assert.deepEqual([gone.action, gone.match], ["letgo", "Book the pool"]);
  const open = async () => (await call(s, "GET", "reminders")).body.reminders.filter((r: any) => r.id === gone.id).map((r: any) => r.title);
  assert.deepEqual(await open(), []);
  assert.equal((await call(s, "POST", "reminders/update", { card: gone, op: "undo" })).body.state, "undone");
  assert.deepEqual(await open(), ["Book the pool"]);
  // What a stranger reads: the tool's own words, with no id or machine date.
  const added = (await say("Remind me to water the ferns tomorrow at 9")).findLast((e) => e.event === "delta")!.data.markdown;
  assert.match(added, /The to-do tool said: Added\.$/);
  assert.match((await say("let go of the yacht")).findLast((e) => e.event === "delta")!.data.markdown, /No to-do has those words/);
});

/** The to-dos that ping at `now`, each ping taken by a phone. */
function pings(todos: Todos, now?: Date) {
  const rows = todos.duePings(now);
  for (const row of rows) todos.pinged(row);
  return rows;
}

/** A to-do list in a throwaway database, with tools bound to a pretend turn. */
function bench() {
  const todos = new Todos(new DatabaseSync(":memory:"));
  const cards: any[] = [];
  let changes = 0;
  const tools = Object.fromEntries(todoTools(todos, {
    turnId: "turn-1", threadId: "messages", threadTitle: "Halfwild", messageId: "m_1", card: (c) => cards.push(c), changed: () => changes++,
  }).map((t) => [t.name, t]));
  return { todos, cards, tools, changes: () => changes };
}

test("the tools add, list, complete and move, each change a card, and a card's Undo and Redo put it back", () => {
  const { todos, cards, tools, changes } = bench();
  assert.match(tools.todo_add.run({ title: "Call Mom", due: "2030-05-01T18:00" }), /^Added\. t-[0-9a-f]{12}: Call Mom \(due 2030-05-01T18:00/);
  const id = cards[0].id;
  assert.deepEqual([cards[0].type, cards[0].threadId], ["reminder", "messages"]);
  assert.match(tools.todo_list.run({}), new RegExp(`${id}: Call Mom`));

  assert.match(tools.todo_move.run({ id, due: "2030-05-02T09:00" }), /^Moved\./);
  assert.deepEqual([cards[1].type, cards[1].action, cards[1].id, cards[1].match], ["reminder-update", "move", id, "Call Mom"]);
  assert.match(tools.todo_complete.run({ id }), /^Done\./);
  const complete = cards[2];
  assert.equal(complete.action, "complete");
  assert.equal(changes(), 3);
  assert.equal(todos.get(id)!.state, "done");

  assert.equal(todos.update(complete, "state").state, "applied");
  assert.equal(todos.update(complete, "undo").state, "undone");
  assert.equal(todos.get(id)!.state, "open");
  assert.equal(todos.update(complete, "redo").state, "applied");
  assert.equal(todos.get(id)!.state, "done");

  const move = cards[1];
  todos.update(move, "undo");
  assert.ok(todos.get(id)!.due.startsWith("2030-05-01T18:00"));
  assert.equal(todos.update({ action: "complete", match: "nothing like it" }, "state").state, "notFound");

  assert.match(tools.todo_complete.run({ id: "t-nope" }), /^Couldn't: That to-do isn't on the server/);
  assert.match(tools.todo_add.run({ title: "Bad", due: "soon" }), /^Couldn't: The time/);
});

test("the agent renames a to-do and lets one go, and each card's Undo and Redo work", () => {
  const { todos, cards, tools, changes } = bench();
  tools.todo_add.run({ title: "Call the dentist", due: "2030-05-01T18:00" });
  const { id } = cards[0];
  assert.match(tools.todo_rename.run({ id, title: "  Call Dr. Chen " }), /^Renamed\. t-[0-9a-f]{12}: Call Dr\. Chen \(due 2030-05-01T18:00/);
  const rename = cards[1];
  assert.deepEqual(rename, { type: "reminder-update", action: "rename", id, match: "Call the dentist", title: "Call Dr. Chen" });
  assert.match(tools.todo_letgo.run({ id }), /^Let go/);
  const letgo = cards[2];
  assert.deepEqual(letgo, { type: "reminder-update", action: "letgo", id, match: "Call Dr. Chen" });
  assert.equal(changes(), 3);
  assert.deepEqual(todos.list(), []);

  assert.deepEqual([todos.update(letgo, "state").state, todos.update(letgo, "undo").state, todos.list().length], ["applied", "undone", 1]);
  assert.deepEqual([todos.update(rename, "undo").state, todos.get(id)!.title], ["undone", "Call the dentist"]);
  assert.deepEqual([todos.update(rename, "redo").state, todos.get(id)!.title], ["applied", "Call Dr. Chen"]);
  assert.deepEqual([todos.update(letgo, "redo").state, todos.get(id)!.state], ["applied", "letgo"]);

  // A title too long to keep is the same on the card, so its Undo still finds it.
  tools.todo_rename.run({ id, title: "x".repeat(400) });
  assert.equal(todos.update(cards.at(-1), "undo").state, "undone");
  assert.equal(todos.get(id)!.title, "Call Dr. Chen");
  assert.match(tools.todo_rename.run({ id, title: "  " }), /^Couldn't: A to-do needs words/);
  for (const name of ["todo_rename", "todo_letgo"]) assert.match(tools[name].run({ id: "t-nope", title: "x" }), /^Couldn't: That to-do isn't on the server/);
  assert.equal(cards.length, 4, "nothing that failed shows a card");
});

test("a new title cut where an emoji sits is whole on its card, and the card's Undo finds it", () => {
  const { todos, cards, tools } = bench();
  tools.todo_add.run({ title: "Buy seeds" });
  const { id } = cards[0];
  tools.todo_rename.run({ id, title: "x".repeat(299) + "\u{1f331} and more" });
  const card = JSON.parse(JSON.stringify(cards[1]));
  assert.deepEqual([card.title, todos.get(id)!.title], ["x".repeat(299) + "\u{1f331}", "x".repeat(299) + "\u{1f331}"]);
  assert.deepEqual([todos.update(card, "undo").state, todos.get(id)!.title], ["undone", "Buy seeds"]);
});

test("Undo puts back only what its change touched", () => {
  const { todos, cards, tools } = bench();
  tools.todo_add.run({ title: "Call the dentist", due: "2030-05-01T18:00" });
  const { id } = cards[0];
  tools.todo_rename.run({ id, title: "Call the vet" });
  tools.todo_move.run({ id, due: "2030-05-02T09:00" });
  const [, rename, move] = cards;
  todos.done(id);
  const doneAt = todos.get(id)!.done_at;
  todos.update(rename, "undo");
  assert.deepEqual([todos.get(id)!.title, todos.get(id)!.state, todos.get(id)!.done_at, todos.get(id)!.due.slice(0, 16)], ["Call the dentist", "done", doneAt, "2030-05-02T09:00"]);
  todos.patch(id, { title: "Call the clinic" });
  todos.update(move, "undo");
  assert.deepEqual([todos.get(id)!.title, todos.get(id)!.state, todos.get(id)!.due.slice(0, 16)], ["Call the clinic", "done", "2030-05-01T18:00"]);
  todos.update(move, "redo");
  assert.deepEqual([todos.get(id)!.title, todos.get(id)!.state, todos.get(id)!.due.slice(0, 16)], ["Call the clinic", "done", "2030-05-02T09:00"]);
});

test("Undo never sets off a ping for a time that has passed, and one still ahead pings again", () => {
  const { todos } = bench();
  const inMinutes = (n: number) => localISO(new Date(Date.now() + n * 60_000));
  const passes = (id: string) => todos.db.prepare("update todos set due = ?, ping_at = ? where id = ?").run(inMinutes(-5), new Date(Date.now() - 5 * 60_000).toISOString(), id);
  // Each was changed before its time came, and taken back after.
  for (const [action, card] of [["complete", {}], ["letgo", {}], ["move", { due: inMinutes(60) }]] as const) {
    const { id } = todos.create({ title: action, due: inMinutes(5) });
    if (action === "move") passes(id);
    todos.change(id, action, card);
    if (action !== "move") passes(id);
    assert.equal(todos.update({ action, id, match: action, ...card }, "undo").state, "undone");
    assert.deepEqual(pings(todos), [], action);
  }
  // Moved sooner, pinged there, and put back to later: that time is still to come.
  const { id } = todos.create({ title: "sooner", due: inMinutes(60) });
  const sooner = inMinutes(5);
  todos.change(id, "move", { due: sooner });
  assert.equal(pings(todos, new Date(Date.now() + 6 * 60_000)).length, 1);
  todos.update({ action: "move", id, due: sooner }, "undo");
  assert.deepEqual(pings(todos, new Date(Date.now() + 61 * 60_000)).map((r) => r.id), [id]);
  // A rename says nothing about time, so its Undo leaves a ping that's just due.
  const due = todos.create({ title: "just due", due: inMinutes(5) });
  todos.change(due.id, "rename", { title: "Renamed" });
  passes(due.id);
  todos.update({ action: "rename", id: due.id, title: "Renamed" }, "undo");
  assert.deepEqual(pings(todos).map((r) => r.id), [due.id]);
});

test("undoing Done after its time has passed doesn't ping, and before it does it still will", () => {
  const { todos } = bench();
  const inMinutes = (n: number) => localISO(new Date(Date.now() + n * 60_000));
  for (const undone of ["done", "letgo", "remove"] as const) {
    const { id } = todos.create({ title: undone, due: inMinutes(5) });
    todos[undone](id);
    todos.db.prepare("update todos set due = ?, ping_at = ? where id = ?").run(inMinutes(-5), new Date(Date.now() - 5 * 60_000).toISOString(), id);
    assert.equal(todos.reopen(id, null).state, "open");
    assert.deepEqual(pings(todos), [], undone);
  }
  const { id } = todos.create({ title: "Still ahead", due: inMinutes(5) });
  todos.done(id);
  todos.reopen(id, null);
  assert.deepEqual(pings(todos, new Date(Date.now() + 6 * 60_000)).map((r) => r.id), [id]);
});

test("an old card whose to-do was taken back never touches another one with the same words", () => {
  const { todos, cards, tools } = bench();
  tools.todo_add.run({ title: "Buy milk", due: "2030-05-01T09:00" });
  const { id } = cards[0];
  tools.todo_move.run({ id, due: "2030-05-02T17:00" });
  tools.todo_rename.run({ id, title: "Buy oat milk" });
  const [, move, rename] = cards;
  todos.remove(id);
  const other = todos.create({ title: "Buy milk and eggs", due: "2030-05-04T09:00" });
  for (const card of [move, rename]) for (const op of ["state", "undo", "redo"]) assert.deepEqual(todos.update(card, op), { state: "notFound" });
  assert.deepEqual(todos.get(other.id), other);
  // A card with no id still finds its to-do by the words.
  assert.equal(todos.update({ action: "complete", match: "milk and eggs" }, "state").reminder!.id, other.id);
});

test("a change made twice by a turn that was tried again can still be undone", () => {
  const { todos, cards, tools } = bench();
  tools.todo_add.run({ title: "Call the dentist", due: "2030-05-01T18:00" });
  const { id } = cards[0];
  for (const [name, args, was] of [["todo_rename", { title: "Call the vet" }, ["title", "Call the dentist"]], ["todo_move", { due: "2030-05-02T09:00" }, ["due", cards[0].due]],
    ["todo_complete", {}, ["state", "open"]], ["todo_letgo", {}, ["state", "open"]]] as const) {
    tools[name].run({ id, ...args });
    tools[name].run({ id, ...args });
    todos.update(cards.at(-1), "undo");
    assert.equal(todos.get(id)![was[0]], was[1], name);
  }
});

test("a change asked for again is made again, whatever came between, and its Undo goes back to just before it", () => {
  const { todos, cards, tools } = bench();
  const add = (title: string) => { tools.todo_add.run({ title, due: "2030-05-01T15:00" }); return cards.at(-1).id as string; };
  const move = (id: string, time: string) => tools.todo_move.run({ id, due: `2030-05-01T${time}` });
  const due = (id: string) => todos.get(id)!.due.slice(11, 16);

  // The first of each asks for what's already so, and the words back have to be true of the last.
  const moved = add("Swim");
  for (const time of ["15:00", "16:00", "15:00"]) assert.match(move(moved, time), new RegExp(`^Moved\\. .*T${time}`));
  assert.equal(due(moved), "15:00");
  todos.update(cards.at(-1), "undo");
  assert.equal(due(moved), "16:00");

  const renamed = add("Gym");
  for (const title of ["Gym", "Pool", "Gym"]) assert.match(tools.todo_rename.run({ id: renamed, title }), new RegExp(`^Renamed\\. .*: ${title} `));
  assert.equal(todos.get(renamed)!.title, "Gym");
  todos.update(cards.at(-1), "undo");
  assert.equal(todos.get(renamed)!.title, "Pool");

  const gone = add("Run");
  tools.todo_letgo.run({ id: gone });
  tools.todo_letgo.run({ id: gone });
  todos.reopen(gone, null);
  assert.match(tools.todo_letgo.run({ id: gone }), /^Let go/);
  assert.equal(todos.get(gone)!.state, "letgo");
  todos.update(cards.at(-1), "undo");
  assert.equal(todos.get(gone)!.state, "open");

  // Moved, then done or let go by the person: the same move opens it again, or says why it can't.
  const later = add("Stretch");
  move(later, "17:00");
  todos.done(later);
  move(later, "17:00");
  assert.equal(todos.get(later)!.state, "open");
  todos.letgo(later);
  assert.match(move(later, "17:00"), /^Couldn't: That to-do was let go/);
});

test("the same words twice in a turn are two to-dos when their times differ, and one when they don't", () => {
  const { todos, tools } = bench();
  tools.todo_add.run({ title: "Take the pills", due: "2030-05-01T09:00" });
  tools.todo_add.run({ title: "take the pills ", due: "2030-05-01T09:00" });
  tools.todo_add.run({ title: "Take the pills", due: "soon" });
  tools.todo_add.run({ title: "Take the pills", due: "2030-05-01T21:00" });
  assert.deepEqual(todos.list().map((r) => r.due.slice(11, 16)), ["09:00", "21:00"]);
});

// MARK: Pings

test("a to-do pings once when its time comes, and one more than a day late is let pass quietly", () => {
  const { todos } = bench();
  const now = new Date();
  const soon = todos.create({ title: "Soon", due: localISO(new Date(now.getTime() + 2 * 60_000)) });
  const day = todos.create({ title: "A day", due: "2030-01-02" });
  const gone = todos.create({ title: "Past", due: localISO(new Date(now.getTime() - 60_000)) });
  assert.equal(gone.pinged, 1, "a time already past when it's made doesn't ping");
  assert.deepEqual(pings(todos, now), []);
  assert.deepEqual(pings(todos, new Date(now.getTime() + 3 * 60_000)).map((r) => r.id), [soon.id]);
  assert.deepEqual(pings(todos, new Date(now.getTime() + 4 * 60_000)), [], "it pings once");
  assert.equal(day.ping_at, new Date(2030, 0, 2, 9).toISOString());
  assert.deepEqual(pings(todos, new Date(2030, 0, 4, 10)), [], "two days late: no ping");
  assert.equal(todos.get(day.id)!.pinged, 1);

  // Moved to a time still ahead, it pings again.
  todos.later(soon.id, { kind: "time", at: localISO(new Date(now.getTime() + 10 * 60_000)) });
  assert.deepEqual(pings(todos, new Date(now.getTime() + 11 * 60_000)).map((r) => r.id), [soon.id]);
  // Done ones never ping.
  const done = todos.create({ title: "Done first", due: localISO(new Date(now.getTime() + 60_000)) });
  todos.done(done.id);
  assert.deepEqual(pings(todos, new Date(now.getTime() + 2 * 60_000)), []);
});

test("the ping is an AGENT_REMINDER alert with Done, Later and Reply's keys", () => {
  const { todos } = bench();
  const row = todos.create({ title: "Book the dentist cleaning", due: "2030-11-12T09:00", why: "You said you'd call this week", threadId: "t_1" });
  const p: any = pingPayload("Halfwild", todos.json(row));
  assert.equal(p.aps.category, "AGENT_REMINDER");
  assert.equal(p.aps["interruption-level"], "time-sensitive");
  assert.equal(p.aps.sound, "default");
  assert.equal(p.aps.alert.body, "Book the dentist cleaning");
  assert.deepEqual([p.reminderId, p.threadId, p.title, p.why], [row.id, "t_1", "Book the dentist cleaning", "You said you'd call this week"]);
  assert.equal(p.moment.kind, "time");
  assert.ok(p.later[0].label && p.later[0].moment.at);
});

test("a long ping is cut between characters, and stays under Apple's 4 KB", () => {
  const { todos } = bench();
  for (const letter of ["a", "\u{1F33D}", "市"]) {
    const row = todos.create({ title: letter.repeat(400), due: "2030-11-12T09:00", why: letter.repeat(2000), threadId: "t_1" });
    const p: any = pingPayload("Halfwild", todos.json(row));
    assert.ok(Buffer.byteLength(JSON.stringify(p)) < 4096);
    for (const words of [p.title, p.why]) assert.match(words, new RegExp(`^(${letter})+(\\.\\.\\.)?$`, "u"));
    assert.equal(p.aps.alert.body, p.title);
  }
});

test("pings survive a restart: the table is read again, and what already pinged stays pinged", () => {
  const path = join(temp("halfwild pings"), "data.db");
  const first = new Todos(new DatabaseSync(path));
  // Dues are kept to the minute, so the times here start on one.
  const now = new Date();
  now.setSeconds(0, 0);
  const minutes = (n: number) => new Date(now.getTime() + n * 60_000);
  const a = first.create({ title: "A", due: localISO(minutes(2)) });
  const b = first.create({ title: "B", due: localISO(minutes(4)) });
  assert.deepEqual(pings(first, minutes(3)).map((r) => r.id), [a.id]);
  const again = new Todos(new DatabaseSync(path));
  assert.deepEqual(pings(again, minutes(5)).map((r) => r.id), [b.id]);
});

test("the agent is told when the time it gave can't ping, so it never promises one", () => {
  const { cards, tools } = bench();
  const wont = /It won't ping, because that time has passed\. For a reminder, set a time still ahead\.$/;
  const past = localISO(new Date(Date.now() - 60 * 60_000)), ahead = localISO(new Date(Date.now() + 60 * 60_000));
  assert.match(tools.todo_add.run({ title: "Buy milk", due: past }), wont);
  const { id } = cards[0];
  assert.doesNotMatch(tools.todo_move.run({ id, due: ahead }), wont);
  assert.match(tools.todo_move.run({ id, due: "2026-01-02" }), wont, "a day whose 9 in the morning has gone by");
  assert.doesNotMatch(tools.todo_add.run({ title: "Call the vet", due: ahead }), wont);
  assert.doesNotMatch(tools.todo_add.run({ title: "Read more" }), wont, "with no time there's nothing to promise");
  for (const name of ["todo_add", "todo_move"]) assert.match((tools[name].shape as any).due.description, /a date .* pings at 9 in the morning.*for later today give a time/i);
});

/** A to-do whose time came a moment ago and hasn't pinged. */
function dueNow(todos: Todos, title: string) {
  const { id } = todos.create({ title, due: "2030-01-02T09:00" });
  const ago = new Date(Date.now() - 60_000);
  todos.db.prepare("update todos set due = ?, ping_at = ? where id = ?").run(localISO(ago), ago.toISOString(), id);
  return id;
}

test("a ping no phone took goes again, waiting longer each time, and stops once one takes it", async () => {
  const { todos } = bench();
  const id = dueNow(todos, "Call the vet");
  const tries: number[] = [];
  const timer = startPings(todos, async () => { tries.push(Date.now()); return tries.length < 4; }, 10);
  try {
    await sleep(400);
    assert.equal(tries.length, 4, "three that didn't go, and the one that did");
    assert.ok(tries[3] - tries[2] > tries[1] - tries[0], "it waits longer each time");
    assert.equal(todos.get(id)!.pinged, 1);
  } finally { clearInterval(timer); }
});

test("a ping on its way doesn't go twice, and one that can't ever go is let go of", async () => {
  const { todos } = bench();
  const slow = dueNow(todos, "Slow");
  const broken = dueNow(todos, "Broken");
  const tried: string[] = [];
  let land = () => {};
  const timer = startPings(todos, (row) => {
    tried.push(row.id);
    return row.id === broken ? Promise.reject(new Error("no key file")) : new Promise((resolve) => { land = () => resolve(false); });
  }, 5);
  try {
    await sleep(80);
    assert.deepEqual(tried.sort(), [slow, broken].sort());
    assert.deepEqual([todos.get(slow)!.pinged, todos.get(broken)!.pinged], [0, 1], "nothing is marked before it's known");
    land();
    await sleep(20);
    assert.equal(todos.get(slow)!.pinged, 1);
    assert.equal(tried.length, 2);
  } finally { clearInterval(timer); }
});

test("a to-do moved or done while its ping waits to go again keeps to what the person did", async () => {
  const { todos } = bench();
  const moved = dueNow(todos, "Moved");
  const done = dueNow(todos, "Done");
  let sent = 0;
  let land = () => {};
  const timer = startPings(todos, () => { sent++; return new Promise((resolve) => { const before = land; land = () => { before(); resolve(false); }; }); }, 5);
  try {
    todos.later(moved, { kind: "time", at: "2030-01-02T10:00" });
    todos.done(done);
    land();
    await sleep(40);
    assert.equal(sent, 2);
    assert.equal(todos.get(moved)!.pinged, 0, "its new time is still to come");
    assert.deepEqual(pings(todos, new Date(2030, 0, 2, 11)).map((r) => r.id), [moved]);
  } finally { clearInterval(timer); }
});

// MARK: Times

test("dues: a time with or without an offset, a bare date at 9, anything else refused", () => {
  assert.equal(readDue("2030-11-12").pingAt.getTime(), new Date(2030, 10, 12, 9).getTime());
  assert.equal(readDue("2030-11-12T09:00").pingAt.getTime(), new Date(2030, 10, 12, 9).getTime());
  assert.equal(readDue("2030-11-12T16:00:00Z").pingAt.toISOString(), "2030-11-12T16:00:00.000Z");
  assert.equal(readDue("2030-11-12T09:00-08:00").pingAt.toISOString(), "2030-11-12T17:00:00.000Z");
  assert.match(readDue("2030-11-12T16:00:00Z").due, /^2030-11-1\dT\d{2}:\d{2}:00[+-]\d{2}:\d{2}$/);
  for (const bad of ["tomorrow", "2030-13-45T99:00", "", "12/11/2030"]) assert.throws(() => readDue(bad), bad);
});

test("Later's choices: an hour from now first, then the evening, tomorrow morning and the weekend or next week", () => {
  const tuesday = new Date(2030, 10, 12, 10, 7); // a Tuesday morning
  assert.deepEqual(laterChoices(tuesday).map((c) => [c.label, c.moment.at.slice(0, 16)]), [
    ["In an hour", "2030-11-12T11:10"], ["This evening", "2030-11-12T18:00"],
    ["Tomorrow morning", "2030-11-13T09:00"], ["This weekend", "2030-11-16T10:00"],
  ]);
  const saturdayNight = new Date(2030, 10, 16, 21, 0);
  assert.deepEqual(laterChoices(saturdayNight).map((c) => c.label), ["In an hour", "Tomorrow morning", "Next week"]);
  assert.equal(laterChoices(saturdayNight)[2].moment.at.slice(0, 16), "2030-11-18T09:00");
});

test("the fake model reads a to-do and its time from 'remind me'", () => {
  const now = new Date(2030, 10, 12, 10, 0);
  assert.deepEqual(fakeTodo("remind me to call the dentist tomorrow at 9:30am", now), { title: "Call the dentist", due: localISO(new Date(2030, 10, 13, 9, 30)) });
  assert.deepEqual(fakeTodo("Remind me to stretch in 5 minutes", now), { title: "Stretch", due: localISO(new Date(2030, 10, 12, 10, 5)) });
  assert.deepEqual(fakeTodo("remind me to stand up in 2 hours", now)?.due, localISO(new Date(2030, 10, 12, 12, 0)));
  assert.deepEqual(fakeTodo("remind me about the bins at 3", now), { title: "The bins", due: localISO(new Date(2030, 10, 12, 15, 0)) });
  assert.deepEqual(fakeTodo("remind me to buy milk", now), { title: "Buy milk" });
  assert.equal(fakeTodo("what's on today?", now), null);
});
