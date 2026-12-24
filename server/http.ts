// What every route shares: JSON in and out, a refusal with words, and an open stream.
// CONTRACT.md sections: How it works (errors), Send a message: the stream (its events and keep-alives).

import type { IncomingMessage, ServerResponse } from "node:http";

/** A call the server won't take: answered with `status` and `{"error": message}`. */
export class HttpError extends Error {
  status: number;
  /** More fields for the answer, like `reason`. */
  extra: object;
  constructor(status: number, message: string, extra: object = {}) { super(message); this.status = status; this.extra = extra; }
}

export function json(res: ServerResponse, status: number, body: object) {
  res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify(body));
}

/**
 * The JSON body, as an object. Refused with 413 past `limit` bytes (before reading, when the
 * request says its length), and 400 when it isn't a JSON object. An empty body is `{}`.
 */
export async function body(req: IncomingMessage, limit = 25 * 1024 * 1024): Promise<Record<string, any>> {
  if (Number(req.headers["content-length"] ?? 0) > limit) throw new HttpError(413, "That's too large to send.");
  const chunks: Buffer[] = [];
  let size = 0;
  // The call stays open when it's refused halfway, so the refusal can still be sent.
  for await (const c of req.iterator({ destroyOnReturn: false })) {
    size += (c as Buffer).length;
    if (size > limit) throw new HttpError(413, "That's too large to send.");
    chunks.push(c as Buffer);
  }
  const raw = Buffer.concat(chunks).toString("utf8");
  if (!raw) return {};
  let parsed: unknown;
  try { parsed = JSON.parse(raw); } catch { throw new HttpError(400, "The body isn't JSON."); }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new HttpError(400, "The body should be a JSON object.");
  return parsed as Record<string, any>;
}

/** An id from the path, percent-decoded. One that can't be decoded names nothing here: 404. */
export function idFrom(part: string): string {
  try { return decodeURIComponent(part); } catch { throw new HttpError(404, "not found"); }
}

/** One open stream of Server-Sent Events. Emitting to one that has closed does nothing. */
export type Stream = { emit: (event: string, data: object) => void; connected: () => boolean; close: () => void };

/** Opens the stream, with a keep-alive every 15 seconds until it closes. */
export function openStream(res: ServerResponse): Stream {
  res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
  res.flushHeaders();
  let open = true;
  const keepAlive = setInterval(() => { if (open) res.write(": still here\n\n"); }, 15_000);
  const over = () => { open = false; clearInterval(keepAlive); };
  res.on("close", over);
  res.on("error", over);
  return {
    emit: (event, data) => { if (open) res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`); },
    connected: () => open,
    close: () => { if (open) { over(); res.end(); } },
  };
}

/**
 * True when the call was made on this Mac and didn't come through the tunnel. A tunnel also
 * connects from 127.0.0.1, so this goes by what it adds: the public name in Host, and the headers
 * Tailscale and Cloudflare put on everything they pass along.
 */
export function madeHere(req: IncomingMessage): boolean {
  const from = req.socket.remoteAddress ?? "";
  if (!/^(::ffff:)?127\.|^::1$/.test(from)) return false;
  if (!/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i.test(req.headers.host ?? "")) return false;
  return !Object.keys(req.headers).some((h) => /^(forwarded|via|x-forwarded-.*|x-real-ip|cf-.*|cdn-loop|tailscale-.*)$/.test(h));
}
