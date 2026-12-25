// Push notifications through Apple (APNs), with your own key: alerts, silent wakes and Live
// Activity updates. Optional: without an "apns" section in config.json, nothing is sent and
// everything else works.
// CONTRACT.md section: Pushes (the three kinds, their headers and topics).
//
// What you need (SETUP.md, Notifications): a key from developer.apple.com (Keys, Apple Push
// Notifications service). ./halfwild setup --apns ~/Downloads/AuthKey_ABC123DEFG.p8 copies it next
// to this file and writes this into config.json, so nobody edits it by hand:
//
//   "apns": { "keyFile": "AuthKey_ABC123DEFG.p8", "keyId": "ABC123DEFG", "teamId": "YOURTEAMID",
//             "bundleId": "com.yourname.agent", "production": false }
//
// "production" stays false for apps you run from Xcode. TestFlight and App Store builds use true.

import { connect } from "node:http2";
import { createPrivateKey, sign } from "node:crypto";
import { readFileSync } from "node:fs";
import { visible } from "./cards.ts";
import { cut } from "./store.ts";

export type ApnsConfig = { keyFile: string; keyId: string; teamId: string; bundleId: string; production?: boolean };

const b64url = (data: Buffer | string) => Buffer.from(data).toString("base64url");

let cached: { jwt: string; made: number } | null = null;

/** Apple's sign-in for pushes: a short token signed with your key, good for up to an hour. */
function token(config: ApnsConfig, dir: string): string {
  if (cached && Date.now() - cached.made < 40 * 60_000) return cached.jwt;
  const key = createPrivateKey(readFileSync(dir + config.keyFile));
  const header = b64url(JSON.stringify({ alg: "ES256", kid: config.keyId }));
  const claims = b64url(JSON.stringify({ iss: config.teamId, iat: Math.floor(Date.now() / 1000) }));
  const signature = sign("sha256", Buffer.from(`${header}.${claims}`), { key, dsaEncoding: "ieee-p1363" });
  cached = { jwt: `${header}.${claims}.${b64url(signature)}`, made: Date.now() };
  return cached.jwt;
}

/**
 * How a push goes (CONTRACT.md, Pushes): an alert, a silent wake, or a Live Activity update.
 * Apple wants a wake at priority 5, and a Live Activity's topic is the app id with
 * `.push-type.liveactivity` after it. Of two with the same `collapse` (64 bytes at most), a phone
 * shows only the later.
 */
export type PushKind = { type: "alert" | "background" | "liveactivity"; priority?: 5 | 10; collapse?: string };

/** What a person does about a push Apple didn't take. The reasons are Apple's own words. */
export function nextStep({ status, reason = "" }: { status: number; reason?: string }, config: ApnsConfig, command: string): string {
  if (status === 0) return "Check this Mac's internet connection, then send it again.";
  const added = `${command} setup --apns <path to the .p8 file>`;
  if (status === 410 || reason === "BadDeviceToken") {
    return `Open the app on that phone, then send it again. If the app came from ${config.production ? `Xcode, add the key again: ${added} --production no` : `TestFlight or the App Store, add the key again: ${added} --production`}`;
  }
  // Apple lets a key be made for only one of its two push services.
  if (reason === "BadEnvironmentKeyIdInToken") return `This key doesn't work for apps from ${config.production ? "TestFlight or the App Store" : "Xcode"}. Make one for both Sandbox and Production at developer.apple.com, under Keys, then add it: ${added}`;
  if (/Topic/.test(reason)) return `The key is set for the app id ${config.bundleId}, and the phone's app has another. Run ${command} phone, then add the key again: ${added}`;
  if (status === 403) return `The key, its id and the team don't belong together. Add it again: ${added}`;
  return mayPass(status) ? "Send it again in a minute." : "";
}

/**
 * Sends one push to one phone. Resolves with Apple's status: 200 is delivered to Apple, 410 means
 * the phone is gone, 0 means Apple couldn't be reached in 10 seconds.
 */
export function send(config: ApnsConfig, dir: string, device: string, payload: object,
                     kind: PushKind = { type: "alert" }): Promise<{ status: number; reason?: string }> {
  const host = config.production ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com";
  return new Promise((resolve) => {
    const session = connect(host);
    const timer = setTimeout(() => { session.destroy(); resolve({ status: 0, reason: "No answer from Apple in 10 seconds" }); }, 10_000);
    const done = (result: { status: number; reason?: string }) => { clearTimeout(timer); resolve(result); };
    session.on("error", (err) => done({ status: 0, reason: String(err) }));
    const req = session.request({
      ":method": "POST",
      ":path": `/3/device/${device}`,
      authorization: `bearer ${token(config, dir)}`,
      "apns-topic": config.bundleId + (kind.type === "liveactivity" ? ".push-type.liveactivity" : ""),
      "apns-push-type": kind.type,
      "apns-priority": String(kind.priority ?? (kind.type === "background" ? 5 : 10)),
      "content-type": "application/json",
      ...(kind.collapse ? { "apns-collapse-id": kind.collapse } : {}),
    });
    let status = 0;
    let body = "";
    req.on("response", (headers) => { status = Number(headers[":status"]); });
    req.on("data", (chunk) => { body += chunk; });
    req.on("error", (err) => done({ status: 0, reason: String(err) }));
    req.on("end", () => {
      session.close();
      let reason: string | undefined;
      try { reason = body ? JSON.parse(body).reason : undefined; } catch { reason = body; }
      done({ status, reason });
    });
    req.end(JSON.stringify(payload));
  });
}

