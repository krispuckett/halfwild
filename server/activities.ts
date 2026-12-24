// Live Activities for turns: the island of a turn kept up to date by push after the person
// leaves the app. CONTRACT.md sections: Live Activities for turns, and Live Activities under Pushes.
// Needs Apple's key (config.json "apns"); without it the routes answer 404 and health leaves
// `liveActivity` out.
//
// How a turn's island goes:
//   - The app starts the island itself and sends its update token (POST activities). A share's
//     island is started here instead, by a push to the start token (POST activities/start-token).
//   - While nobody watches the stream (the person left the app), each new status line is pushed,
//     at most one every 2 seconds.
//   - When the reply lands with nobody watching, one update carries it with an alert, and the
//     island stays up until the app takes it down (POST activities/:clientId/end). The reply's
//     own alert waits until then, so the person isn't told twice. When the app never says so
//     (the island was swiped away), the alert goes after DONE_STAYS and the island is let go.
//   - A token that comes after its turn ended gets the ending at once.

import type { DatabaseSync } from "node:sqlite";
import { cut } from "./store.ts";
import { brief, noticeWords, type PushKind } from "./apns.ts";
import { logError } from "./log.ts";

/** Sends one push to one token; Apple's status back. */
export type Pusher = (token: string, payload: object, kind: PushKind) => Promise<{ status: number; reason?: string }>;

/** What the island needs to know about a turn (turn.ts hands it over). `phone` is the one that sent it. */
export type TurnInfo = { clientId: string; phone?: string; threadId: string; question: string; status: string; unwatched: boolean };
export type TurnEnd = { reply?: string; failed?: string; stopped?: boolean };

/** Seconds since 2001-01-01, how ActivityKit reads a Date inside attributes and content-state. */
export const appleDate = (date: Date) => Math.round(date.getTime() / 1000 - 978_307_200);

const unix = (date = new Date()) => Math.floor(date.getTime() / 1000);

// The most of each that's sent: characters, then bytes. ActivityKit drops a push over 4 KB, and the
// reply is in its push twice, for the island and for the alert.
const REPLY_LIMIT = [500, 1400] as const;
const STATUS_LIMIT = [200, 400] as const;
const QUESTION_LIMIT = [200, 1000] as const;
/** A status line holds the island this long before it reads as stale. */
const STALE_AFTER = 15 * 60;
/** A finished turn's island stays this long when the app doesn't take it down. */
const DONE_STAYS = 10 * 60;
const EVERY = 2000;

type Island = { token: string; phone: string; lastPush: number; trailing?: NodeJS.Timeout; latest?: string; finished?: object; letGo?: NodeJS.Timeout };

export class Activities {
  private islands = new Map<string, Island>(); // clientId -> its island's update token
  private ended = new Map<string, { payload: object; at: number }>(); // a turn that ended before its token came
  private held = new Map<string, object>(); // clientId -> the reply alert waiting for its island to come down
  private db: DatabaseSync;
  private push: Pusher;
  private name: string;
  private sendHeld: (alert: object) => void;
  private letGoAfter: number;

  /**
   * `sendHeld` sends a reply alert that waited for an island the app never took down, once
   * `letGoAfter` milliseconds have passed (DONE_STAYS unless a test says otherwise).
   */
  constructor(db: DatabaseSync, push: Pusher, name: string, options: { sendHeld?: (alert: object) => void; letGoAfter?: number } = {}) {
    this.db = db;
    this.push = push;
    this.name = name;
    this.sendHeld = options.sendHeld ?? (() => {});
    this.letGoAfter = options.letGoAfter ?? DONE_STAYS * 1000;
    db.exec(`create table if not exists activity_start_tokens (token text primary key, added_at text, phone_id text not null default 'old')`);
    // A data.db from before each phone had its own token: these belong to the phones paired before.
    if (!(db.prepare(`pragma table_info(activity_start_tokens)`).all() as { name: string }[]).some((c) => c.name === "phone_id")) {
      db.exec(`alter table activity_start_tokens add column phone_id text not null default 'old'`);
    }
  }

