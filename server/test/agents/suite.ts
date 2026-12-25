// What every agent has to do. Each agent's test file calls suite() with how to open itself on a
// fixture; the cases, what's sent and what has to come of it are here, the same for all.
//
// A case goes the whole way: a message into turn.ts, the agent, its fixture, and back out as the
// phone's events and what's stored. The fixtures (play.ts) have to answer these words:
//
//   ready          check() says it's ready
//   append         REPLY, in pieces
//   whole          REPLY, in one go, with no pieces before it
//   preamble       "Let me look that up.", a web search, then REPLY
//   tool           calls todo_add with {"title": "Buy bread"}, then "Added."
//   stop           "One, two" and then nothing for a long time, until it's stopped; then a second turn: REPLY
//   crash          "One, two", and it dies; then a second turn: REPLY
//   photo, pdf     REPLY
//   resume         two turns, each REPLY, and the second picks up the first one's session
//   lost           a turn, REPLY; then its session can't be found, so it starts again: REPLY
//   queued         two turns, each REPLY
//   quiet          a turn that ends with no words
//   error-<code>   the provider's own error for each of the agent's `codes`
//
// An agent in a folder also has to keep the folder's rules. Those cases need no fixture of their
// own: they look at what its program was started with and told on `append` (Bench.folder).

