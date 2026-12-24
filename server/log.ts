// The server's log. Every line the server or an agent's program writes goes through here, with
// keys and tokens taken out first, so server/logs/server.log is safe to paste to someone helping.
// No CONTRACT.md section of its own: "what the provider said goes in the log" (Connect) means here.
//
// Two ways a secret is caught: the ones this server holds are known by value (hide), and the usual
// shapes of keys, tokens and one time codes are taken out wherever they turn up.

import { format } from "node:util";
import { chmodSync, existsSync } from "node:fs";

const known = new Set<string>();

/** Keeps this value out of every line from now on. */
export function hide(secret: string | undefined | null) {
  const value = secret?.trim();
  // Shorter ones ("fake", "none") aren't secrets, and taking them out would garble the log.
  if (value && value.length >= 8) known.add(value);
}

const SHAPES: [RegExp, string][] = [
  [/\bBearer\s+[^\s"',}\]]+/gi, "Bearer [hidden]"],
  // api_key=..., "apiKey": "...", x-goog-api-key: ..., with its quotes escaped or not.
  [/((?:api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|client[_-]?secret|password)(?:\\?["'])?\s*[:=]\s*(?:\\?["'])?)[^\s"'\\,}&]+/gi, "$1[hidden]"],
  [/\b(code|token|key|access_token|refresh_token|api_key)=[^&\s"']+/gi, "$1=[hidden]"],
  [/\bsk-[A-Za-z0-9_-]{16,}/g, "[hidden]"],
  [/\bAIza[A-Za-z0-9_-]{30,}/g, "[hidden]"],
  [/\bya29\.[A-Za-z0-9_.-]{20,}/g, "[hidden]"],
  // Google's client secrets, sign-in codes and refresh tokens.
  [/\bGOCSPX-[A-Za-z0-9_-]{16,}/g, "[hidden]"],
  [/(?<![\w/])(?:4\/0|1\/\/0)[A-Za-z0-9_-]{20,}/g, "[hidden]"],
  [/\blin_(?:api|oauth)_[A-Za-z0-9]{20,}/g, "[hidden]"],
  [/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b/g, "[hidden]"],
  [/\b(?:gh[a-z]_|github_pat_)[A-Za-z0-9_]{20,}/g, "[hidden]"],
  [/\bxox[a-z]-[A-Za-z0-9-]{10,}/g, "[hidden]"],
  [/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_.-]{10,}/g, "[hidden]"],
  [/\bhalfwild_[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{20,}/g, "[hidden]"],
  // One time codes, phone tokens and push tokens: 32, 48 or 64 hex digits.
  [/(?<![0-9A-Za-z])(?:[0-9a-f]{64}|[0-9a-f]{48}|[0-9a-f]{32})(?![0-9A-Za-z])/gi, "[hidden]"],
];

/** The words with every secret taken out. */
export function redact(text: string): string {
  let out = text;
  // The longest first, so a secret that holds another one goes whole.
  for (const secret of [...known].sort((a, b) => b.length - a.length)) out = out.replaceAll(secret, "[hidden]");
  for (const [shape, words] of SHAPES) out = out.replace(shape, words);
  return out;
}

/** The start of something long, for one line of the log. Cleaned before it's cut, so no part of a key is left at the end. */
export const clip = (text: string, length: number) => redact(text).slice(0, length);

/** Hands on what a program writes a line at a time, so a key that came in two pieces is whole when it's looked for. */
export function byLine(hear: (line: string) => void): { add: (text: string) => void; end: () => void } {
  let held = "";
  return {
    add(text) {
      const lines = (held + text).split("\n");
      held = lines.pop()!;
      for (const line of lines) if (line.trim()) hear(line);
    },
    /** Nothing more is coming: what's held is the last line. */
    end() { if (held.trim()) hear(held); held = ""; },
  };
}

export const log = (...parts: unknown[]) => console.log(redact(format(...parts)));
export const logError = (...parts: unknown[]) => console.error(redact(format(...parts)));

/** The log's folder, readable by its owner alone. */
export function lockLogs(folder: string) {
  if (existsSync(folder)) chmodSync(folder, 0o700);
}
