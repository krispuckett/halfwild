// Photos, files and voice memos through a running server: saved, read to the model, stored on the
// message, and served back with the token.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readdirSync } from "node:fs";
import { request } from "node:http";
import { join } from "node:path";
import { ownWords } from "../media.ts";
import { startServer, startIn, makeHome, call, send, sleep, fixture, type Running, type Event } from "./helpers.ts";

let s: Running;
before(async () => { s = await startServer(); });
after(async () => { await s.stop(); });

const finalWords = (events: Event[]) => events.filter((e) => e.event === "delta").at(-1)!.data.markdown as string;
const stored = async (id: string, thread = "messages") =>
  (await call(s, "GET", `threads/${thread}/messages?limit=200`)).body.messages.find((m: any) => m.id === id);

/** GET a ref the way the app does: the full path, with the token. */
const fetchRef = (ref: string, token = s.token) => fetch(new URL(ref, s.base), { headers: { authorization: `Bearer ${token}` } });

function uploadAudio(body: Buffer, clientId: string, ext = "m4a") {
  return fetch(`${s.base}uploads/audio?clientId=${clientId}&ext=${ext}`, {
    method: "POST",
    headers: { authorization: `Bearer ${s.token}`, "content-type": ext === "caf" ? "audio/x-caf" : "audio/mp4" },
    body: new Uint8Array(body),
  });
}

test("photos are saved, read to the model, kept on the message, and served back with the token", async () => {
  const events = await send(s, "messages", {
    text: "what's this?", clientId: "media-photo-0001",
    images: [fixture("sky.jpg"), fixture("sky.png")], imageText: ["", "SKY"],
  });
  assert.equal(events.at(-1)!.event, "done");
  assert.match(finalWords(events), /You sent 2 photos/);
  assert.match(finalWords(events), /Words read off them: SKY/);

  const person = await stored(events[0].data.id);
  assert.equal(person.text, "what's this?");
  assert.deepEqual(person.images, ["/app/v1/uploads/media-photo-0001-photo-1.jpg", "/app/v1/uploads/media-photo-0001-photo-2.png"]);

  const jpg = await fetchRef(person.images[0]);
  assert.equal(jpg.status, 200);
  assert.equal(jpg.headers.get("content-type"), "image/jpeg");
  assert.deepEqual(Buffer.from(await jpg.arrayBuffer()), fixture("sky.jpg", true));
  const png = await fetchRef(person.images[1]);
  assert.equal(png.headers.get("content-type"), "image/png");
  assert.deepEqual(Buffer.from(await png.arrayBuffer()), fixture("sky.png", true));

  assert.equal((await fetchRef(person.images[0], "wrong")).status, 404);
});

test("a photo with no words sends, and the thread's preview says Photo", async () => {
  const events = await send(s, "messages", { text: "", clientId: "media-photo-0002", images: [fixture("sky.png")] });
  assert.equal(events.at(-1)!.event, "done");
  const person = await stored(events[0].data.id);
  assert.equal(person.text, "");
  assert.equal(person.images.length, 1);
});

test("a file sent with no words has no blank lines above its name, and no words of its own", async () => {
  const events = await send(s, "messages", {
    text: "", clientId: "media-alone-0001", files: [{ name: "notes.txt", data: Buffer.from("Bread\n").toString("base64") }],
  });
  const person = await stored(events[0].data.id);
  assert.equal(person.text, "Attached: notes.txt");
  assert.equal(ownWords(person), "");
  assert.equal(ownWords({ text: "read this\n\nAttached: notes.txt", files: person.files }), "read this");
  assert.equal(ownWords({ text: "Attached: is what I wrote" }), "Attached: is what I wrote");
});

test("files: a PDF and a text file go to the model, the message says Attached, and they're served back", async () => {
  const events = await send(s, "messages", {
    text: "read these", clientId: "media-file-0001",
    files: [
      { name: "market.pdf", data: fixture("market.pdf") },
      { name: "notes.txt", data: Buffer.from("Bread\nEggs\n").toString("base64") },
      { name: "../../config.json", data: Buffer.from([0, 1, 2, 3]).toString("base64") },
    ],
  });
  assert.equal(events.at(-1)!.event, "done");
  const words = finalWords(events);
  assert.match(words, /market\.pdf \(as a PDF\)/);
  assert.match(words, /notes\.txt \(as text\)/);
  assert.match(words, /config\.json \(as its name only\)/);

  const person = await stored(events[0].data.id);
  // The same words the app shows in its bubble, so a reload doesn't change it.
  assert.equal(person.text, "read these\n\nAttached: market.pdf, notes.txt, config.json");
  assert.deepEqual(person.files.map((f: any) => f.name), ["market.pdf", "notes.txt", "config.json"]);
  assert.ok(person.files.every((f: any) => /^\/app\/v1\/uploads\/media-file-0001-file-\d-[A-Za-z0-9._-]+$/.test(f.ref)));

  const pdf = await fetchRef(person.files[0].ref);
  assert.equal(pdf.headers.get("content-type"), "application/pdf");
  assert.deepEqual(Buffer.from(await pdf.arrayBuffer()), fixture("market.pdf", true));
  // Nothing landed outside the uploads folder.
  assert.ok(existsSync(join(s.home, "config.json")));
  assert.ok(readdirSync(join(s.home, "workspace", "uploads")).includes("media-file-0001-file-3-config.json"));
});