  // MARK: Tokens from the app

  /** A turn's island token, from the phone it's on. A turn that already ended gets its ending at once. */
  register(clientId: string, token: string, phone = "old") {
    const island: Island = { token, phone, lastPush: 0 };
    const done = this.ended.get(clientId);
    this.ended.delete(clientId);
    this.islands.set(clientId, island);
    if (!done || Date.now() - done.at >= DONE_STAYS * 1000) return;
    this.send(clientId, island, done.payload, 10);
    // A stopped turn's island just goes; an answered one stays up until the app takes it down.
    if ((done.payload as any).aps?.event === "end") this.islands.delete(clientId);
    else this.done(clientId, island, done.payload);
  }

  addStartToken(token: string, phone = "old") {
    this.db.prepare(`insert into activity_start_tokens (token, added_at, phone_id) values (?, ?, ?)
      on conflict (token) do update set phone_id = excluded.phone_id`).run(token, new Date().toISOString(), phone);
  }

  /** Lets go of a phone: nothing more is pushed to its islands, and no share starts one there. */
  removePhone(phone: string) {
    this.db.prepare(`delete from activity_start_tokens where phone_id = ?`).run(phone);
    for (const [clientId, island] of this.islands) {
      if (island.phone !== phone) continue;
      clearTimeout(island.trailing);
      clearTimeout(island.letGo);
      this.islands.delete(clientId);
      // A reply alert waiting for this island still goes to the phones that are left.
      const alert = this.held.get(clientId);
      this.held.delete(clientId);
      if (alert) this.sendHeld(alert);
    }
  }

  startTokens(phone = "old"): string[] {
    return (this.db.prepare(`select token from activity_start_tokens where phone_id = ?`).all(phone) as { token: string }[]).map((r) => r.token);
  }

  /** The app took the island down: no more updates, and the reply alert it held back, if any, to send now. */
  end(clientId: string): object | undefined {
    const island = this.islands.get(clientId);
    clearTimeout(island?.trailing);
    clearTimeout(island?.letGo);
    this.islands.delete(clientId);
    const alert = this.held.get(clientId);
    this.held.delete(clientId);
    return alert;
  }

  /** True when the turn's island will carry the answer, so its reply alert waits (see `end`). */
  holdReply(clientId: string, alert: object): boolean {
    const island = this.islands.get(clientId);
    if (!island?.finished) return false;
    this.held.set(clientId, alert);
    return true;
  }

  // MARK: A turn as it goes (turn.ts hooks)

  /**
   * A share's turn starts its own island, by push to the phone it was shared from. An island has one
   * update token, so one on every phone would leave all but the last stuck on its first line.
   */
  started(turn: TurnInfo) {
    if (!turn.clientId.startsWith("share-")) return;
    const now = new Date();
    const payload = {
      aps: {
        timestamp: unix(now),
        event: "start",
        "content-state": { status: cut(turn.status, ...STATUS_LIMIT), failed: false },
        "stale-date": unix(now) + STALE_AFTER,
        "attributes-type": "AgentTurnAttributes",
        attributes: { question: cut(turn.question, ...QUESTION_LIMIT), threadID: turn.threadId, startedAt: appleDate(now), clientID: turn.clientId },
        alert: { title: this.name, body: "Working on what you shared" },
      },
    };
    for (const token of this.startTokens(turn.phone)) {
      this.push(token, payload, { type: "liveactivity", priority: 10 }).then((r) => {
        if (r.status === 410 || r.reason === "BadDeviceToken") this.db.prepare(`delete from activity_start_tokens where token = ?`).run(token);
        else if (r.status !== 200) logError("The share's island didn't start:", r.status, r.reason);
      }).catch(logError);
    }
  }

