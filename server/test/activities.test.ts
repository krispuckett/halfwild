// A turn's Live Activity: what's pushed to its island while nobody watches, a share's island, and the routes.
import { test } from "node:test";
import assert from "node:assert/strict";
import { copyFileSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { appleKey, pretendApple } from "./apple.ts";
import { serverDir, startServer, startIn, makeHome, call, send, sleep, stream, temp } from "./helpers.ts";

const home = temp("halfwild islands");
copyFileSync(join(serverDir, "persona.example.md"), join(home, "persona.md"));
process.env.HALFWILD_HOME = home;
const { Store } = await import("../store.ts");
const { Turns } = await import("../turn.ts");
const { Activities, appleDate } = await import("../activities.ts");

const config = { name: "Halfwild", model: "fake", port: 0 };
type Sent = { token: string; payload: any; kind: any };

/** Turns on the fake model with an island keeper whose pushes are written down, not sent. */
function bench(letGoAfter?: number) {
  const store = new Store(join(home, `data-${Math.random()}.db`), "Halfwild");
  const sent: Sent[] = [];
  const held: object[] = [];
  const activities = new Activities(store.db, async (token, payload, kind) => { sent.push({ token, payload, kind }); return { status: 200 }; }, "Halfwild",
    { sendHeld: (alert) => held.push(alert), letGoAfter });
  const replies: any[] = [];
  const turns = new Turns(store, config, (r) => { replies.push(r); }, {
    hooks: { started: (t) => activities.started(t), status: (t, s) => activities.status(t, s), finished: (t, e) => activities.finished(t, e) },
  });
  return { store, sent, activities, turns, replies, held };
}

const away = { emit: () => {}, connected: () => false };
const here = { emit: () => {}, connected: () => true };

test("with nobody watching, the island gets each status line, then the answer with an alert, and the reply alert waits", async () => {
  const { sent, activities, turns, replies } = bench();
  activities.register("island-0001", "aa".repeat(32));
  await turns.send("messages", { text: "search for the **market** hours", clientId: "island-0001" }, away);
  await sleep(20);
  assert.ok(sent.every((s) => s.token === "aa".repeat(32) && s.kind.type === "liveactivity"));
  const searching = sent.find((s) => s.payload.aps["content-state"].status === "Searching the web")!;
  assert.equal(searching.payload.aps.event, "update");
  assert.equal(searching.kind.priority, 5);
  assert.equal(searching.payload.aps["content-state"].failed, false);
  assert.ok(searching.payload.aps["stale-date"] > searching.payload.aps.timestamp);

  const done = sent.at(-1)!;
  const state = done.payload.aps["content-state"];
  assert.equal(done.kind.priority, 10);
  assert.equal(done.payload.aps.event, "update");
  assert.equal(state.failed, false);
  assert.match(state.reply, /practice replies/);
  assert.doesNotMatch(state.reply, /\*\*/);
  assert.ok(state.reply.length <= 500);
  assert.ok(Math.abs(state.finishedAt - appleDate(new Date())) < 5);
  assert.equal(done.payload.aps.alert.title, "Halfwild");
  assert.ok(Buffer.byteLength(JSON.stringify(done.payload)) < 4096);

  assert.equal(replies[0].clientId, "island-0001");
  assert.equal(activities.holdReply("island-0001", { aps: { alert: "reply" } }), true);
  assert.deepEqual(activities.end("island-0001"), { aps: { alert: "reply" } });
  assert.equal(activities.end("island-0001"), undefined);
});

test("a long reply, status or question is cut between characters, and every push stays under Apple's 4 KB", async () => {
  const family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}"; // one character on screen, 11 in a string, 25 bytes
  const japanese = "農場の市は朝八時に開きます。";
  for (const letter of ["a", "\u{1F33D}", family, japanese, '"']) {
    const { sent, activities } = bench();
    activities.addStartToken("ee".repeat(32));
    activities.register("share-long", "aa".repeat(32));
    const words = letter.repeat(900);
    const turn = { clientId: "share-long", threadId: "messages", question: words, status: words, unwatched: true };
    activities.started(turn);
    activities.status(turn, words);
    activities.finished(turn, { reply: words });
    assert.deepEqual(sent.map((s) => s.payload.aps.event), ["start", "update", "update"]);
    for (const { payload } of sent) {
      const json = JSON.stringify(payload);
      assert.ok(Buffer.byteLength(json) < 4096, `${Buffer.byteLength(json)} bytes of ${letter}`);
      const { attributes, "content-state": state } = payload.aps;
      for (const said of [attributes?.question, state.status, state.reply?.replace(/\.\.\.$/, "")]) {
        if (said === undefined) continue;
        assert.ok(said.length > 0 && words.startsWith(said), said);
        assert.ok(letter === japanese || said.length % letter.length === 0, "never half of one");
      }
    }
    const { reply } = sent[2].payload.aps["content-state"];
    assert.ok(reply.endsWith("..."));
    if (letter === "a") assert.equal(reply.length, 500);
    assert.equal(sent[2].payload.aps.alert.body, reply);
  }
});

