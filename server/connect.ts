// The first minute: a phone opens the pairing link, gets a token of its own, and the agent says
// hello. Also what ./halfwild on this Mac asks about phones: a new code, how the phone is getting
// on, the test reply, the list, and letting one go.
// CONTRACT.md section: Connect.
//
// The Mac's own calls need two things: the Mac's key, and to be made on this Mac (http.ts madeHere).
// Anything else gets the same 404 as a route that isn't there.

import type { IncomingMessage, ServerResponse } from "node:http";
import { body, HttpError, idFrom, json, madeHere, openStream, type Stream } from "./http.ts";
import { phoneInfo, CODE_LASTS, type Caller, type Phones } from "./phones.ts";
import type { Turns } from "./turn.ts";
import type { AgentState } from "./agents/state.ts";
import { fakeConnect } from "./agents/fake.ts";
import type { Mac } from "./mac.ts";
import { log } from "./log.ts";

/** Anyone can reach POST connect, so it reads no more than this. */
const LIMIT = 4 * 1024;

type Stage = "idle" | "waiting" | "trusted" | "waking" | "left" | "answering" | "ready" | "problem";
type Attempt = { stage: Stage; expiresAt?: Date; phone?: Caller; problem?: object };

export class Connect {
  private name: string;
  private mac: Mac;
  private phones: Phones;
  private turns: Turns;
  private state: AgentState;
  /** A phone was let go: its push tokens go too, and for "old", config.json's `token`. */
  private letGo: (phoneId: string) => void;
  private hasPush: (phoneId: string) => boolean;
  private streams = new Map<string, Set<Stream>>(); // phone id -> what it has open
  private attempt: Attempt = { stage: "idle" };

  constructor(o: { name: string; mac: Mac; phones: Phones; turns: Turns; state: AgentState;
                   letGo: (phoneId: string) => void; hasPush: (phoneId: string) => boolean }) {
    this.name = o.name;
    this.mac = o.mac;
    this.phones = o.phones;
    this.turns = o.turns;
    this.state = o.state;
    this.letGo = o.letGo;
    this.hasPush = o.hasPush;
  }

  /** Opens a stream that closes by itself when this phone is removed. One that's gone already gets none. */
  open(phoneId: string, res: ServerResponse): Stream {
    if (!this.phones.known(phoneId)) throw new HttpError(404, "not found");
    const stream = openStream(res);
    const mine = this.streams.get(phoneId) ?? new Set();
    this.streams.set(phoneId, mine.add(stream));
    res.on("close", () => { mine.delete(stream); if (!mine.size && this.streams.get(phoneId) === mine) this.streams.delete(phoneId); });
    return stream;
  }

  private remove(phoneId: string) {
    this.phones.remove(phoneId);
    this.letGo(phoneId);
    for (const stream of this.streams.get(phoneId) ?? []) stream.close();
    this.streams.delete(phoneId);
  }

  // MARK: The phone's calls

  /** POST connect with no token: the code from the link is what lets it in. */
  async withCode(req: IncomingMessage, res: ServerResponse) {
    const { code, clientId, phone, timeZone } = await body(req, LIMIT);
    if (code === undefined) throw new HttpError(404, "not found");
    const traded = this.phones.trade(code, clientId, phoneInfo(phone));
    log(traded.again ? `${traded.phone.name} (${traded.phone.id}) asked again with its code.` : `${traded.phone.name} (${traded.phone.id}) paired.`);
    // The code is used now, so the Mac isn't waiting for it any more.
    if (!traded.again) this.attempt = { stage: "trusted", phone: traded.phone };
    if (!traded.again && this.practice("drop")) { res.destroy(); return; }
    await this.run(res, traded.phone, timeZone, traded.token);
  }

  /** POST connect with a token: a phone trying again, or one that opened an older link. */
  async withToken(req: IncomingMessage, res: ServerResponse, caller: Caller) {
    const { phone, timeZone } = await body(req, LIMIT);
    this.phones.describe(caller.id, phoneInfo(phone));
    await this.run(res, caller, timeZone);
  }