test("a send the server won't take is refused with words before the stream opens, and stores nothing", async () => {
  const notAPicture = await call(s, "POST", "threads/messages/messages", { text: "x", clientId: "media-bad-0001", images: [Buffer.from("hello").toString("base64")] });
  assert.equal(notAPicture.status, 400);
  assert.match(notAPicture.body.error, /Photo 1 isn't a picture/);
  const tooMany = await call(s, "POST", "threads/messages/messages", { text: "x", clientId: "media-bad-0002", images: Array(11).fill(fixture("sky.png")) });
  assert.equal(tooMany.status, 413);
  const page = (await call(s, "GET", "threads/messages/messages?limit=200")).body.messages;
  assert.ok(!page.some((m: any) => m.text === "x"));
});

test("a picture sent as a file is held to a photo's limit, and everything together to one message's", async () => {
  const png = Buffer.alloc(4 * 1024 * 1024);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(png);
  const bigPicture = await call(s, "POST", "threads/messages/messages", { text: "x", clientId: "media-bad-0003", files: [{ name: "scan.png", data: png.toString("base64") }] });
  assert.equal(bigPicture.status, 413);
  assert.match(bigPicture.body.error, /"scan\.png" is too large a picture to send\. Pictures can be up to 3\.75 MB/);

  const plain = Buffer.alloc(6.1 * 1024 * 1024, "a").toString("base64");
  const tooMuch = await call(s, "POST", "threads/messages/messages", {
    text: "x", clientId: "media-bad-0004", files: [1, 2, 3].map((n) => ({ name: `part-${n}.bin`, data: plain })),
  });
  assert.equal(tooMuch.status, 413);
  assert.match(tooMuch.body.error, /too much to send in one message/);
});

test("uploads: names the server didn't make, and paths out of the folder, get 404", async () => {
  for (const path of ["uploads/..%2Fconfig.json", "uploads/%2e%2e", "uploads/.hidden", "uploads/nothing-here.jpg", "uploads/a%2Fb"]) {
    assert.equal((await fetch(s.base + path, { headers: { authorization: `Bearer ${s.token}` } })).status, 404, path);
  }
});

test("a voice memo: the audio uploads, the transcript goes into the turn, and the message plays it back", async () => {
  const up = await uploadAudio(fixture("hello.m4a", true), "MEMO-0001-AAAA");
  assert.equal(up.status, 200);
  const { ref } = await up.json();
  assert.equal(ref, "/app/v1/uploads/MEMO-0001-AAAA-memo.m4a");

  const events = await send(s, "messages", { text: "", clientId: "MEMO-0001-AAAA", memo: { ref, transcript: "buy bread on the way home", seconds: 42 } });
  assert.equal(events.at(-1)!.event, "done");
  assert.match(finalWords(events), /Voice memo, 0:42: "buy bread on the way home"/);

  const person = await stored(events[0].data.id);
  assert.equal(person.text, "Voice memo: buy bread on the way home");
  assert.equal(person.audio, ref);
  assert.equal(person.audioSeconds, 42);
  const audio = await fetchRef(ref);
  assert.equal(audio.headers.get("content-type"), "audio/mp4");
  assert.deepEqual(Buffer.from(await audio.arrayBuffer()), fixture("hello.m4a", true));
});

test("a voice memo with no words still lands, and the agent is told it came without words", async () => {
  const { ref } = await (await uploadAudio(fixture("hello.m4a", true), "MEMO-0002-BBBB")).json();
  const events = await send(s, "messages", { text: "", clientId: "MEMO-0002-BBBB", memo: { ref, transcript: "", seconds: 3 } });
  assert.equal(events.at(-1)!.event, "done");
  assert.match(finalWords(events), /Voice memo, 0:03, with no words/);
  const person = await stored(events[0].data.id);
  assert.equal(person.text, "Voice memo");
  assert.equal(person.audio, ref);
});

test("a memo whose audio never came still lands on its words, and no part of a key reaches the log", async () => {
  const ref = "/elsewhere/" + "x".repeat(90) + "/sk-ant-api03-straddles-the-cut";
  const events = await send(s, "messages", { text: "", clientId: "MEMO-0003-CCCC", memo: { ref, transcript: "call Ana", seconds: 2 } });
  assert.match(finalWords(events), /"call Ana"/);
  assert.match(s.log(), /audio the server doesn't have: \/elsewhere\//);
  assert.ok(!s.log().includes("sk-ant"));
});

test("a memo the Mac has no room for is refused in words, leaves nothing behind, and the server goes on", async () => {
  // A limit on how big a file may grow stands in for a full disk: 2,048 blocks of 512 bytes.
  const full = await startIn(await makeHome(), {}, ["/bin/sh", "-c", 'ulimit -f 2048; exec "$0" "$@"']);
  const memo = Buffer.concat([fixture("hello.m4a", true), Buffer.alloc(3 * 1024 * 1024)]);
  /** The memo in pieces of this size, each a moment after the last. */
  const upload = (piece: number) => new Promise<{ status?: number; body: any }>((resolve, reject) => {
    const req = request(`${full.base}uploads/audio?clientId=memo-full-${piece}&ext=m4a`, { method: "POST", headers: { authorization: `Bearer ${full.token}`, "content-length": memo.length } }, (res) => {
      let text = "";
      res.on("data", (c) => (text += c)).on("end", () => resolve({ status: res.statusCode, body: JSON.parse(text) }));
    });
    req.on("error", reject);
    req.setTimeout(8000, () => req.destroy(new Error("no answer in 8 seconds")));
    void (async () => { for (let at = 0; at < memo.length && !req.destroyed; at += piece) { req.write(memo.subarray(at, at + piece)); await sleep(2); } req.end(); })();
  });
  try {
    for (const piece of [16 * 1024, 64 * 1024, 1024 * 1024]) {
      assert.deepEqual(await upload(piece), { status: 500, body: { error: "The Mac couldn't save that memo. Its disk may be full." } }, `${piece}`);
      assert.deepEqual(readdirSync(join(full.home, "workspace", "uploads")), []);
    }
    assert.equal((await call(full, "GET", "health")).status, 200);
    assert.match(full.log(), /A memo couldn't be saved: .*EFBIG/);
  } finally { await full.stop(); }
});

test("an audio upload that isn't a memo is refused", async () => {
  assert.equal((await uploadAudio(Buffer.from("not audio at all"), "MEMO-0003-CCCC")).status, 400);
  assert.equal((await uploadAudio(fixture("hello.m4a", true), "bad/id")).status, 400);
  assert.equal((await uploadAudio(fixture("hello.m4a", true), "MEMO-0004-DDDD", "mp3")).status, 400);
  assert.equal((await uploadAudio(Buffer.alloc(0), "MEMO-0005-EEEE")).status, 400);
  assert.ok(!readdirSync(join(s.home, "workspace", "uploads")).some((n) => n.startsWith("MEMO-0003") || n.endsWith(".part")));
});

test("a share with photos goes into the home thread like any send", async () => {
  const events = await send(s, "messages", {
    text: "https://example.com/bread", clientId: "share-5E0F6A9B-1C2D-4E3F-8A7B-6C5D4E3F2A1B",
    images: [fixture("sky.jpg")], imageText: ["Sourdough"],
  });
  assert.equal(events.at(-1)!.event, "done");
  assert.match(finalWords(events), /You sent 1 photo\./);
  assert.match(finalWords(events), /Sourdough/);
  const person = await stored(events[0].data.id);
  assert.deepEqual(person.images, ["/app/v1/uploads/share-5E0F6A9B-1C2D-4E3F-8A7B-6C5D4E3F2A1B-photo-1.jpg"]);
  const threads = (await call(s, "GET", "threads")).body.threads;
  assert.equal(threads[0].id, "messages");
});

test("the same send again with its photos replays the answer and keeps one copy", async () => {
  const body = { text: "again", clientId: "media-again-0001", images: [fixture("sky.png")] };
  const first = await send(s, "messages", body);
  const second = await send(s, "messages", body);
  assert.equal(second[0].data.id, first[0].data.id);
  const page = (await call(s, "GET", "threads/messages/messages?limit=200")).body.messages;
  assert.equal(page.filter((m: any) => m.text === "again").length, 1);
  assert.equal(readdirSync(join(s.home, "workspace", "uploads")).filter((n) => n.startsWith("media-again-0001")).length, 1);
});

test("a file's name, a photo's words and a memo's transcript are cut between characters, never through an emoji", async () => {
  const seed = "\u{1f331}";
  const file = await send(s, "messages", { text: "hi", clientId: "media-emoji-0001", files: [{ name: "x".repeat(119) + seed + ".txt", data: Buffer.from("seeds").toString("base64") }] });
  assert.equal((await stored(file[0].data.id)).text, `hi\n\nAttached: ${"x".repeat(119)}${seed}`);
  const photo = await send(s, "messages", { text: "hi", clientId: "media-emoji-0002", images: [fixture("sky.jpg")], imageText: ["x".repeat(3999) + seed + " and more"] });
  assert.match(finalWords(photo), /Words read off them: x{3999}\u{1f331}(\n|$)/u);
  const memo = await send(s, "messages", { text: "", clientId: "media-emoji-0003", memo: { transcript: "x".repeat(19_999) + seed + " and more", seconds: 2 } });
  assert.equal((await stored(memo[0].data.id)).text, `Voice memo: ${"x".repeat(19_999)}${seed}`);
});
