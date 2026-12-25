// Connecting a phone, against a running server on the practice agent: codes, tokens, the hello
// and its replay, going wrong on purpose, the Mac's own calls, letting a phone go, and a setup
// from before codes.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync, statSync } from "node:fs";
import { request } from "node:http";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { startServer, startIn, makeHome, call, send, stream, names, sleep, type Event, type Running } from "./helpers.ts";
import { Phones, phoneInfo } from "../phones.ts";

const PERSONA = "# Halfwild\n\nYou are Halfwild, Sam's personal agent. You live here.\n\nWhat Sam told you about themselves: Teaches fourth grade\n";
const config = (s: Running) => JSON.parse(readFileSync(join(s.home, "config.json"), "utf8"));
const setConfig = (s: Running, change: object) => writeFileSync(join(s.home, "config.json"), JSON.stringify({ ...config(s), ...change }));
const raw = (s: Running, path: string, init: RequestInit = {}) => fetch(s.base + path, init);
const newCode = async (s: Running) => (await call(s, "POST", "connect/code", {})).body.code as string;
const withCode = (s: Running, code: string, clientId = "client-" + code.slice(0, 6), onEvent?: (e: Event) => void) =>
  stream(s, "connect", { code, clientId, phone: { name: "iPhone", model: "iPhone18,2", system: "iOS 27.2" } }, onEvent, "");
