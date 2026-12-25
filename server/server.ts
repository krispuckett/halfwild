// The server: the routes the iPhone app calls (/app/v1/...). Run: npm start
//
// Each route's work lives in a plainly named file, one per CONTRACT.md section:
//   connect.ts     the first minute: a phone pairs, and the agent says hello; ./halfwild's own calls
//   phones.ts      one time codes and a token for each phone
//   store.ts       threads, messages, unread and search, in SQLite built into Node
//   turn.ts        the send: one message in, a streamed reply out, whichever agent answers
//   agents/        the agents: agent.ts says what one is, index.ts which there are
//   cards.ts       the cards a model may write, taken out of its words
//   names.ts       what a thread is called until the person names it
//   media.ts       photos, files and voice memos: saved, served back, and read to the agent
//   todos.ts       the to-do list, the agent's tools for it, and a ping at each one's time
//   activities.ts  a turn's Live Activity, kept up to date by push once the person leaves the app
//   apns.ts        pushes through Apple with your own key
//   log.ts         the log, with keys and tokens taken out
// A route this server doesn't answer gets 404, which the app reads as "this server doesn't do that".

import { createServer } from "node:https";
import { createServer as createHttpServer } from "node:http";
import type { IncomingMessage, ServerResponse } from "node:http";
import { chmodSync, readFileSync, existsSync, mkdirSync, readdirSync, statSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { agentSettings, changeConfig, currentConfig, dailyReplies, file, home, httpsPort, loadConfig, newToken } from "./config.ts";
import { Store, cut, threadJSON, messageJSON } from "./store.ts";
import { Turns, type Reply } from "./turn.ts";
import { makeAgent, modelLine, settingsProblem } from "./agents/index.ts";
import { AgentState } from "./agents/state.ts";
import { ToolServer } from "./agents/tool-server.ts";
import { Phones, type Caller } from "./phones.ts";
import { Connect } from "./connect.ts";
import { HttpError, body, idFrom, json } from "./http.ts";
import { saveMedia, saveAudio, serveUpload, Refused, sendBody } from "./media.ts";
import { mayPass, send as sendPush, replyPayload, wakePayload, type PushKind } from "./apns.ts";
import { Todos, TodoError, pingName, pingPayload, startPings, stillAhead } from "./todos.ts";
import { zoneFrom } from "./zone.ts";
import { Activities } from "./activities.ts";
import { daysLeft, ensureCert, trustLine, RENEW_DAYS } from "./tls.ts";
import { codeMark } from "./code.ts";
import { fromHere, mac, pasteable } from "./mac.ts";
import { lockLogs, log, logError } from "./log.ts";

lockLogs(file("logs"));
const config = loadConfig();
const wrong = settingsProblem(config);
if (wrong) { logError(fromHere(`${wrong} Fix it, then run ./halfwild server.`)); process.exit(1); }
const agent = makeAgent(agentSettings(config));
// Which model is on comes first, so nobody misses whether replies cost money.
log(modelLine(agent));
// ./halfwild's own key. Setup makes it; a config.json from before has none.
if (!config.macToken) changeConfig((c) => { c.macToken = newToken(); });
// A daily limit that can't be read is said now, before it's needed.
dailyReplies();
/** The code this server started with, for ./halfwild on this Mac. */
const code = codeMark();
const store = new Store(file("data.db"), config.name);
// Every message is in it, so it's readable by this account alone. So are the person's own line in
// persona.md and the older ones setup keeps beside it (.bak, .bak2), and the photos, files and memos in workspace/.
chmodSync(file("data.db"), 0o600);
for (const name of readdirSync(home)) {
  if (!/^persona\.md(\.bak\d*)?$/.test(name) || !existsSync(file(name))) continue;
  try { chmodSync(file(name), 0o600); } catch (err) {
    // One that sudo made is another account's, and only that account may change it.
    if (statSync(file(name)).uid === process.getuid?.()) throw err;
    if (name === "persona.md") logError(`persona.md belongs to another account, so the server can't make it private to yours. To fix that, run this and start the server again: sudo chown "$USER" ${pasteable(file(name))}`);
  }
}
mkdirSync(file("workspace"), { recursive: true });
chmodSync(file("workspace"), 0o700);
const todos = new Todos(store.db);
const phones = new Phones(store.db, currentConfig, mac.command);
const state = new AgentState(agent, config.name, mac);

/**
 * The features this server answers, sent in GET health so the app shows only those
 * (CONTRACT.md, Health). Add a name here when its routes land. Photos and to-dos are there only
 * when the agent can see one and use the other.
 */
const features = (): string[] => [
  "threads.manage", "search", "branch", ...(agent.can.tools ? ["todos"] : []), ...(agent.can.images ? ["images"] : []),
  "files", "memos", ...(config.apns ? ["liveActivity"] : []),
];

/** What the agent can open. Any other file reaches it by name. */
const reads = (): string[] => [...(agent.can.images ? ["images"] : []), ...(agent.can.pdfs ? ["pdf"] : []), "text"];

/** Turns' Live Activities, when Apple's key is set. */
const activities = config.apns
  ? new Activities(store.db, (token, payload, kind) => sendPush(config.apns!, home + "/", token, payload, kind), config.name,
    { sendHeld: (alert) => pushAll(alert).catch(logError) })
  : undefined;

// MARK: Push

/**
 * One push to every paired phone, when Apple's key is set. A phone Apple says is gone is forgotten.
 * True when no phone took it and trying again could help.
 */
async function pushAll(payload: object, kind?: PushKind): Promise<boolean> {
  if (!config.apns) return false;
  let taken = false, again = false;
  for (const token of store.devices()) {
    const result = await sendPush(config.apns, home + "/", token, payload, kind);
    if (result.status === 200) taken = true;
    else if (result.status === 410 || result.reason === "BadDeviceToken") store.removeDevice(token);
    else {
      logError("Push didn't go:", result.status, result.reason);
      again ||= mayPass(result.status);
    }
  }
  return again && !taken;
}

/**
 * A reply nobody saw land: the phone hung up mid-reply, or it was typed into a notification's
 * Reply. One quiet alert on every paired phone, carrying the reply's id.
 */
async function pushReply(reply: Reply) {
  if (reply.watched && !reply.fromNotification) return;
  // Nobody saw it land, so it's unread until the thread is opened.
  store.markUnseen(reply.threadId, reply.id);
  const alert = replyPayload(config.name, reply.threadId, reply.markdown, reply.id, store.badge());
  // The turn's island shows the answer; this alert waits until the app takes the island down.
  if (activities?.holdReply(reply.clientId, alert)) return;
  await pushAll(alert);
}

/** The agent changed the to-do list: one `reminders` wake, a second after the last change, so the phone catches up. */
let wakeTimer: NodeJS.Timeout | undefined;
function todosChanged() {
  clearTimeout(wakeTimer);
  wakeTimer = setTimeout(() => pushAll(wakePayload("reminders"), { type: "background" }).catch(logError), 1000);
}

const toolServer = new ToolServer();
const turns = new Turns(store, config, pushReply, {
  agent, todos, todosChanged, toolServer,
  limit: dailyReplies,
  // It may have stopped working, so health finds out.
  failed: () => void state.check(),
  hooks: activities && {
    started: (t) => activities.started(t),
    status: (t, text) => activities.status(t, text),
    finished: (t, end) => activities.finished(t, end),
  },
});

const connect = new Connect({
  name: config.name, mac, phones, turns, state,
  hasPush: (id) => store.hasDevice(id),
  letGo: (id) => {
    store.removeDevicesOf(id);
    activities?.removePhone(id);
    if (id === "old") changeConfig((c) => { delete c.token; });
  },
});

// MARK: HTTP

/** `limit` in an address: a whole number from 1 to `most`, or `usual` when it isn't a number. */
const limitFrom = (url: URL, usual: number, most: number) =>
  Math.min(Math.max(Math.trunc(Number(url.searchParams.get("limit"))) || usual, 1), most);

/** A send's body, checked: `text` is words when it's there, and there's something to answer. */
function checkSend(send: Record<string, any>) {
  if (send.text != null && typeof send.text !== "string") throw new HttpError(400, "text should be words.");
  const has = (list: unknown) => Array.isArray(list) && list.length > 0;
  if (!send.text?.trim() && !has(send.images) && !has(send.files) && !(send.memo && typeof send.memo === "object")) {
    throw new HttpError(400, "A message needs words, a photo, a file or a voice memo.");
  }
}

/** A PATCH threads/:id body, checked: a title with words in it, pinned and archived as true or false. */
function threadChange(id: string, patch: any): { title?: string; pinned?: boolean; archived?: boolean } {
  const change: { title?: string; pinned?: boolean; archived?: boolean } = {};
  if (patch.title !== undefined) {
    if (typeof patch.title !== "string" || !patch.title.trim()) throw new HttpError(400, "A thread needs a name.");
    change.title = cut(patch.title.trim(), 200);
  }
  for (const key of ["pinned", "archived"] as const) {
    if (patch[key] === undefined) continue;
    if (typeof patch[key] !== "boolean") throw new HttpError(400, `${key} is true or false.`);
    change[key] = patch[key];
  }
  if (change.archived && id === "messages") throw new HttpError(400, "The home thread can't be archived.");
  return change;
}

/** Who's calling. The header is exactly `Bearer <token>`. */
const callerOf = (req: IncomingMessage): Caller | undefined => phones.caller(req.headers.authorization?.match(/^Bearer (.+)$/)?.[1] ?? "");

async function route(req: IncomingMessage, res: ServerResponse) {
  // An address that can't be read names nothing here.
  if (!URL.canParse(req.url ?? "/", "https://local")) return json(res, 404, { error: "not found" });
  const url = new URL(req.url ?? "/", "https://local");
  const path = url.pathname.replace(/^\/app\/v1\//, "");
  const method = req.method ?? "GET";
  log(method, url.pathname);

  // A bad token gets a plain 404, so the routes stay invisible.
  if (!url.pathname.startsWith("/app/v1/")) return json(res, 404, { error: "not found" });
  // The one call a phone makes before it has a token: the code from the link lets it in.
  if (method === "POST" && path === "connect" && !req.headers.authorization) return connect.withCode(req, res);
  const caller = callerOf(req);
  if (!caller) return json(res, 404, { error: "not found" });
  if (await connect.route(req, res, method, path, caller)) return;
  /** The body, once it has all come. A phone removed while it was on its way is a stranger by then. */
  const read = async (limit?: number) => {
    const sent = await body(req, limit);
    if (!phones.known(caller.id)) throw new HttpError(404, "not found");
    return sent;
  };

  if (method === "GET" && path === "health") {
    return json(res, 200, { ok: true, name: config.name, model: agent.model, now: new Date().toISOString(),
      features: features(), agent: state.health(), reads: reads(), mac,
      ...(caller.id === "mac" ? { code } : {}) });
  }
  if (method === "GET" && path === "threads") {
    return json(res, 200, { threads: store.threads().map(threadJSON) });
  }
  if (method === "POST" && path === "threads") {
    const { title } = await read();
    return json(res, 200, threadJSON(store.createThread(typeof title === "string" && title.trim() ? cut(title.trim(), 200) : undefined)));
  }

  const one = path.match(/^threads\/([^/]+)(?:\/(read|unseen))?$/);
  if (one && (method === "PATCH" || method === "POST") && (method === "PATCH") === !one[2]) {
    const id = idFrom(one[1]);
    if (!store.thread(id)) return json(res, 410, { error: "That thread isn't on the server." });
    if (one[2] === "read") { store.markRead(id); return json(res, 200, { ok: true }); }
    if (one[2] === "unseen") {
      const { message } = await read();
      store.markUnseen(id, typeof message === "string" && message ? message : "unseen-" + randomUUID());
      return json(res, 200, { badge: store.badge() });
    }
    return json(res, 200, threadJSON(store.updateThread(id, threadChange(id, await read()))!));
  }
  if (method === "GET" && path === "search/messages") {
    const limit = limitFrom(url, 20, 50);
    const hits = store.search(url.searchParams.get("q") ?? "", limit).map((h) => ({
      threadId: h.thread_id, threadTitle: h.thread_title, messageId: h.message_id, role: h.role, at: h.at, snippet: h.snippet,
    }));
    return json(res, 200, { hits });
  }

  const branch = path.match(/^threads\/([^/]+)\/messages\/([^/]+)\/branch$/);
  if (branch && method === "POST") {
    await read();
    const message = store.message(idFrom(branch[2]));
    // Never a 404 here: the app would take it to mean this server has no branching.
    if (message?.thread_id !== idFrom(branch[1])) return json(res, 410, { error: "That message isn't on the server." });
    return json(res, 200, threadJSON(turns.branch(message)));
  }

  const m = path.match(/^threads\/([^/]+)\/(messages|stop)$/);
  const threadId = m && idFrom(m[1]);
  if (m && method === "GET" && m[2] === "messages") {
    const limit = limitFrom(url, 50, 200);
    const page = store.messages(threadId!, limit, url.searchParams.get("before"));
    return json(res, 200, { messages: page.rows.map(messageJSON), before: page.before });
  }
  if (m && method === "POST" && m[2] === "messages") {
    const send = await read(sendBody);
    if (!store.thread(threadId!)) return json(res, 410, { error: "That thread isn't on the server." });
    checkSend(send);
    if (typeof send.clientId !== "string" || !send.clientId) send.clientId = randomUUID();
    // Photos and files are checked and saved before the stream opens, so a refusal reaches the app as words.
    const media = saveMedia(send);
    // The phone hangs up when you leave the app mid-reply; the reply still finishes, then comes as a push.
    const stream = connect.open(caller.id, res);
    try { await turns.send(threadId!, send, { ...stream, phone: caller.id }, media); }
    finally { stream.close(); }
    return;
  }
  if (m && method === "POST" && m[2] === "stop") {
    const { clientId } = await read();
    return json(res, 200, { stopped: typeof clientId === "string" && turns.stop(clientId) });
  }
  if (path === "reminders" || path.startsWith("reminders/")) return reminders(read, res, method, path);
  if (activities && method === "POST" && (path === "activities" || path.startsWith("activities/"))) {
    const hex = (t: unknown): t is string => typeof t === "string" && /^[0-9a-f]{32,400}$/i.test(t);
    if (path === "activities") {
      const { token, clientId } = await read();
      if (!hex(token) || typeof clientId !== "string" || !clientId) return json(res, 400, { error: "An island needs its token and the turn's clientId." });
      activities.register(clientId, token, caller.id);
      return json(res, 200, { ok: true });
    }
    if (path === "activities/start-token") {
      const { token } = await read();
      if (!hex(token)) return json(res, 400, { error: "bad token" });
      activities.addStartToken(token, caller.id);
      return json(res, 200, { ok: true });
    }
    const ended = path.match(/^activities\/([^/]+)\/end$/);
    if (ended) {
      const alert = activities.end(idFrom(ended[1]));
      if (alert) pushAll(alert).catch(logError);
      return json(res, 200, { ok: true });
    }
  }
  if (method === "POST" && path === "uploads/audio") {
    const ref = await saveAudio(req, url);
    if (!phones.known(caller.id)) throw new HttpError(404, "not found");
    return json(res, 200, { ref });
  }
  const upload = path.match(/^uploads\/([^/]+)$/);
  if (upload && method === "GET" && serveUpload(upload[1], res)) return;
  if (method === "POST" && path === "devices") {
    const { apnsToken, timeZone } = await read();
    if (typeof apnsToken !== "string" || !/^[0-9a-f]{32,200}$/i.test(apnsToken)) return json(res, 400, { error: "bad token" });
    store.addDevice(apnsToken, caller.id);
    // An older app doesn't say where it is.
    const zone = zoneFrom(timeZone);
    if (zone.given) todos.mornings(zone);
    return json(res, 200, { ok: true });
  }

  return json(res, 404, { error: "not found" });
}

/** The to-do calls (CONTRACT.md, To-dos). Each answers `{reminder}` as it's stored now. */
async function reminders(read: () => Promise<Record<string, any>>, res: ServerResponse, method: string, path: string) {
  const answer = (row: Record<string, any> | undefined) => json(res, 200, row ? { reminder: todos.json(row) } : { ok: true });
  if (method === "GET" && path === "reminders") {
    return json(res, 200, { reminders: todos.list().map((r) => todos.json(r)) });
  }
  if (method === "POST" && path === "reminders") {
    const b = await read();
    if (typeof b.clientId !== "string" || !b.clientId || typeof b.title !== "string") throw new HttpError(400, "A to-do needs a clientId and words.");
    if (b.placeId || b.desk === true) throw new HttpError(400, "This server keeps to-dos by time only, not by place or desk.");
    return answer(todos.create({ clientId: b.clientId, title: b.title, due: typeof b.due === "string" ? b.due : null, zone: zoneFrom(b.timeZone),
      notes: typeof b.notes === "string" ? b.notes : undefined, origin: { kind: "typed", label: "You added it" } }));
  }
  if (method === "POST" && path === "reminders/update") {
    const { card, op, timeZone } = await read();
    const result = todos.update(card, typeof op === "string" ? op : "state", zoneFrom(timeZone));
    return json(res, 200, { state: result.state, ...(result.reminder ? { reminder: todos.json(result.reminder) } : {}) });
  }
  const m = path.match(/^reminders\/([^/]+)(?:\/(done|later|reopen|letgo|remove|stop))?$/);
  if (!m || (method === "PATCH") !== !m[2] || (method !== "PATCH" && method !== "POST")) return json(res, 404, { error: "not found" });
  const id = idFrom(m[1]);
  const b = await read();
  const zone = zoneFrom(b.timeZone);
  switch (m[2]) {
    case undefined: return answer(todos.patch(id, b, zone));
    case "done": return answer(todos.done(id));
    case "later": return answer(todos.later(id, stillAhead(b.moment, new Date(), zone), zone));
    case "reopen": return answer(todos.reopen(id, b.moment, zone));
    case "letgo": return answer(todos.letgo(id));
    case "remove": todos.remove(id); return answer(undefined);
    // The agent doesn't do to-dos itself here, so there's nothing to stop; the to-do stays.
    case "stop": return answer(todos.get(id));
  }
}

/** Settles once everything is listening. A call that comes a moment sooner waits for it. */
let open = () => {};
const opened = new Promise<void>((resolve) => { open = resolve; });
const handler = (req: IncomingMessage, res: ServerResponse) => {
  opened.then(() => route(req, res)).catch((err) => {
    if (err instanceof HttpError || err instanceof Refused || err instanceof TodoError) {
      if (res.headersSent) return;
      if (err.status === 413) res.setHeader("connection", "close"); // the rest of it isn't read
      json(res, err.status, { error: err.message, ...(err instanceof HttpError ? err.extra : {}) });
      return;
    }
    logError(err);
    if (!res.headersSent) json(res, 500, { error: "The server hit an error. Its log says what." });
  });
};
process.on("unhandledRejection", (err) => logError("Unhandled:", err));
process.on("uncaughtException", (err) => { logError("The server hit an error and stopped:", err); process.exit(1); });
for (const signal of ["SIGINT", "SIGTERM"] as const) process.on(signal, () => { agent.close?.(); process.exit(0); });

// Two ports, both on this computer only, both always on:
//   port       plain HTTP, for your tunnel (the tunnel does HTTPS) and for ./halfwild
//   port + 1   HTTPS with the local certificate, for the simulator
// So moving to a tunnel never cuts the simulator off.
const PORT = config.port, HTTPS = httpsPort(config);

/** The local certificate: made when it's missing, has run out or nearly. False when it can't be. */
function certificate(): boolean {
  const left = daysLeft(file("tls/server.crt"));
  if (left !== null && left >= RENEW_DAYS && existsSync(file("tls/server.key"))) return true;
  try {
    const made = ensureCert(file("tls"));
    if (left !== null) log(`The local certificate had run out or nearly, so the server made a new one, good for ${made.serverDays} days.`);
    if (left !== null && made.madeAuthority) log(`Trust it on the booted simulator once:\n  ${trustLine(file("tls"))}`);
    return true;
  } catch (err) {
    logError("The local certificate couldn't be made, so the simulator can't connect. Everything else works.", err);
    return false;
  }
}

const ready = async (simulator: boolean) => {
  // Last, because it takes any free port, and that could have been one of these two.
  await toolServer.listen();
  open();
  // A to-do's time came: its AGENT_REMINDER alert, with Done, Later and Reply. Only now that the
  // port is ours: a second copy would take pings from the one that's running, and then stop.
  startPings(todos, (row) => pushAll(pingPayload(config.name, todos.json(row)), { type: "alert", collapse: pingName(row) }));
  log(`${config.name} is listening on port ${PORT} for your phone${simulator ? `, and on https://localhost:${HTTPS} for the simulator` : ""}.`);
  void state.check();
};
const server = createHttpServer(handler).listen(PORT, "127.0.0.1", () => {
  if (!certificate()) return void ready(false);
  const local = createServer({ key: readFileSync(file("tls/server.key")), cert: readFileSync(file("tls/server.crt")) }, handler);
  local.once("error", (err: NodeJS.ErrnoException) => {
    logError(`The simulator can't connect: port ${HTTPS} ${err.code === "EADDRINUSE" ? "is taken by another program" : `didn't open (${err.message})`}.`);
    void ready(false);
  });
  local.listen(HTTPS, "127.0.0.1", () => void ready(true));
});
/** Whether what has the port is this server too, by the 404 it gives a stranger. No key goes to a program nobody knows. */
const isHalfwild = () => fetch(`http://127.0.0.1:${PORT}/app/v1/health`, { signal: AbortSignal.timeout(2000) })
  .then(async (res) => res.status === 404 && (await res.text()) === '{"error":"not found"}').catch(() => false);
// The port is taken: one plain line instead of Node's stack trace.
server.on("error", (err: NodeJS.ErrnoException) => {
  if (err.code !== "EADDRINUSE") throw err;
  void isHalfwild().then((ours) => {
    logError(fromHere(ours
      ? `Another copy of the server is already running on port ${PORT}. Stop it with Control-C in its window, or run ./halfwild server --stop if it runs in the background.`
      : `Another program is already running on port ${PORT}, so the server can't use it. Run ./halfwild, which moves the server to a free one, or quit that program.`));
    process.exit(1);
  });
});