test("a failed turn's island says so, in the error's words", async () => {
  const { sent, activities, turns } = bench();
  activities.register("island-0002", "bb".repeat(32));
  await turns.send("messages", { text: "fail:busy", clientId: "island-0002" }, away);
  const state = sent.at(-1)!.payload.aps["content-state"];
  assert.equal(state.failed, true);
  assert.match(state.reply, /having trouble right now/);
  assert.equal(sent.at(-1)!.payload.aps.alert.title, "Halfwild couldn't finish");
  assert.equal(activities.holdReply("island-0002", {}), true);
});

test("while the app watches, nothing is pushed: the app runs its own island", async () => {
  const { sent, activities, turns } = bench();
  activities.register("island-0003", "cc".repeat(32));
  await turns.send("messages", { text: "search hours", clientId: "island-0003" }, here);
  await sleep(20);
  assert.deepEqual(sent, []);
  assert.equal(activities.holdReply("island-0003", {}), false);
});

test("a turn stopped while away takes its island down", async () => {
  const { sent, activities, turns } = bench();
  activities.register("island-0004", "dd".repeat(32));
  const going = turns.send("messages", { text: "slow", clientId: "island-0004" }, away);
  await sleep(400);
  assert.equal(turns.stop("island-0004"), true);
  await going;
  const last = sent.at(-1)!.payload.aps;
  assert.equal(last.event, "end");
  assert.ok(last["dismissal-date"] <= last.timestamp);
});

test("a share starts its own island by push to the start token, and its token gets the answer when it comes late", async () => {
  const { sent, activities, turns } = bench();
  activities.addStartToken("ee".repeat(32));
  activities.addStartToken("ee".repeat(32));
  assert.deepEqual(activities.startTokens(), ["ee".repeat(32)]);
  await turns.send("messages", { text: "https://example.com/recipe", clientId: "share-0001" }, away);
  const start = sent.find((s) => s.payload.aps.event === "start")!;
  assert.equal(start.token, "ee".repeat(32));
  assert.equal(start.kind.type, "liveactivity");
  assert.equal(start.payload.aps["attributes-type"], "AgentTurnAttributes");
  const attributes = start.payload.aps.attributes;
  assert.deepEqual([attributes.question, attributes.threadID, attributes.clientID], ["https://example.com/recipe", "messages", "share-0001"]);
  assert.ok(Math.abs(attributes.startedAt - appleDate(new Date())) < 5);
  assert.equal(start.payload.aps["content-state"].failed, false);
  assert.ok(start.payload.aps.alert.body);

  // The turn finished before the phone handed over the island's token.
  const before = sent.length;
  activities.register("share-0001", "ff".repeat(32));
  await sleep(10);
  const late = sent.slice(before);
  assert.equal(late.length, 1);
  assert.equal(late[0].token, "ff".repeat(32));
  assert.match(late[0].payload.aps["content-state"].reply, /practice replies/);
});

test("status lines go one every 2 seconds at most, the latest sent when the wait is over", async () => {
  const { sent, activities } = bench();
  activities.register("island-0005", "ab".repeat(32));
  const turn = { clientId: "island-0005", threadId: "messages", question: "q", status: "Thinking", unwatched: true };
  activities.status(turn, "One");
  activities.status(turn, "Two");
  activities.status(turn, "Three");
  assert.deepEqual(sent.map((s) => s.payload.aps["content-state"].status), ["One"]);
  await sleep(2100);
  assert.deepEqual(sent.map((s) => s.payload.aps["content-state"].status), ["One", "Three"]);
});

