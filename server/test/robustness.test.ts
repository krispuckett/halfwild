// What a stranger's client, or a broken one, can throw at the server: bodies that aren't objects,
// sends with nothing in them, ids that can't be decoded, a token without "Bearer", a body past the
// limit, paths that try to leave the uploads folder
// and a local certificate that has run out. Each gets a plain answer, and the server keeps running.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { request as httpsRequest } from "node:https";
import { spawn, execFileSync } from "node:child_process";
import { readFileSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";
import { startServer, makeHome, call, send, serverDir, type Running } from "./helpers.ts";
import { daysLeft, ensureCert } from "../tls.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

/** A raw call, for bodies fetch won't send as they are. */
async function raw(method: string, path: string, body: string, headers: Record<string, string> = {}) {
  const res = await fetch(s.base + path, { method, headers: { authorization: `Bearer ${s.token}`, ...headers }, body });
  const text = await res.text();
  return { status: res.status, body: text.startsWith("{") ? JSON.parse(text) : text };
}

test("a body that isn't a JSON object gets 400 with words, on every route that reads one", async () => {
  for (const [method, path] of [["POST", "threads"], ["POST", "threads/messages/messages"], ["POST", "threads/messages/stop"],
    ["PATCH", "threads/messages"], ["POST", "devices"], ["POST", "reminders"], ["POST", "reminders/update"]]) {
    for (const body of ["null", "[1, 2]", '"words"', "7", "{nope"]) {
      const answer = await raw(method, path, body);
      assert.equal(answer.status, 400, `${method} ${path} with ${body}`);
      assert.ok(answer.body.error, `${method} ${path} with ${body}`);
    }
  }
  assert.equal((await call(s, "GET", "health")).status, 200);
});

test("a send with text that isn't words, or with nothing to answer, is refused before a turn starts", async () => {
  assert.equal((await raw("POST", "threads/messages/messages", JSON.stringify({ text: 5, clientId: "robust-0001" }))).status, 400);
  const empty = await raw("POST", "threads/messages/messages", JSON.stringify({ text: "  ", clientId: "robust-0002" }));
  assert.equal(empty.status, 400);
  assert.match(empty.body.error, /needs words/);
  const stored = (await call(s, "GET", "threads/messages/messages")).body.messages;
  assert.ok(!stored.some((m: any) => m.text === "" || m.text === "  "));
});

test("an id that can't be percent-decoded names nothing: 404, never a 500", async () => {
  assert.equal((await call(s, "GET", "threads/%E0%A4%A/messages")).status, 404);
  assert.equal((await call(s, "PATCH", "threads/%E0%A4%A", { title: "x" })).status, 404);
  assert.equal((await call(s, "POST", "threads/%ZZ/messages", { text: "hi" })).status, 404);
  assert.equal((await call(s, "POST", "reminders/%ZZ/done", {})).status, 404);
  assert.equal((await call(s, "GET", "uploads/%ZZ")).status, 404);
});

test("the token only counts as `Bearer <token>`", async () => {
  const bare = await fetch(s.base + "health", { headers: { authorization: s.token } });
  assert.equal(bare.status, 404);
  const lower = await fetch(s.base + "health", { headers: { authorization: `bearer ${s.token}` } });
  assert.equal(lower.status, 404);
  assert.equal((await call(s, "GET", "health", undefined, s.token + "x")).status, 404);
});

test("a body that says it's past the limit gets 413 at once, without waiting for it", async () => {
  const url = new URL(s.base + "threads/messages/messages");
  const answer = await new Promise<{ status: number; body: string }>((resolve, reject) => {
    const req = request(url, { method: "POST", headers: { authorization: `Bearer ${s.token}`, "content-length": String(30 * 1024 * 1024) } }, (res) => {
      let body = "";
      res.on("data", (c) => (body += c));
      res.on("end", () => resolve({ status: res.statusCode!, body }));
    });
    req.on("error", reject);
    req.write("{"); // and nothing more: the answer has to come anyway
  });
  assert.equal(answer.status, 413);
  assert.match(JSON.parse(answer.body).error, /too large/);
});

test("a body that runs past the limit without saying so is refused with words too", async () => {
  const url = new URL(s.base + "connect");
  const answer = await new Promise<{ status: number; body: string }>((resolve, reject) => {
    const req = request(url, { method: "POST" }, (res) => {
      let body = "";
      res.on("data", (c) => (body += c));
      res.on("end", () => resolve({ status: res.statusCode!, body }));
    });
    req.on("error", reject);
    req.write("x".repeat(5000)); // sent in chunks, with no length
  });
  assert.equal(answer.status, 413);
  assert.match(JSON.parse(answer.body).error, /too large/);
});

test("nothing outside the uploads folder can be read or written", async () => {
  for (const path of ["uploads/..%2F..%2Fconfig.json", "uploads/..%2Fconfig.json", "uploads/%2e%2e", "uploads/.env", "uploads/data.db"]) {
    assert.equal((await call(s, "GET", path)).status, 404, path);
  }
  const events = await send(s, "messages", {
    text: "a file with a sly name", clientId: "../../robust-0003",
    files: [{ name: "../../config.json", data: Buffer.from("not the config").toString("base64") }],
  });
  assert.equal(events.at(-1)!.event, "done");
  const person = (await call(s, "GET", "threads/messages/messages")).body.messages.findLast((m: any) => m.role === "person");
  const ref: string = person.files[0].ref;
  assert.match(ref, /^\/app\/v1\/uploads\/c[0-9a-f]{32}-file-1-config\.json$/);
  assert.equal(JSON.parse(readFileSync(join(s.home, "config.json"), "utf8")).macToken, s.token);
  const served = await fetch(new URL(ref, s.base), { headers: { authorization: `Bearer ${s.token}` } });
  assert.equal(await served.text(), "not the config");

  // A memo whose ref points outside the folder is kept without audio.
  await send(s, "messages", { text: "", clientId: "robust-0004", memo: { ref: "/app/v1/uploads/../config.json", transcript: "hi", seconds: 2 } });
  const memo = (await call(s, "GET", "threads/messages/messages")).body.messages.findLast((m: any) => m.role === "person");
  assert.equal(memo.text, "Voice memo: hi");
  assert.equal(memo.audio, undefined);
});

test("what's said, sent and kept is for this Mac's own account to read", async () => {
  const mode = (path: string) => (statSync(join(s.home, path)).mode & 0o777).toString(8);
  assert.deepEqual(["data.db", "persona.md", "workspace"].map(mode), ["600", "600", "700"]);
});

test("to-do times carry seconds next to their offset, which the app's ISO 8601 reader needs", async () => {
  await call(s, "POST", "reminders", { clientId: "robust-0005", title: "Call the bank", due: "2030-11-11T17:00" });
  const list = (await call(s, "GET", "reminders")).body.reminders;
  const ats = list.flatMap((r: any) => [r.moment?.at, ...r.later.map((l: any) => l.moment.at)]).filter(Boolean);
  assert.ok(ats.length > 3);
  for (const at of ats) assert.match(at, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$/, at);
});

test("a local certificate that has run out is made again when the server starts", async () => {
  const { home, port, token } = await makeHome({ host: "localhost" });
  const tls = join(home, "tls");
  ensureCert(tls);
  // Swap in a server certificate with one day left, signed by the same authority.
  execFileSync("openssl", ["x509", "-req", "-in", "/dev/stdin", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial", "-out", "server.crt", "-days", "1"], {
    cwd: tls, input: execFileSync("openssl", ["req", "-new", "-key", "server.key", "-subj", "/CN=localhost"], { cwd: tls }), stdio: ["pipe", "ignore", "ignore"],
  });
  assert.ok(daysLeft(join(tls, "server.crt"))! < 2);

  const child = spawn(process.execPath, ["--no-warnings", "server.ts"], {
    cwd: serverDir, env: { ...process.env, HALFWILD_HOME: home, HALFWILD_MODEL: "fake", ANTHROPIC_API_KEY: "" }, stdio: ["ignore", "pipe", "pipe"],
  });
  try {
    let out = "";
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("The server didn't start:\n" + out)), 15_000);
      const read = (c: Buffer) => { out += c; if (out.includes("is listening")) { clearTimeout(timer); resolve(); } };
      child.stdout!.on("data", read);
      child.stderr!.on("data", read);
    });
    assert.match(out, /made a new one, good for 8\d\d days/);
    assert.ok(daysLeft(join(tls, "server.crt"))! > 800);
    const status = await new Promise<number>((resolve, reject) => {
      httpsRequest(`https://localhost:${port + 1}/app/v1/health`, { ca: readFileSync(join(tls, "ca.crt")), headers: { authorization: `Bearer ${token}` } },
        (res) => { res.resume(); resolve(res.statusCode!); }).on("error", reject).end();
    });
    assert.equal(status, 200);
  } finally {
    await new Promise<void>((resolve) => { child.once("exit", () => resolve()); child.kill(); });
    rmSync(home, { recursive: true, force: true });
  }
});
