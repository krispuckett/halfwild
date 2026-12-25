// A to-do's ping, from the real server to a pretend Apple: one that didn't go, and one that isn't this copy's to send.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { createServer } from "node:net";
import { DatabaseSync } from "node:sqlite";
import { appleKey, pretendApple } from "./apple.ts";
import { makeHome, sleep, startIn } from "./helpers.ts";
import { Store } from "../store.ts";
import { Todos, localISO, pingName } from "../todos.ts";

const PHONE = "ab".repeat(32);

/** A server folder with Apple's key, a phone, and a to-do whose time came a minute ago while nothing was running. */
async function withDue() {
  const made = await makeHome();
  const { home } = made;
  const store = new Store(join(home, "data.db"), "Halfwild");
  store.addDevice(PHONE);
  const todos = new Todos(store.db);
  const { id } = todos.create({ title: "Call the vet", due: "2030-01-02T09:00" });
  const ago = new Date(Date.now() - 60_000);
  store.db.prepare("update todos set due = ?, ping_at = ? where id = ?").run(localISO(ago), ago.toISOString(), id);
  store.db.close();
  const config = JSON.parse(readFileSync(join(home, "config.json"), "utf8"));
  writeFileSync(join(home, "config.json"), JSON.stringify({ ...config, apns: appleKey(home) }));
  const pinged = () => {
    const db = new DatabaseSync(join(home, "data.db"));
    try { return (db.prepare("select pinged from todos where id = ?").get(id) as any).pinged as number; } finally { db.close(); }
  };
  return { ...made, id, pinged };
}

test("a ping Apple couldn't be reached for goes again at the next look, and once it's taken, never again", async () => {
  const due = await withDue();
  const apple = await pretendApple((n) => (n === 0 ? { drop: true } : {}));
  const s = await startIn(due, apple.env);
  try {
    for (let i = 0; i < 100 && !apple.pushes.length; i++) await sleep(50);
    await sleep(200);
    assert.equal(apple.pushes.length, 1, s.log());
    assert.equal(due.pinged(), 0, "it's still to go");
    for (let i = 0; i < 400 && apple.pushes.length < 2; i++) await sleep(50);
    await sleep(200);
    assert.equal(apple.pushes.length, 2, s.log());
    assert.deepEqual(apple.pushes.map((p) => [p.token, p.payload.aps.category, p.payload.reminderId]), Array(2).fill([PHONE, "AGENT_REMINDER", due.id]));
    assert.equal(due.pinged(), 1);
    // Apple may have had the first one: under one name, the phone shows the second in its place.
    const [first, second] = apple.pushes.map((p) => p.collapse);
    assert.ok(first && Buffer.byteLength(first) <= 64, `named ${first}`);
    assert.equal(second, first);
    assert.notEqual(pingName({ id: due.id, ping_at: "2030-01-02T16:00:00.000Z" }), first, "at another time it's another ping");
  } finally { await s.stop(); await apple.close(); }
});

test("a second copy that can't have the port leaves a to-do's ping to the one that's running", async () => {
  const due = await withDue();
  const apple = await pretendApple();
  // Something else has the port, as a server in another window would have it.
  const other = createServer((socket) => socket.destroy());
  await new Promise<void>((resolve) => other.listen(due.port, "127.0.0.1", resolve));
  try {
    await assert.rejects(startIn(due, apple.env), /Another program is already running on port/);
    assert.deepEqual([due.pinged(), apple.pushes.length], [0, 0]);
    // Once the port is its own, the to-do pings straight away.
    await new Promise((resolve) => other.close(resolve));
    const s = await startIn(due, apple.env);
    try {
      for (let i = 0; i < 100 && !due.pinged(); i++) await sleep(50);
      assert.deepEqual([due.pinged(), apple.pushes.length], [1, 1], s.log());
    } finally { await s.stop(); }
  } finally { other.close(); await apple.close(); }
});