test("without Apple's key, liveActivity isn't listed and its routes answer 404; with it, they answer", async () => {
  const plain = await startServer();
  try {
    assert.ok(!(await call(plain, "GET", "health")).body.features.includes("liveActivity"));
    assert.equal((await call(plain, "POST", "activities", { token: "ab".repeat(32), clientId: "x" })).status, 404);
  } finally { await plain.stop(); }

  const keyed = await startServer({ apns: { keyFile: "AuthKey_TEST.p8", keyId: "TEST", teamId: "TEAM", bundleId: "com.example.agent" } });
  try {
    assert.ok((await call(keyed, "GET", "health")).body.features.includes("liveActivity"));
    assert.deepEqual((await call(keyed, "POST", "activities", { token: "ab".repeat(32), clientId: "6F1C2D9E-0001" })).body, { ok: true });
    assert.deepEqual((await call(keyed, "POST", "activities/start-token", { token: "cd".repeat(32) })).body, { ok: true });
    assert.deepEqual((await call(keyed, "POST", "activities/6F1C2D9E-0001/end")).body, { ok: true });
    assert.equal((await call(keyed, "POST", "activities", { token: "not hex", clientId: "x" })).status, 400);
    const db = new DatabaseSync(join(keyed.home, "data.db"));
    assert.equal((db.prepare(`select count(*) as n from activity_start_tokens`).get() as any).n, 1);
  } finally { await keyed.stop(); }
});

test("a token that comes after its turn ended gets the answer, or the end when it was stopped", async () => {
  const { sent, activities, turns } = bench();
  await turns.send("messages", { text: "hello", clientId: "island-0006" }, away);
  activities.register("island-0006", "a1".repeat(32));
  await sleep(10);
  assert.equal(sent.at(-1)!.token, "a1".repeat(32));
  assert.match(sent.at(-1)!.payload.aps["content-state"].reply, /practice replies/);
  assert.equal(activities.holdReply("island-0006", {}), true);

  const going = turns.send("messages", { text: "slow", clientId: "island-0007" }, away);
  await sleep(200);
  turns.stop("island-0007");
  await going;
  activities.register("island-0007", "a2".repeat(32));
  await sleep(10);
  assert.equal(sent.at(-1)!.token, "a2".repeat(32));
  assert.equal(sent.at(-1)!.payload.aps.event, "end");
  assert.equal(activities.holdReply("island-0007", {}), false);
});

test("a held reply alert goes on its own when the app never takes the island down", async () => {
  const { activities, turns, held } = bench(100);
  activities.register("island-0008", "a3".repeat(32));
  await turns.send("messages", { text: "hello", clientId: "island-0008" }, away);
  assert.equal(activities.holdReply("island-0008", { aps: { alert: "reply" } }), true);
  assert.deepEqual(held, []);
  await sleep(200);
  assert.deepEqual(held, [{ aps: { alert: "reply" } }]);
  assert.equal(activities.end("island-0008"), undefined);
});

test("with two phones paired, a share's island starts only on the phone that shared", async () => {
  const { sent, activities, turns } = bench();
  activities.addStartToken("aa".repeat(32), "p_one");
  activities.addStartToken("bb".repeat(32), "p_two");
  await turns.send("messages", { text: "https://example.com/recipe", clientId: "share-0002" }, { ...away, phone: "p_two" });
  assert.deepEqual(sent.filter((s) => s.payload.aps.event === "start").map((s) => s.token), ["bb".repeat(32)]);

  // The same from the real server, to a pretend Apple.
  const made = await makeHome();
  const config = JSON.parse(readFileSync(join(made.home, "config.json"), "utf8"));
  writeFileSync(join(made.home, "config.json"), JSON.stringify({ ...config, apns: appleKey(made.home) }));
  const apple = await pretendApple();
  const s = await startIn(made, apple.env);
  try {
    const phones: string[] = [];
    for (const start of ["aa", "bb"]) {
      const { code } = (await call(s, "POST", "connect/code", {})).body;
      const hello = await stream(s, "connect", { code, clientId: `${start}-first-pairing`, phone: { name: start } }, undefined, "");
      phones.push(hello[0].data.token);
      await call(s, "POST", "activities/start-token", { token: start.repeat(32) }, phones.at(-1));
    }
    await send(s, "messages", { text: "https://example.com/recipe", clientId: "share-0003" }, undefined, phones[0]);
    for (let i = 0; i < 60 && !apple.pushes.length; i++) await sleep(50);
    await sleep(200);
    assert.deepEqual(apple.pushes.map((p) => [p.type, p.token, p.payload.aps.event]), [["liveactivity", "aa".repeat(32), "start"]], s.log());
  } finally { await s.stop(); await apple.close(); }
});
