// The phones this server knows: one time codes, a token for each phone, and letting one go.
// CONTRACT.md section: Connect (codes, refusals, How the starter keeps it).
//
// Codes and tokens are stored only as SHA-256 hashes, so a copy of data.db pairs nothing. Two keys
// live in config.json: `macToken`, for ./halfwild on this Mac, and on an older setup `token`, the
// one every phone used to share. Those two are the ids "mac" and "old" here.

import type { DatabaseSync } from "node:sqlite";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { HttpError } from "./http.ts";
import { cut } from "./store.ts";

type Row = Record<string, any>;

export const CODE_LASTS = 10 * 60_000;
/** Who's calling: a phone's id, "old" for the older shared token, or "mac". */
export type Caller = { id: string; name: string };
export type PhoneInfo = { name?: string; model?: string; system?: string };

const hash = (secret: string) => createHash("sha256").update(secret).digest("hex");
const same = (a: string, b: string) => timingSafeEqual(Buffer.from(hash(a)), Buffer.from(hash(b)));

/** What the phone says about itself, each kept to one short line. */
export function phoneInfo(given: unknown): PhoneInfo {
  const out: PhoneInfo = {};
  if (!given || typeof given !== "object") return out;
  for (const key of ["name", "model", "system"] as const) {
    const value = (given as Row)[key];
    if (typeof value === "string") out[key] = cut(value.replace(/[\u0000-\u001f\u007f]+/g, " ").trim(), 80) || undefined;
  }
  return out;
}

export class Phones {
  private db: DatabaseSync;
  private keys: () => { macToken?: string; token?: string };
  private pairCommand: string;

  /** `keys` answers config.json's two tokens as they are now. `pairCommand` is the full path to ./halfwild. */
  constructor(db: DatabaseSync, keys: () => { macToken?: string; token?: string }, pairCommand = "./halfwild") {
    this.db = db;
    this.keys = keys;
    this.pairCommand = pairCommand;
    db.exec(`
      create table if not exists phones (id text primary key, token_hash text unique not null, name text not null,
        model text, system text, paired_at text not null, last_seen_at text not null);
      create table if not exists pair_codes (code_hash text primary key, expires_at integer not null,
        client_id text, phone_id text);
    `);
  }

  /** Who a token belongs to, or nothing. */
  caller(token: string, now = new Date()): Caller | undefined {
    if (!token) return undefined;
    const { macToken, token: old } = this.keys();
    if (macToken && same(token, macToken)) return { id: "mac", name: "This Mac" };
    if (old && same(token, old)) return { id: "old", name: "Phones paired before" };
    const row = this.db.prepare(`select id, name, last_seen_at from phones where token_hash = ?`).get(hash(token)) as Row | undefined;
    if (!row) return undefined;
    // Once a minute is plenty for "last seen".
    if (now.getTime() - Date.parse(row.last_seen_at) > 60_000) this.db.prepare(`update phones set last_seen_at = ? where id = ?`).run(now.toISOString(), row.id);
    return { id: row.id, name: row.name };
  }

  /** Whether they're still let in. A phone can be removed while one of its calls is on its way. */
  known(id: string): boolean {
    const { macToken, token } = this.keys();
    return id === "mac" ? Boolean(macToken) : id === "old" ? Boolean(token) : this.phone(id) !== undefined;
  }

  // MARK: Codes

  /** A new one time code. One no phone has used yet stops working. */
  newCode(lasts = CODE_LASTS, now = Date.now()): { code: string; expiresAt: Date } {
    this.db.prepare(`delete from pair_codes where expires_at < ?`).run(now - 24 * 60 * 60_000);
    this.db.prepare(`update pair_codes set expires_at = min(expires_at, ?) where client_id is null`).run(now - 1);
    const code = randomBytes(16).toString("hex");
    this.db.prepare(`insert into pair_codes (code_hash, expires_at) values (?, ?)`).run(hash(code), now + lasts);
    return { code, expiresAt: new Date(now + lasts) };
  }

  /**
   * Trades a code for a phone's own token. The same code and clientId again, while the code lasts,
   * is the same phone asking twice: it gets a new token and the one before stops working.
   */
  trade(code: unknown, clientId: unknown, info: PhoneInfo, now = Date.now()): { phone: Caller; token: string; again: boolean } {
    if (typeof clientId !== "string" || !clientId.trim() || clientId.length > 200) throw new HttpError(400, "Connecting with a code needs a clientId.");
    const row = typeof code === "string" ? (this.db.prepare(`select * from pair_codes where code_hash = ?`).get(hash(code)) as Row | undefined) : undefined;
    if (!row) throw new HttpError(404, "not found");
    const fresh = `On your Mac, run ${this.pairCommand} pair for a new one.`;
    if (row.client_id !== null && row.client_id !== clientId) throw new HttpError(410, `Another phone already used this code. ${fresh}`, { reason: "used" });
    if (now > row.expires_at) throw new HttpError(410, `This code has run out. ${fresh}`, { reason: "expired" });

    const token = randomBytes(32).toString("hex");
    const at = new Date(now).toISOString();
    if (row.client_id !== null) {
      this.db.prepare(`update phones set token_hash = ?, last_seen_at = ? where id = ?`).run(hash(token), at, row.phone_id);
      this.describe(row.phone_id, info);
      return { phone: this.phone(row.phone_id)!, token, again: true };
    }
    const id = "p_" + randomBytes(4).toString("hex");
    // Claimed in one step, so two phones can't both have it.
    const claimed = this.db.prepare(`update pair_codes set client_id = ?, phone_id = ? where code_hash = ? and client_id is null`).run(clientId, id, row.code_hash);
    if (Number(claimed.changes) !== 1) throw new HttpError(410, `Another phone already used this code. ${fresh}`, { reason: "used" });
    this.db.prepare(`insert into phones values (?, ?, ?, ?, ?, ?, ?)`)
      .run(id, hash(token), info.name ?? "iPhone", info.model ?? null, info.system ?? null, at, at);
    return { phone: this.phone(id)!, token, again: false };
  }

  // MARK: The list

  private phone(id: string): Caller | undefined {
    return this.db.prepare(`select id, name from phones where id = ?`).get(id) as Caller | undefined;
  }

  /** A phone that connects again may have a new name or a newer iOS. */
  describe(id: string, info: PhoneInfo) {
    this.db.prepare(`update phones set name = coalesce(?, name), model = coalesce(?, model), system = coalesce(?, system) where id = ?`)
      .run(info.name ?? null, info.model ?? null, info.system ?? null, id);
  }

  /** Every phone, newest first. `push` says whether one of its push tokens is here. */
  list(push: (id: string) => boolean): object[] {
    const rows = this.db.prepare(`select * from phones order by paired_at desc`).all() as Row[];
    return [
      ...rows.map((r) => ({
        id: r.id, name: r.name, ...(r.model ? { model: r.model } : {}), ...(r.system ? { system: r.system } : {}),
        pairedAt: r.paired_at, lastSeenAt: r.last_seen_at, push: push(r.id),
      })),
      ...(this.keys().token ? [{ id: "old", name: "Phones paired before", push: push("old") }] : []),
    ];
  }

  /** Forgets a phone's token, and the code it came with, so that code can't bring it back. */
  remove(id: string): boolean {
    this.db.prepare(`update pair_codes set expires_at = 0 where phone_id = ?`).run(id);
    return Number(this.db.prepare(`delete from phones where id = ?`).run(id).changes) > 0;
  }
}