  private async run(res: ServerResponse, phone: Caller, timeZone?: string, token?: string) {
    const stream = this.open(phone.id, res);
    const attempt: Attempt = { stage: "trusted", phone };
    // While a code waits, a phone that's paired already isn't the one the Mac is waiting for. The
    // Mac itself calls after practice, for the new agent's hello, and is never a phone.
    if (!this.waiting() && phone.id !== "mac") this.attempt = attempt;
    const problem = (data: object) => {
      attempt.stage = "problem";
      attempt.problem = data;
      stream.emit("error", data);
    };
    try {
      stream.emit("hello", { name: this.name, mac: this.mac, phone: phone.id, ...(token ? { token } : {}) });
      stream.emit("agent", this.state.block("checking"));
      attempt.stage = "waking";
      const wrong = await this.state.check();
      if (wrong) return problem({ stage: "agent", ...wrong });
      stream.emit("agent", this.state.block("ready"));
      // It hung up or was removed while the agent woke: its next call starts the hello.
      if (!stream.connected()) { attempt.stage = "left"; return; }

      const said = await this.turns.hello({
        connected: stream.connected,
        emit: (event, data: any) => {
          if (event === "delta") attempt.stage = "answering";
          if (event === "status" || event === "delta") stream.emit(event, data);
          if (event === "done") { attempt.stage = "ready"; stream.emit("done", { id: data.id, first: true, durationMs: data.durationMs }); }
          if (event === "error") problem({ stage: "hello", ...data });
        },
      }, timeZone);
      if (!said) { attempt.stage = "ready"; stream.emit("done", { first: false }); }
    } finally { stream.close(); }
  }

  /** What the practice agent was asked to do wrong (agents/fake.ts); nothing with any other agent. */
  private practice(what: string): boolean {
    return this.turns.agent.id === "fake" && what in fakeConnect();
  }

  // MARK: Routes

  /** Answers the call if it's one of these. False: the route belongs to someone else. */
  async route(req: IncomingMessage, res: ServerResponse, method: string, path: string, caller: Caller): Promise<boolean> {
    if (method === "POST" && path === "connect") { await this.withToken(req, res, caller); return true; }
    if (method === "DELETE" && path === "connect") {
      // Other phones may hold the older shared token, and the Mac's key isn't a phone.
      if (caller.id !== "old" && caller.id !== "mac") { this.remove(caller.id); log(`${caller.name} (${caller.id}) unpaired.`); }
      json(res, 200, { ok: true });
      return true;
    }

    if (!/^(connect|phones)(\/|$)/.test(path)) return false;
    if (caller.id !== "mac" || !madeHere(req)) return false;

    if (method === "POST" && path === "connect/code") {
      const { code, expiresAt } = this.phones.newCode(this.practice("expired") ? -1 : CODE_LASTS);
      this.attempt = { stage: "waiting", expiresAt };
      json(res, 200, { code, expiresAt: expiresAt.toISOString() });
      return true;
    }
    if (method === "GET" && path === "connect") { json(res, 200, this.progress()); return true; }
    if (method === "POST" && path === "connect/proof") { await this.proof(res, caller); return true; }
    if (method === "GET" && path === "phones") { json(res, 200, { phones: this.phones.list(this.hasPush) }); return true; }
    const one = path.match(/^phones\/([^/]+)$/);
    if (one && method === "DELETE") {
      const id = idFrom(one[1]);
      if (!this.phones.list(this.hasPush).some((p: any) => p.id === id)) throw new HttpError(410, "That phone isn't on the list any more.");
      this.remove(id);
      json(res, 200, { ok: true });
      return true;
    }
    return false;
  }

  /** Whether a code is ready and no phone has used it. */
  private waiting(): boolean {
    return this.attempt.stage === "waiting" && this.attempt.expiresAt!.getTime() > Date.now();
  }

  /** How the newest attempt is getting on. A code that ran out unused leaves nothing to wait for. */
  private progress(): object {
    const { stage, expiresAt, phone, problem } = this.attempt;
    if (stage === "waiting") return this.waiting() ? { stage, expiresAt: expiresAt!.toISOString() } : { stage: "idle" };
    return { stage, ...(phone ? { phone: { id: phone.id, name: phone.name } } : {}), ...(problem ? { problem } : {}) };
  }

  private async proof(res: ServerResponse, caller: Caller) {
    const stream = this.open(caller.id, res);
    try {
      await this.turns.proof({
        connected: stream.connected,
        emit: (event, data: any) => {
          if (event === "status" || event === "delta") stream.emit(event, data);
          if (event === "done") stream.emit("done", { durationMs: data.durationMs });
          if (event === "error") stream.emit("error", { stage: "hello", ...data });
        },
      });
    } finally { stream.close(); }
  }
}