/** Whether a push that didn't go may go later: Apple couldn't be reached, was busy or had trouble of its own. */
export const mayPass = (status: number) => status === 0 || status === 429 || status >= 500;

/**
 * Words as they go in a push, with "..." where some are left out. Apple takes no push over 4 KB,
 * and counts bytes: one letter of Japanese is 3, and one emoji can be 25. So `bytes` is the share
 * of those 4 KB these words may have.
 */
export function brief(text: string, most: number, bytes: number): string {
  const whole = text.toWellFormed();
  return cut(whole, most, bytes) === whole ? whole : cut(whole, most - 3, bytes - 3) + "...";
}

/** A silent wake: the app does what `wake` names in the background (`reminders` or `threads`). */
export function wakePayload(wake: string): object {
  return { aps: { "content-available": 1 }, wake };
}

// The signs Markdown uses, set aside while its marks come out: in code, and after a backslash, each is itself.
const SIGNS = /[\\`*_~#>[\]]/g;
const aside = (text: string) => text.replace(SIGNS, (sign) => String.fromCharCode(0xe000 + sign.charCodeAt(0)));
const back = (text: string) => text.replace(/[\ue021-\ue07e]/g, (sign) => String.fromCharCode(sign.charCodeAt(0) - 0xe000));

/** Words without the marks that dress them. Only the marks: C#, snake_case and ~20 keep their signs. */
function undressed(text: string): string {
  return back(text
    .replace(/(?<!`)(`+)(?!`)([\s\S]*?[^`])\1(?!`)/g, (_, _tick, code) => aside(code))
    .replace(/\\([\\`*_~#>[\]()!])/g, (_, sign) => aside(sign))
    .replace(/!?\[([^\]]*)\]\([^()]*(?:\([^()]*\)[^()]*)*\)/g, "$1")
    .replace(/[*`]|~~/g, "")
    .replace(/(?<![\p{L}\p{N}_])(_{1,3})(?=[^\s_])([^\n]*?[^\s_])\1(?![\p{L}\p{N}_])/gu, "$2")
    .replace(/\s+/g, " ")
    .trim());
}

/** A line without the mark in front that makes it a heading or a quote. */
const unmarked = (line: string) => line.replace(/^\s*(?:>[ \t]?)+/, "").replace(/^\s*#{1,6}[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/, "$1");

/**
 * A reply as a notification or the Live Activity says it: plain words on one line. A list is read
 * out with commas, and so is a row of a table, since their dashes and bars ran into the words there.
 */
export function noticeWords(markdown: string): string {
  const out: string[] = [];
  let item = -1; // how far in the list's last item is set, -1 outside a list
  let code = false;
  const end = (mark: string) => {
    const last = out.length - 1;
    if (item >= 0 && !/[.!?:;,\u2026\u3002\uff01\uff1f\u061f][*_`"'\u201d\u2019)]*$/.test(out[last])) out[last] += mark;
  };
  for (const line of visible(markdown).split(/\r?\n/)) {
    if (/^\s*(?:`{3,}|~{3,})[^`]*$/.test(line)) {
      code = !code;
      continue;
    }
    if (/^[\s|:-]*$/.test(line)) continue; // a rule, or the one under a table's names
    const [, space, marker, words] = (code ? "" : line).match(/^([ \t]*)([-*+\u2022]|\d{1,3}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?(\S.*)$/) ?? [];
    if (words) {
      const inset = space.replace(/\t/g, "    ").length;
      end(inset > item + 1 ? ":" : inset + 1 < item ? "." : ",");
      item = inset;
      out.push((/\d/.test(marker) ? `${marker} ` : "") + unmarked(words).trimEnd());
    } else {
      // Set in under an item, it goes on with that item.
      if (item >= 0 && !code && !/^\s/.test(line)) {
        end(".");
        item = -1;
      }
      const cells = !code && /^\s*\|./.test(line) ? line.split("|").map((cell) => cell.trim()).filter(Boolean) : [];
      out.push(cells.length ? cells.join(", ") + "." : code ? aside(line.trimEnd()) : unmarked(line).trimEnd());
    }
  }
  end(".");
  return undressed(out.join("\n"));
}

/**
 * The quiet alert for a reply that landed after you left the app: the agent's name over the
 * reply in plain words, as much as fits. A tap opens its thread; the banner's Reply answers from the Lock Screen.
 * `badge` is the number of unread replies, for the app icon.
 */
export function replyPayload(name: string, threadId: string, markdown: string, messageId?: string, badge?: number): object {
  const words = noticeWords(markdown) || "Sent you a card."; // only a card has no words of its own
  return {
    aps: {
      alert: { title: name, body: brief(words, 500, 2000) },
      "thread-id": threadId,
      category: "AGENT_REPLY",
      ...(badge !== undefined ? { badge } : {}),
    },
    threadId,
    ...(messageId ? { messageId } : {}),
  };
}