  /** A new status line, pushed while nobody watches: one every 2 seconds at most, the latest kept for last. */
  status(turn: TurnInfo, text: string) {
    const island = this.islands.get(turn.clientId);
    if (!island || island.finished || !turn.unwatched) return;
    island.latest = text;
    const wait = island.lastPush + EVERY - Date.now();
    if (wait > 0) {
      island.trailing ??= setTimeout(() => {
        island.trailing = undefined;
        if (!island.finished && island.latest && this.islands.get(turn.clientId) === island) this.sendStatus(turn.clientId, island, island.latest);
      }, wait);
      return;
    }
    this.sendStatus(turn.clientId, island, text);
  }

  private sendStatus(clientId: string, island: Island, text: string) {
    this.send(clientId, island, {
      aps: {
        timestamp: unix(), event: "update",
        "content-state": { status: cut(text, ...STATUS_LIMIT), failed: false },
        "stale-date": unix() + STALE_AFTER,
      },
    }, 5);
  }

  /**
   * The turn ended. Nobody watching: the island shows the answer with an alert and stays up.
   * Stopped: the island goes. Watched: the app finishes the island itself.
   */
  finished(turn: TurnInfo, end: TurnEnd) {
    const island = this.islands.get(turn.clientId);
    if (island) clearTimeout(island.trailing);
    // Watched to the end: the app finishes its island itself, so there's nothing left to push.
    if (!turn.unwatched) { this.islands.delete(turn.clientId); return; }
    const payload = end.stopped
      ? { aps: { timestamp: unix(), event: "end", "content-state": { status: "Stopped", failed: false }, "dismissal-date": unix() } }
      : this.donePayload(turn, end);
    if (!island) {
      // An island whose token hasn't come yet: it gets this when it does.
      for (const [id, e] of this.ended) if (Date.now() - e.at > DONE_STAYS * 1000) this.ended.delete(id);
      this.ended.set(turn.clientId, { payload, at: Date.now() });
      return;
    }
    this.send(turn.clientId, island, payload, 10);
    if (end.stopped) this.islands.delete(turn.clientId);
    else this.done(turn.clientId, island, payload);
  }

  /**
   * The island shows the answer and waits for the app to take it down. If the app never does,
   * after DONE_STAYS the held reply alert goes and the island is let go.
   */
  private done(clientId: string, island: Island, payload: object) {
    island.finished = payload;
    clearTimeout(island.letGo);
    island.letGo = setTimeout(() => {
      if (this.islands.get(clientId) === island) this.islands.delete(clientId);
      const alert = this.held.get(clientId);
      this.held.delete(clientId);
      if (alert) this.sendHeld(alert);
    }, this.letGoAfter);
    island.letGo.unref?.();
  }

  /** The answer in the island, as the app writes it when it finishes a turn itself. */
  donePayload(turn: TurnInfo, end: TurnEnd): object {
    const failed = end.failed !== undefined;
    const reply = brief(noticeWords(failed ? end.failed! : end.reply ?? ""), ...REPLY_LIMIT);
    return {
      aps: {
        timestamp: unix(), event: "update",
        "content-state": { status: cut(turn.status, ...STATUS_LIMIT), failed, reply, finishedAt: appleDate(new Date()) },
        "stale-date": unix() + DONE_STAYS,
        alert: { title: failed ? `${this.name} couldn't finish` : this.name, body: reply || "Done.", sound: "default" },
      },
    };
  }

  private send(clientId: string, island: Island, payload: object, priority: 5 | 10) {
    island.lastPush = Date.now();
    this.push(island.token, payload, { type: "liveactivity", priority }).then((r) => {
      if (r.status === 410 || r.reason === "BadDeviceToken") this.islands.delete(clientId);
      else if (r.status !== 200) logError("The island's update didn't go:", r.status, r.reason);
    }).catch(logError);
  }
}
