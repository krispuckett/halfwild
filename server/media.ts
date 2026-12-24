// Photos, files and voice memos: what a send carries besides words.
// CONTRACT.md section: Photos, files and voice.
//
// Everything lands in workspace/uploads under a name the server makes from the send's clientId,
// so the same send sent again writes the same files and never a second copy. The app fetches
// them back by their refs, "/app/v1/uploads/<name>", with the token.
//
//   a photo        <clientId>-photo-1.jpg   (a JPEG, PNG, GIF or WebP, read by its first bytes)
//   a file         <clientId>-file-1-<its name, made safe>
//   a voice memo   <clientId>-memo.m4a      (or .caf), uploaded on its own before the send

import { createReadStream, createWriteStream, existsSync, mkdirSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import type { IncomingMessage, ServerResponse } from "node:http";
import { once } from "node:events";
import { createHash, randomUUID } from "node:crypto";
import { join } from "node:path";
import { file } from "./config.ts";
import { clip, logError } from "./log.ts";
import { cut } from "./store.ts";

/**
 * How much the server takes. A picture's limit is the most Claude reads in one image: 5 MB once
 * it's base64, so 3.75 MB as it lands. That goes for a picture sent as a file too.
 */
export const LIMITS = {
  images: 10,
  imageBytes: (5 * 1024 * 1024 * 3) / 4,
  files: 5,
  fileBytes: 10 * 1024 * 1024,
  /** Every photo and file in one message together, so the whole send fits in `sendBody`. */
  totalBytes: 18 * 1024 * 1024,
  /** A text file past this goes to the agent by its name only. */
  textBytes: 200 * 1024,
  /** About an hour of the app's memo audio, at its largest (uncompressed CAF). */
  audioBytes: 200 * 1024 * 1024,
  transcript: 20_000,
};

/** The largest send body: everything in `totalBytes` as base64, plus room for the words. */
export const sendBody = Math.ceil((LIMITS.totalBytes * 4) / 3) + 1024 * 1024;

const tooMuch = () => new Refused(413, `That's too much to send in one message. Photos and files together can be up to ${mb(LIMITS.totalBytes)}.`);
const mb = (bytes: number) => `${Math.round((bytes / 1024 / 1024) * 100) / 100} MB`;

/** A send or upload the server won't take: answered with `status` and these words. */
export class Refused extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

export type ImageType = "image/jpeg" | "image/png" | "image/gif" | "image/webp";
export type StoredImage = { ref: string; path: string; mediaType: ImageType; text: string };
export type StoredFile = { name: string; ref: string; path: string; kind: "pdf" | "text" | "image" | "other"; mediaType: string };
export type StoredMemo = { ref?: string; transcript: string; seconds: number };

/** What came with a send, saved to disk. */
export type Media = { images: StoredImage[]; files: StoredFile[]; memo?: StoredMemo };

export const noMedia = (): Media => ({ images: [], files: [] });

export const uploadsDir = () => file("workspace", "uploads");
const REF = "/app/v1/uploads/";

// MARK: Names

/** A clientId as it goes into a file name: as it is when it's plain, a hash of it otherwise. */
export function stemFor(clientId: string): string {
  return /^[A-Za-z0-9_-]{8,100}$/.test(clientId) ? clientId : "c" + createHash("sha256").update(clientId).digest("hex").slice(0, 32);
}

/** A file's name as the person sees it: its last part, with no control characters. */
export function displayName(name: unknown): string {
  const last = String(name ?? "").split(/[\\/]/).pop() ?? "";
  const clean = cut(last.replace(/[\u0000-\u001f\u007f]/g, "").trim(), 120);
  return clean || "file";
}

/** A name that is safe on disk and in a URL: letters, digits, dots, dashes and underscores. */
export function safeName(name: string): string {
  const clean = displayName(name).normalize("NFKD").replace(/[^A-Za-z0-9._-]+/g, "-").replace(/-{2,}/g, "-").replace(/^[.-]+/, "");
  return clean.slice(-80) || "file";
}

/** The file on disk for an upload's name, or undefined when the name isn't one the server makes. */
export function uploadPath(name: string): string | undefined {
  if (!/^[A-Za-z0-9_][A-Za-z0-9._-]{0,250}$/.test(name) || name.includes("..")) return undefined;
  const path = join(uploadsDir(), name);
  return existsSync(path) && statSync(path).isFile() ? path : undefined;
}

// MARK: Reading what came

/** The bytes in a base64 string, or undefined when it isn't base64. A data: URL prefix is allowed. */
function decode(data: unknown): Buffer | undefined {
  if (typeof data !== "string") return undefined;
  const body = data.replace(/^data:[^,]*;base64,/, "").replace(/\s+/g, "");
  if (!body || !/^[A-Za-z0-9+/_-]+={0,2}$/.test(body)) return undefined;
  return Buffer.from(body, "base64");
}

/** The picture's type, from its first bytes. */
export function imageType(b: Buffer): ImageType | undefined {
  if (b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "image/jpeg";
  if (b.length > 8 && b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return "image/png";
  if (b.length > 6 && /^GIF8[79]a$/.test(b.subarray(0, 6).toString("latin1"))) return "image/gif";
  if (b.length > 12 && b.subarray(0, 4).toString("latin1") === "RIFF" && b.subarray(8, 12).toString("latin1") === "WEBP") return "image/webp";
  return undefined;
}

const EXT: Record<ImageType, string> = { "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp" };

/** The words in a file, when it's UTF-8 text with no zero bytes. */
function textOf(b: Buffer): string | undefined {
  if (b.includes(0)) return undefined;
  try { return new TextDecoder("utf-8", { fatal: true }).decode(b); } catch { return undefined; }
}

/** Writes `bytes` unless the same file is there already (the same send, sent again). */
function keep(name: string, bytes: Buffer): string {
  const path = join(uploadsDir(), name);
  if (!(existsSync(path) && statSync(path).size === bytes.length)) writeFileSync(path, bytes);
  return path;
}

const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? "" : "s"}`;

/**
 * Checks and saves a send's photos and files, and reads its memo. Throws Refused (400 or 413)
 * for anything it won't take, before the turn starts, so the app shows why.
 */
export function saveMedia(send: { clientId?: string; images?: unknown; imageText?: unknown; files?: unknown; memo?: unknown }): Media {
  const media = noMedia();
  const stem = stemFor(send.clientId || randomUUID());
  const images = send.images == null ? [] : send.images;
  const files = send.files == null ? [] : send.files;
  if (!Array.isArray(images)) throw new Refused(400, "images should be a list of base64 pictures.");
  if (!Array.isArray(files)) throw new Refused(400, "files should be a list of {name, data}.");
  if (images.length > LIMITS.images) throw new Refused(413, `That's more than ${LIMITS.images} photos in one message.`);
  if (files.length > LIMITS.files) throw new Refused(413, `That's more than ${LIMITS.files} files in one message.`);
  if (images.length || files.length) mkdirSync(uploadsDir(), { recursive: true });

  const words = Array.isArray(send.imageText) ? send.imageText : [];
  let total = 0;
  images.forEach((data, i) => {
    const bytes = decode(data);
    const type = bytes && imageType(bytes);
    if (!bytes || !type) throw new Refused(400, `Photo ${i + 1} isn't a picture the server can read.`);
    if (bytes.length > LIMITS.imageBytes) throw new Refused(413, `Photo ${i + 1} is too large to send. Photos can be up to ${mb(LIMITS.imageBytes)}.`);
    total += bytes.length;
    if (total > LIMITS.totalBytes) throw tooMuch();
    const name = `${stem}-photo-${i + 1}.${EXT[type]}`;
    const text = typeof words[i] === "string" ? cut((words[i] as string).trim(), 4000) : "";
    media.images.push({ ref: REF + name, path: keep(name, bytes), mediaType: type, text });
  });

  files.forEach((f: any, i) => {
    const bytes = decode(f?.data);
    const name = displayName(f?.name);
    if (!bytes) throw new Refused(400, `The file "${name}" didn't come through. Try attaching it again.`);
    if (bytes.length > LIMITS.fileBytes) throw new Refused(413, `"${name}" is too large to send. Files can be up to ${mb(LIMITS.fileBytes)}.`);
    const disk = `${stem}-file-${i + 1}-${safeName(name)}`;
    const image = imageType(bytes);
    // A picture goes to the agent as an image, so it's held to a photo's limit.
    if (image && bytes.length > LIMITS.imageBytes) {
      throw new Refused(413, `"${name}" is too large a picture to send. Pictures can be up to ${mb(LIMITS.imageBytes)}; attach it from Photos instead and it's made smaller.`);
    }
    total += bytes.length;
    if (total > LIMITS.totalBytes) throw tooMuch();
    const text = !image && bytes.subarray(0, 5).toString("latin1") !== "%PDF-" ? textOf(bytes) : undefined;
    const [kind, mediaType]: [StoredFile["kind"], string] =
      bytes.subarray(0, 5).toString("latin1") === "%PDF-" ? ["pdf", "application/pdf"]
      : image ? ["image", image]
      : text !== undefined && bytes.length <= LIMITS.textBytes ? ["text", "text/plain"]
      : ["other", "application/octet-stream"];
    media.files.push({ name, ref: REF + disk, path: keep(disk, bytes), kind, mediaType });
  });

  const memo = send.memo as any;
  if (memo && typeof memo === "object") {
    const ref = typeof memo.ref === "string" && memo.ref.startsWith(REF) && uploadPath(memo.ref.slice(REF.length)) ? memo.ref : undefined;
    if (memo.ref && !ref) logError("A voice memo came with audio the server doesn't have:", clip(String(memo.ref), 120));
    const transcript = typeof memo.transcript === "string" ? cut(memo.transcript.trim(), LIMITS.transcript) : "";
    const seconds = Number.isFinite(memo.seconds) && memo.seconds > 0 ? Number(memo.seconds) : 0;
    media.memo = { ref, transcript, seconds };
  }
  return media;
}

/** The person's words as stored: a memo's transcript, or the text with any files named after it. */
export function personText(text: string, media: Media): string {
  if (media.memo) return media.memo.transcript ? `Voice memo: ${media.memo.transcript}` : "Voice memo";
  const names = media.files.map((f) => f.name);
  return [text.trim(), names.length ? `Attached: ${names.join(", ")}` : ""].filter(Boolean).join("\n\n");
}

/** The way back from personText: a stored message's own words, without what was put around them. */
export function ownWords(message: Record<string, any>): string {
  const text: string = message.text ?? message.markdown ?? "";
  if (message.audio || message.audio_seconds) return text.replace(/^Voice memo(: |$)/, "");
  return message.files ? text.replace(/(^|\n\n)Attached: .*$/, "") : text;
}

/** The thread list's line for a message, which may be only photos. */
export function preview(text: string, photos: number): string {
  if (text || !photos) return text;
  return photos === 1 ? "Photo" : plural(photos, "photo");
}

export function seconds(n: number): string {
  const s = Math.max(0, Math.round(n));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

// MARK: What the agent reads

/** What the agent is told about a memo, so one without words still gets an answer. */
export function memoNote(memo: StoredMemo): string {
  const length = memo.seconds ? `, ${seconds(memo.seconds)} long` : "";
  if (memo.transcript) return `Their message is a voice memo${length}. The words are the phone's transcript of it, so allow for a misheard word.`;
  return `Their message is a voice memo${length} that arrived without words: the phone couldn't turn it into text. ` +
    "The audio is saved on the server, but you can't hear it. Tell them the memo came through without any words you could read, and ask them to type it or try again.";
}

// MARK: Routes

const TYPES: Record<string, string> = {
  jpg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", pdf: "application/pdf",
  m4a: "audio/mp4", caf: "audio/x-caf", txt: "text/plain; charset=utf-8", md: "text/plain; charset=utf-8",
  csv: "text/plain; charset=utf-8", json: "application/json",
};

/** GET uploads/<name>: the file's bytes, or false when there's no such upload. */
export function serveUpload(name: string, res: ServerResponse): boolean {
  let decoded: string;
  try { decoded = decodeURIComponent(name); } catch { return false; }
  const path = uploadPath(decoded);
  if (!path) return false;
  const ext = decoded.split(".").pop()!.toLowerCase();
  res.writeHead(200, {
    "content-type": TYPES[ext] ?? "application/octet-stream",
    "content-length": statSync(path).size,
    "x-content-type-options": "nosniff",
    "cache-control": "private, max-age=31536000, immutable",
  });
  // A file gone between the check and the read ends this answer, never the server.
  createReadStream(path).on("error", () => res.destroy()).pipe(res);
  return true;
}

/** The first bytes of an m4a ("ftyp" at 4) or a CAF ("caff"). */
function isAudio(head: Buffer, ext: string): boolean {
  return ext === "caf" ? head.subarray(0, 4).toString("latin1") === "caff" : head.subarray(4, 8).toString("latin1") === "ftyp";
}

/**
 * POST uploads/audio?clientId=...&ext=m4a: a voice memo's audio as the body, written to disk as
 * it arrives. Answers the ref the send's memo carries.
 */
export async function saveAudio(req: IncomingMessage, url: URL): Promise<string> {
  const clientId = url.searchParams.get("clientId") ?? "";
  const ext = (url.searchParams.get("ext") ?? "m4a").toLowerCase();
  if (!/^[A-Za-z0-9_-]{8,100}$/.test(clientId)) throw new Refused(400, "The memo needs a clientId of letters, digits and dashes.");
  if (ext !== "m4a" && ext !== "caf") throw new Refused(400, "Memos come as m4a or caf.");
  if (Number(req.headers["content-length"] ?? 0) > LIMITS.audioBytes) throw new Refused(413, "That memo is too long to send.");

  mkdirSync(uploadsDir(), { recursive: true });
  const name = `${clientId}-memo.${ext}`;
  const part = join(uploadsDir(), `.${name}.${randomUUID()}.part`);
  const out = createWriteStream(part);
  // A write can fail while the next piece is still on its way, with nobody waiting on it. Unheard,
  // that would end the whole server.
  let failed: Error | undefined;
  out.on("error", (err) => { failed = err; });
  let size = 0;
  let head = Buffer.alloc(0);
  try {
    // The call stays open when it's refused halfway, so the refusal can still be sent.
    for await (const chunk of req.iterator({ destroyOnReturn: false })) {
      if (failed) throw failed;
      const c = chunk as Buffer;
      size += c.length;
      if (size > LIMITS.audioBytes) throw new Refused(413, "That memo is too long to send.");
      if (head.length < 12) {
        head = Buffer.concat([head, c]).subarray(0, 12);
        if (head.length >= 12 && !isAudio(head, ext)) throw new Refused(400, `That isn't ${ext} audio.`);
      }
      if (!out.write(c)) await once(out, "drain");
    }
    if (!size) throw new Refused(400, "The memo came with no audio.");
    if (!isAudio(head, ext)) throw new Refused(400, `That isn't ${ext} audio.`);
    await new Promise<void>((resolve, reject) => out.end((err?: Error | null) => (err ? reject(failed ??= err) : resolve())));
  } catch (err) {
    req.resume(); // the rest of it goes nowhere
    // The file may still be opening: wait for it to close, so nothing half-written is left behind.
    // One whose write failed may have closed already.
    out.destroy();
    if (!out.closed) await new Promise<void>((resolve) => out.once("close", () => resolve()));
    rmSync(part, { force: true });
    if (!failed) throw err;
    logError("A memo couldn't be saved:", failed);
    throw new Refused(500, "The Mac couldn't save that memo. Its disk may be full.");
  }
  renameSync(part, join(uploadsDir(), name));
  return REF + name;
}