import { test } from "node:test";
import assert from "node:assert/strict";
import { realpathSync, symlinkSync } from "node:fs";
import { join } from "node:path";
import { fixture, sleep, temp } from "../helpers.ts";
import { Store } from "../../store.ts";
import { Turns, type Send } from "../../turn.ts";
import { Todos } from "../../todos.ts";
import { saveMedia, noMedia } from "../../media.ts";
import { ToolServer } from "../../agents/tool-server.ts";
import { inFolder } from "../../agents/index.ts";
import { NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import type { Agent, Code } from "../../agents/agent.ts";
import type { Access } from "../../config.ts";

export const REPLY = "It opens at 8 and runs until noon.";

export type Case = "ready" | "append" | "whole" | "preamble" | "tool" | "stop" | "crash" | "photo" | "pdf" | "resume" | "lost" | "queued" | "quiet" | `error-${Code}`;

/** The agent playing a case, and what it was sent: one entry for each time it was asked, all of it as text. */
export type Opened = { agent: Agent; asked: () => string[]; close?: () => void };

/** What a folder agent's program got: where it was started, its environment, and everything else (arguments, settings, messages) as text. */
export type Given = { where: string; env: Record<string, string>; rest: string };

export type FolderBench = {
  /** The agent in this folder with this access, playing `append`. */
  open: (path: string, access: Access) => Opened & { given: () => Given };
  /** What the program is told only with "full", like "danger-full-access". */
  onlyFull: string[];
  /** The provider's key, or null when the program has its own sign-in. */
  key: string | null;
  /** What tells the program to keep that key from the commands it runs. */
  keepsKey: string[];
};

export type Bench = {
  name: string;
  open: (name: Case) => Opened | Promise<Opened>;
  /** Every code the agent can tell apart. Each needs its error-<code> fixture. */
  codes: Code[];
  /** How to open it in a folder, or why it never runs in one. */
  folder: FolderBench | string;
  /** A case this agent can't have, and why. */
  without?: Partial<Record<Case, string>>;
};

type Heard = { event: string; data: any };

/** A thread of its own with the real turn machinery, and the agent at the end of it. */
async function room(opened: Opened) {
  const store = new Store(join(temp("halfwild suite"), "data.db"), "Halfwild");
  const todos = new Todos(store.db);
  const toolServer = await new ToolServer().listen();
  const config = { name: "Halfwild", port: 0, agent: { id: opened.agent.id } };
  const turns = new Turns(store, config, () => {}, { agent: opened.agent, todos, toolServer });
  let n = 0;
  return {
    store, todos, turns,
    async send(text: string, extra: Partial<Send> = {}, onEvent: (e: Heard) => void = () => {}) {
      const heard: Heard[] = [];
      const send = { text, clientId: `suite-${opened.agent.id}-${++n}`, ...extra };
      const media = extra.images || extra.files ? saveMedia(send) : noMedia();
      await turns.send("messages", send, { connected: () => true, emit: (event, data) => { heard.push({ event, data }); onEvent({ event, data }); } }, media);
      return heard;
    },
    replies: () => store.messages("messages", 50).rows.filter((m) => m.role === "agent").map((m) => m.markdown),
    close() { toolServer.close(); opened.agent.close?.(); opened.close?.(); },
  };
}

const lastWords = (heard: Heard[]) => heard.findLast((e) => e.event === "delta")?.data.markdown;
const statuses = (heard: Heard[]) => heard.filter((e) => e.event === "status").map((e) => e.data.text);

/** Holds what a folder agent's program got, with each access, to the rules every one of them keeps. */
export function checkGiven(look: Given, full: Given, { onlyFull, key, keepsKey }: Pick<FolderBench, "onlyFull" | "key" | "keepsKey">) {
  for (const [access, given] of [["look", look], ["full", full]] as const) {
    const all = JSON.stringify(given.env) + given.rest;
    for (const rule of [...NEVER_READ, ...halfwildFolders()]) assert.ok(given.rest.includes(rule), `with ${access}, it's never told to keep out of ${rule}`);
    if (key === null) continue;
    assert.ok(!given.rest.includes(key), `with ${access}, the key is somewhere other than its environment`);
    assert.ok(keepsKey.length, "say what keeps the key from the commands it runs");
    for (const words of keepsKey) assert.ok(all.includes(words), `with ${access}, ${words} is missing, so its commands get the key`);
  }
  assert.ok(onlyFull.length, "say what only full access is told");
  for (const words of onlyFull) {
    assert.ok(full.rest.includes(words), `full access is never told ${words}`);
    assert.ok(!look.rest.includes(words), `look is told ${words}`);
  }
}

export function suite(bench: Bench) {
  const it = (name: Case, what: string, body: (r: Awaited<ReturnType<typeof room>>, o: Opened) => Promise<void>) =>
    test(`${bench.name}, ${name}: ${what}`, { skip: bench.without?.[name], timeout: 20_000 }, async () => {
      const opened = await bench.open(name);
      opened.agent = inFolder(opened.agent);
      const r = await room(opened);
      try { await body(r, opened); } finally { r.close(); }
    });

  it("ready", "the free check passes", async (_r, { agent }) => {
    assert.deepEqual(await agent.check(AbortSignal.timeout(5000)), { ok: true });
  });

  it("append", "a reply in pieces shows as it comes and is stored whole", async (r, { asked }) => {
    process.env.HALFWILD_SUITE_PRIVATE = "nobody-else-should-see-this";
    const heard = await r.send("When does the farmers market open?");
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.equal(lastWords(heard), REPLY);
    assert.deepEqual(r.replies(), [REPLY]);
    const [sent] = asked();
    assert.ok(sent.includes("When does the farmers market open?"), "it got the message");
    assert.match(sent, /It's now .*\d{4}-\d{2}-\d{2}T/, "and the time");
    assert.ok(sent.includes("checklist"), "and how to write a card");
    assert.ok(!sent.includes("nobody-else-should-see-this"), "and nothing from the server's own environment");
  });

  it("append", "someone away from the Mac is told of on their own clock", async (r, { asked }) => {
    const heard = await r.send("What time is it?", { timeZone: "Asia/Kathmandu" });
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.match(asked()[0], /It's now .*\+05:45, Asia\/Kat/);
  });

  it("append", "the words a message is about reach it", async (r, { asked }) => {
    const id = r.store.addReply("messages", "Bring a trowel and gloves.", [], "suite-quoted", 1);
    const heard = await r.send("What's this?", { quote: { id, excerpt: "trowel", passage: true } });
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.match(asked()[0], /asking about them: \\*"trowel/);
  });

  it("whole", "a reply that comes in one go is kept", async (r) => {
    const heard = await r.send("When does it open?");
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.deepEqual(r.replies(), [REPLY]);
  });

  it("preamble", "what it says before a tool isn't part of the reply, and the search shows", async (r) => {
    const heard = await r.send("Look it up");
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.deepEqual(r.replies(), [REPLY]);
    assert.ok(statuses(heard).includes("Searching the web"), statuses(heard).join(", "));
  });

  it("tool", "it adds a to-do with Halfwild's own tool, and the card lands under this reply", async (r) => {
    const heard = await r.send("Put bread on my list");
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.deepEqual(r.todos.list().map((t) => t.title), ["Buy bread"]);
    const card = heard.find((e) => e.event === "card")!.data;
    assert.deepEqual([card.type, card.title], ["reminder", "Buy bread"]);
    assert.ok(statuses(heard).includes("Adding a to-do"), statuses(heard).join(", "));
    assert.deepEqual(r.replies(), ["Added."]);
  });

  it("stop", "Stop ends it soon, keeps nothing, and the next message works", async (r) => {
    let at = 0;
    const first = r.send("Count", { clientId: "suite-stop" }, (e) => { if (e.event === "delta" && !at) { at = Date.now(); r.turns.stop("suite-stop"); } });
    const heard = await first;
    assert.ok(at, "some words came first");
    assert.ok(Date.now() - at < 4500, "it let go by itself");
    assert.equal(heard.at(-1)!.data.stopped, true);
    assert.deepEqual(r.replies(), []);
    assert.equal((await r.send("And now?")).at(-1)!.event, "done");
    assert.deepEqual(r.replies(), [REPLY]);
  });

  it("crash", "one that dies halfway fails in plain words, and the next message works", async (r) => {
    const heard = await r.send("Count");
    assert.deepEqual([heard.at(-1)!.event, heard.at(-1)!.data.code], ["error", "unknown"]);
    assert.deepEqual(r.replies(), []);
    assert.equal((await r.send("And now?")).at(-1)!.event, "done");
    assert.deepEqual(r.replies(), [REPLY]);
  });

  it("photo", "a photo reaches it, with the words the phone read off it", async (r, { agent, asked }) => {
    const heard = await r.send("What's this?", { images: [fixture("sky.png")], imageText: ["EXIT 12"], clientId: `suite-photo-${bench.name}` });
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    const sent = asked().at(-1)!;
    assert.ok(sent.includes("EXIT 12"), "the words off it");
    if (agent.can.images) assert.ok(sent.includes(fixture("sky.png")) || sent.includes("-photo-1.png"), "the picture, or where it is");
  });

  it("pdf", "a PDF reaches it, or it's told one came that it can't open; a text file's words always do", async (r, { agent, asked }) => {
    const files = [{ name: "market.pdf", data: fixture("market.pdf") }, { name: "notes.txt", data: Buffer.from("Bring bags").toString("base64") }];
    const heard = await r.send("Read these", { files, clientId: `suite-pdf-${bench.name}` });
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    const sent = asked().at(-1)!;
    if (agent.can.pdfs) assert.ok(sent.includes(fixture("market.pdf")) || sent.includes("-market.pdf"), "the PDF, or where it is");
    else assert.match(sent, /market\.pdf\\*", a file you can't open here/);
    assert.ok(sent.includes("Bring bags"), "the text file");
  });

  it("resume", "the next message picks up the session and sends only what's new", async (r, { asked }) => {
    await r.send("Remember the heron");
    assert.equal((await r.send("What did I say?")).at(-1)!.event, "done");
    assert.equal(asked().length, 2);
    assert.ok(!asked()[1].includes("Remember the heron"), "the first message isn't sent again");
  });

  it("lost", "a session that's gone starts again from the thread's own messages", async (r, { asked }) => {
    await r.send("Remember the heron");
    const heard = await r.send("What did I say?");
    assert.equal(heard.at(-1)!.event, "done", JSON.stringify(heard.at(-1)));
    assert.equal(r.replies().length, 2);
    assert.ok(asked().at(-1)!.includes("Remember the heron"), "the conversation went along");
  });

  it("queued", "a message that waited sees the reply before it, and the first never sees the second", async (r, { asked }) => {
    const first = r.send("First question");
    await sleep(5);
    const [a, b] = await Promise.all([first, r.send("Second question")]);
    assert.deepEqual([a.at(-1)!.event, b.at(-1)!.event], ["done", "done"]);
    assert.ok(!asked()[0].includes("Second question"));
    assert.ok(asked().at(-1)!.includes("Second question"));
  });

  it("quiet", "a turn with no words says so", async (r) => {
    const heard = await r.send("Say nothing");
    assert.deepEqual([heard.at(-1)!.event, heard.at(-1)!.data.code], ["error", "empty"]);
  });

  test(`${bench.name}, folder: it runs where it was told, stays out of keys and Halfwild's own files, and look can't do what full can`,
    { skip: typeof bench.folder === "string" && bench.folder, timeout: 20_000 }, async () => {
      const folder = bench.folder as FolderBench;
      const garden = temp("halfwild garden");
      const link = join(temp("halfwild link"), "garden");
      symlinkSync(garden, link);
      const seen: Partial<Record<Access, Given>> = {};
      for (const access of ["look", "full"] as const) {
        const opened = folder.open(link, access);
        assert.deepEqual([opened.agent.folder, opened.agent.access], [link, access]);
        opened.agent = inFolder(opened.agent);
        const r = await room(opened);
        try {
          const end = (await r.send("When does it open?")).at(-1)!;
          assert.equal(end.event, "done", JSON.stringify(end));
          seen[access] = opened.given();
        } finally { r.close(); }
        assert.equal(seen[access]!.where, realpathSync.native(garden), "the folder itself, which turn.folder has, and never a link");
      }
      checkGiven(seen.look!, seen.full!, folder);
    });

  for (const code of bench.codes) {
    it(`error-${code}`, "comes back as that code, in Halfwild's words", async (r) => {
      const heard = await r.send("Hello");
      const end = heard.at(-1)!;
      assert.deepEqual([end.event, end.data.code], ["error", code]);
      assert.deepEqual(r.replies(), []);
    });
  }
}