const refusal = async (s: Running, body: object) => {
  const res = await raw(s, "connect", { method: "POST", body: JSON.stringify(body) });
  return { status: res.status, body: (await res.json()) as any };
};
/** A phone with a token of its own. */
const pair = async (s: Running) => (await withCode(s, await newCode(s)))[0].data as { phone: string; token: string };
const stage = async (s: Running) => (await call(s, "GET", "connect")).body;
/** A call whose body comes in two halves, so something can happen in between. `finish` sends the rest. */
async function inHalves(s: Running, path: string, body: object | string, token: string) {
  const text = typeof body === "string" ? body : JSON.stringify(body);
  const req = request(s.base + path, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", "content-length": Buffer.byteLength(text) } });
  const answer = new Promise<{ status?: number; text: string }>((resolve, reject) => {
    req.on("error", reject).on("response", (res) => { let out = ""; res.on("data", (c) => (out += c)).on("end", () => resolve({ status: res.statusCode, text: out })); });
  });
  const before = s.log().length;
  req.write(text.slice(0, 5));
  while (!s.log().slice(before).includes(`POST /app/v1/${path.split("?")[0]}`)) await sleep(10);
  return { finish: () => { req.end(text.slice(5)); return answer; } };
}

let s: Running;
before(async () => {
  const made = await makeHome();
  writeFileSync(join(made.home, "persona.md"), PERSONA);
  s = await startIn(made);
});
after(async () => { await s.stop(); });

test("a first phone: hello with its token, the check, live words from what the person said about themselves, done", async () => {
  assert.deepEqual(await stage(s), { stage: "idle" });
  const { body: { code, expiresAt } } = await call(s, "POST", "connect/code", {});
  assert.match(code, /^[0-9a-f]{32}$/);
  assert.ok(Math.abs(Date.parse(expiresAt) - Date.now() - 10 * 60_000) < 5000);
  assert.deepEqual(await stage(s), { stage: "waiting", expiresAt });

  const events = await withCode(s, code);
  assert.deepEqual(names(events), ["hello", "agent", "agent", "status", "delta", "done"]);
  const [hello, checking, ready] = events.map((e) => e.data);
  assert.deepEqual(Object.keys(hello), ["name", "mac", "phone", "token"]);
  assert.match(hello.token, /^[0-9a-f]{64}$/);
  assert.match(hello.phone, /^p_[0-9a-f]{8}$/);
  assert.match(hello.mac.command, /halfwild$/);
  assert.deepEqual([checking.state, ready.state, ready.label], ["checking", "ready", "Practice replies"]);
  const words = events.findLast((e) => e.event === "delta")!.data.markdown;
  assert.match(words, /^Hi Sam, .*Teaches fourth grade/);
  const done = events.at(-1)!.data;
  assert.equal(done.first, true);

  const page = (await call(s, "GET", "threads/messages/messages", undefined, hello.token)).body.messages;
  assert.deepEqual(page.map((m: any) => [m.id, m.role, m.markdown]), [[done.id, "agent", words]]);
  assert.deepEqual(await stage(s), { stage: "ready", phone: { id: hello.phone, name: "iPhone" } });
});

test("while the hello is all there is, it's said again to the next phone, and never run twice", async () => {
  const first = await withCode(s, await newCode(s));
  const again = await stream(s, "connect", {}, undefined, first[0].data.token);
  assert.deepEqual(names(again), ["hello", "agent", "agent", "delta", "done"]);
  assert.equal(again[0].data.token, undefined, "a token is sent once");
  assert.equal(again.at(-1)!.data.id, first.at(-1)!.data.id);
  assert.equal(again.at(-1)!.data.first, true);
  const db = new DatabaseSync(join(s.home, "data.db"));
  assert.equal((db.prepare("select replies from reply_counts").get() as any).replies, 1);
});

test("a code: once for one phone, again for the same try, and refused in words after that", async () => {
  const code = await newCode(s);
  const one = await withCode(s, code, "try-1");
  const two = await withCode(s, code, "try-1");
  assert.equal(two[0].data.phone, one[0].data.phone);
  assert.notEqual(two[0].data.token, one[0].data.token);
  assert.equal((await call(s, "GET", "health", undefined, one[0].data.token)).status, 404, "the token before it is gone");
  assert.equal((await call(s, "GET", "health", undefined, two[0].data.token)).status, 200);

  const used = await refusal(s, { code, clientId: "someone-else" });
  assert.deepEqual([used.status, used.body.reason], [410, "used"]);
  assert.match(used.body.error, /^Another phone already used this code\. On your Mac, run .*halfwild pair for a new one\.$/);
  const older = await newCode(s);
  await newCode(s);
  const retired = await refusal(s, { code: older, clientId: "late" });
  assert.deepEqual([retired.status, retired.body.reason], [410, "expired"], "a newer code retires one nobody used");
  assert.match(retired.body.error, /^This code has run out\./);

  assert.deepEqual(await refusal(s, { code: "0".repeat(32), clientId: "guess" }), { status: 404, body: { error: "not found" } });
  assert.deepEqual(await refusal(s, {}), { status: 404, body: { error: "not found" } });
  assert.deepEqual(await refusal(s, { code: older }), { status: 400, body: { error: "Connecting with a code needs a clientId." } });
  assert.deepEqual(await refusal(s, { code: "x".repeat(5000), clientId: "big" }), { status: 413, body: { error: "That's too large to send." } });
});

test("ten minutes is the code's life, even for the phone that used it", () => {
  const phones = new Phones(new DatabaseSync(":memory:"), () => ({}));
  const at = Date.now();
  const { code } = phones.newCode(undefined, at);
  assert.ok(phones.trade(code, "a", {}, at + 9 * 60_000));
  assert.throws(() => phones.trade(code, "a", {}, at + 11 * 60_000), { status: 410 });
});

test("codes and tokens are kept only as hashes, and neither one is in the log", async () => {
  const code = await newCode(s);
  const { token } = (await withCode(s, code))[0].data;
  const db = new DatabaseSync(join(s.home, "data.db"));
  const kept = JSON.stringify([db.prepare("select * from phones").all(), db.prepare("select * from pair_codes").all()]);
  for (const secret of [code, token, s.token]) {
    assert.ok(!kept.includes(secret));
    assert.ok(!s.log().includes(secret));
  }
});

test("only the Mac's key, used on the Mac, makes codes, lists phones and removes them", async () => {
  const { token, phone } = await pair(s);
  const mine: [string, string][] = [["POST", "connect/code"], ["GET", "connect"], ["POST", "connect/proof"], ["GET", "phones"], ["DELETE", `phones/${phone}`]];
  for (const [method, path] of mine) assert.equal((await call(s, method, path, method === "POST" ? {} : undefined, token)).status, 404, `${method} ${path} from a phone`);
  // The same key through a tunnel: Tailscale and Cloudflare both connect from this Mac, and say so.
  for (const headers of [{ "x-forwarded-for": "100.64.0.9" }, { "cf-connecting-ip": "203.0.113.9" }, { "tailscale-user-login": "sam@example.com" }]) {
    assert.equal((await raw(s, "phones", { headers: { authorization: `Bearer ${s.token}`, ...headers } as any })).status, 404);
  }
  assert.equal((await raw(s, "health", { headers: { authorization: `Bearer ${s.token}`, "x-forwarded-for": "100.64.0.9" } })).status, 200);
});

test("the list says who's paired; removing one ends its token, its pushes and its open streams at once", async () => {
  const { token, phone } = await pair(s);
  const other = await pair(s);
  await call(s, "POST", "devices", { apnsToken: "ab".repeat(32) }, token);
  await call(s, "POST", "devices", { apnsToken: "cd".repeat(32) }, other.token);
  const row = (await call(s, "GET", "phones")).body.phones.find((p: any) => p.id === phone);
  assert.deepEqual([row.name, row.model, row.system, row.push], ["iPhone", "iPhone18,2", "iOS 27.2", true]);
  assert.ok(Date.parse(row.pairedAt) && Date.parse(row.lastSeenAt));

  const thread = (await call(s, "POST", "threads", {})).body.id;
  const heard: Event[] = [];
  const open = send(s, thread, { text: "slow", clientId: "removed-1" }, (e) => heard.push(e), token);
  while (!heard.some((e) => e.event === "delta")) await sleep(10);
  assert.deepEqual((await call(s, "DELETE", `phones/${phone}`)).body, { ok: true });
  assert.ok(!(await open).some((e) => e.event === "done"), "the stream closed before the reply was finished");
  assert.equal((await call(s, "GET", "threads", undefined, token)).status, 404);
  assert.equal((await call(s, "GET", "threads", undefined, other.token)).status, 200);
  const db = new DatabaseSync(join(s.home, "data.db"));
  assert.deepEqual(db.prepare("select token from devices").all().map((r: any) => r.token), ["cd".repeat(32)]);
  const gone = await call(s, "DELETE", `phones/${phone}`);
  assert.equal(gone.status, 410);
  assert.ok(gone.body.error);
});

test("a phone removed while one of its calls is still arriving gets nothing from that call", async () => {
  const keyed = await startServer({ apns: { keyFile: "AuthKey_TEST.p8", keyId: "TEST", teamId: "TEAM", bundleId: "com.example.agent" } });
  try {
    const { token, phone } = await pair(keyed);
    const push = "ab".repeat(32);
    const calls = [
      await inHalves(keyed, "devices", { apnsToken: push }, token),
      await inHalves(keyed, "activities", { token: push, clientId: "late-0001" }, token),
      await inHalves(keyed, "activities/start-token", { token: push }, token),
      await inHalves(keyed, "connect", { phone: { name: "Gone" } }, token),
      await inHalves(keyed, "threads", { title: "From nobody" }, token),
      await inHalves(keyed, "threads/messages/messages", { text: "hi", clientId: "late-0002" }, token),
      await inHalves(keyed, "uploads/audio?clientId=late-0003&ext=caf", "caff and a few words of sound", token),
    ];
    assert.deepEqual((await call(keyed, "DELETE", `phones/${phone}`)).body, { ok: true });
    for (const c of calls) assert.deepEqual(await c.finish(), { status: 404, text: '{"error":"not found"}' });
    const db = new DatabaseSync(join(keyed.home, "data.db"));
    for (const table of ["devices", "activity_start_tokens"]) assert.equal((db.prepare(`select count(*) as n from ${table}`).get() as any).n, 0, table);
    assert.equal((db.prepare("select count(*) as n from messages where role = 'person'").get() as any).n, 0);
  } finally { await keyed.stop(); }
});

test("a phone that goes away while the agent wakes says so to the Mac, and its next call starts again", async () => {
  const fresh = await startServer({ fakeConnect: "checking:1" });
  try {
    const leave = new AbortController();
    const res = await raw(fresh, "connect", { method: "POST", body: JSON.stringify({ code: await newCode(fresh), clientId: "leaves" }), signal: leave.signal });
    const hello = Buffer.from((await (res.body as any).getReader().read()).value).toString();
    leave.abort();
    while ((await stage(fresh)).stage === "waking") await sleep(50);
    const left = await stage(fresh);
    assert.deepEqual([left.stage, left.phone.name], ["left", "iPhone"]);
    await stream(fresh, "connect", {}, undefined, hello.match(/"token":"(\w+)"/)![1]);
    assert.equal((await stage(fresh)).stage, "ready");
  } finally { await fresh.stop(); }
});

test("while a code waits, another phone connecting doesn't look like the one the Mac is waiting for", async () => {
  const other = await pair(s);
  const code = await newCode(s);
  await stream(s, "connect", {}, undefined, other.token);
  assert.equal((await stage(s)).stage, "waiting");
  const { phone } = (await withCode(s, code))[0].data;
  assert.deepEqual([(await stage(s)).stage, (await stage(s)).phone.id], ["ready", phone]);
  await stream(s, "connect", {}, undefined, other.token);
  assert.equal((await stage(s)).phone.id, other.phone, "with no code waiting, the newest one counts");
});

test("unpairing in the app forgets the phone, and the code it came with can't bring it back", async () => {
  const code = await newCode(s);
  const { token, phone } = (await withCode(s, code, "leaver"))[0].data;
  assert.deepEqual((await call(s, "DELETE", "connect", undefined, token)).body, { ok: true });
  assert.equal((await call(s, "GET", "health", undefined, token)).status, 404);
  assert.ok(!(await call(s, "GET", "phones")).body.phones.some((p: any) => p.id === phone));
  assert.equal((await refusal(s, { code, clientId: "leaver" })).status, 410);
});

test("once the thread holds anything else there's no hello, and nothing is spent", async () => {
  await send(s, "messages", { text: "hi", clientId: "talk-1" });
  const events = await withCode(s, await newCode(s));
  assert.deepEqual(names(events), ["hello", "agent", "agent", "done"]);
  assert.deepEqual(events.at(-1)!.data, { first: false });
});

test("the Mac's proof is one real reply that's stored nowhere, so the hello is still first", async () => {
  const fresh = await startServer();
  try {
    const proof = await stream(fresh, "connect/proof", {});
    assert.deepEqual(names(proof), ["status", "delta", "done"]);
    assert.deepEqual(Object.keys(proof.at(-1)!.data), ["durationMs"]);
    assert.deepEqual((await call(fresh, "GET", "threads/messages/messages")).body.messages, []);
    assert.equal((await withCode(fresh, await newCode(fresh))).at(-1)!.data.first, true);
  } finally { await fresh.stop(); }
});

test("every way connecting can go wrong, on purpose, while the server runs", async () => {
  const fresh = await startServer();
  const last = async () => (await withCode(fresh, await newCode(fresh))).at(-1)!;
  try {
    // The check the server makes as it starts is over, so the next one is the phone's own.
    while ((await call(fresh, "GET", "health")).body.agent.state === "checking") await sleep(20);
    setConfig(fresh, { fakeConnect: "agent:auth" });
    const agent = await last();
    assert.deepEqual([agent.event, agent.data.stage, agent.data.code, agent.data.retryable], ["error", "agent", "auth", true]);
    assert.match(agent.data.message, /On your Mac, run .*halfwild key\.$/);
    assert.deepEqual((await stage(fresh)).problem, agent.data);
    const health = (await call(fresh, "GET", "health")).body;
    assert.deepEqual([health.ok, health.agent.state, health.agent.problem], [true, "problem", { code: "auth", message: agent.data.message }]);

    setConfig(fresh, { fakeConnect: "hello:busy" });
    const hello = await last();
    assert.deepEqual([hello.event, hello.data.stage, hello.data.code, hello.data.retryable], ["error", "hello", "busy", true]);
    assert.deepEqual((await call(fresh, "GET", "threads/messages/messages")).body.messages, [], "a failed hello stores nothing");

    setConfig(fresh, { fakeConnect: "", dailyReplies: 1 });
    assert.equal((await last()).data.code, "daily_limit", "the hello that failed counted");
    setConfig(fresh, { dailyReplies: 50 });

    setConfig(fresh, { fakeConnect: "expired" });
    assert.equal((await refusal(fresh, { code: await newCode(fresh), clientId: "x" })).body.reason, "expired");
    assert.deepEqual(await stage(fresh), { stage: "idle" });

    setConfig(fresh, { fakeConnect: "drop" });
    const code = await newCode(fresh);
    await assert.rejects(withCode(fresh, code, "dropped"));
    const again = await withCode(fresh, code, "dropped");
    assert.deepEqual([again[0].event, again.at(-1)!.data.first], ["hello", true], "the same code and clientId get in, and it says hello at last");

    const slow = await startServer({ fakeConnect: "slow:1,checking:1" });
    try {
      const at: Record<string, number> = {};
      const from = Date.now();
      await withCode(slow, await newCode(slow), "slow", (e) => { at[e.event === "agent" ? e.data.state : e.event] ??= Date.now() - from; });
      assert.ok(at.hello < 500 && at.ready > 900 && at.delta - at.ready > 900, JSON.stringify(at));
    } finally { await slow.stop(); }
  } finally { await fresh.stop(); }
});

test("a second phone joins a hello that's still being said, and hanging up doesn't stop it", async () => {
  const fresh = await startServer({ fakeConnect: "slow:1" });
  try {
    const one = withCode(fresh, await newCode(fresh), "one");
    await sleep(500);
    const two = withCode(fresh, await newCode(fresh), "two");
    const [x, y] = await Promise.all([one, two]);
    assert.equal(x.at(-1)!.data.id, y.at(-1)!.data.id);
  } finally { await fresh.stop(); }

  const alone = await startServer({ fakeConnect: "slow:1" });
  try {
    const leave = new AbortController();
    const res = await raw(alone, "connect", { method: "POST", body: JSON.stringify({ code: await newCode(alone), clientId: "gone" }), signal: leave.signal });
    assert.equal(res.status, 200);
    await sleep(500);
    leave.abort();
    for (let i = 0; i < 200 && (await stage(alone)).stage !== "ready"; i++) await sleep(50);
    assert.equal((await stage(alone)).stage, "ready");
    assert.equal((await call(alone, "GET", "threads/messages/messages")).body.messages.length, 1);
  } finally { await alone.stop(); }
});

// MARK: A setup from before codes

test("an older config.json and data.db: the phone stays paired, gets its pushes, and is let go by id", async () => {
  const made = await makeHome();
  const token = "0f".repeat(24);
  const { macToken: _none, ...old } = { ...JSON.parse(readFileSync(join(made.home, "config.json"), "utf8")), token };
  writeFileSync(join(made.home, "config.json"), JSON.stringify({ ...old, extra: "kept" }), { mode: 0o644 });
  const db = new DatabaseSync(join(made.home, "data.db"));
  db.exec(`create table devices (token text primary key, added_at text); insert into devices values ('${"ab".repeat(32)}', '2026-11-10T15:30:00Z');`);
  db.close();

  const older = await startIn({ ...made, token });
  try {
    const now = config(older);
    assert.match(now.macToken, /^[0-9a-f]{64}$/, "the server made ./halfwild its key");
    assert.deepEqual([now.token, now.extra], [token, "kept"]);
    assert.equal(statSync(join(older.home, "config.json")).mode & 0o777, 0o600);

    const health = (await call(older, "GET", "health")).body;
    assert.deepEqual([health.model, health.agent.id], ["fake", "fake"]);
    assert.equal((await send(older, "messages", { text: "still here", clientId: "older-0001" })).at(-1)!.event, "done");
    const connected = await stream(older, "connect", {});
    assert.deepEqual([connected[0].data.phone, connected[0].data.token, connected.at(-1)!.data], ["old", undefined, { first: false }]);
    assert.equal((await call(older, "GET", "phones")).status, 404, "the shared token isn't the Mac's key");
    assert.deepEqual((await call(older, "DELETE", "connect")).body, { ok: true });
    assert.equal((await call(older, "GET", "health")).status, 200, "one phone leaving doesn't lock out the others");

    const mac = { ...older, token: now.macToken };
    assert.deepEqual((await call(mac, "GET", "phones")).body.phones, [{ id: "old", name: "Phones paired before", push: true }]);
    assert.deepEqual((await call(mac, "DELETE", "phones/old")).body, { ok: true });
    assert.equal((await call(older, "GET", "health")).status, 404);
    assert.deepEqual((await call(mac, "GET", "phones")).body.phones, []);
    assert.deepEqual([config(older).token, config(older).extra], [undefined, "kept"]);
  } finally { await older.stop(); }
});

test("a phone's name cut where an emoji sits keeps the whole emoji", () => {
  assert.equal(phoneInfo({ name: "x".repeat(79) + "\u{1f331} and more" }).name, "x".repeat(79) + "\u{1f331}");
});
