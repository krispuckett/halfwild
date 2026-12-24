// How the guide's words are set: marks for bold, quiet and good, and lines that wrap at a word.
// The marks are single characters no one types, so a line's length is easy to know, and they come
// out when the words go to a log, a coding agent or a terminal with no color.

import { mac } from "../mac.ts";

/** What this is called before the person names their agent, and the command that runs the guide. */
export const PRODUCT = "Halfwild";
export const COMMAND = "./halfwild";
/** The same command from any Terminal window, for words that are read later: ~/halfwild/halfwild. */
export const ANYWHERE = mac.command;

const ON = { bold: "\u0001", quiet: "\u0002", good: "\u0003", warn: "\u0004", code: "\u0006" };
const OFF = "\u0005";
export const bold = (s: string) => ON.bold + s + OFF;
export const quiet = (s: string) => ON.quiet + s + OFF;
export const good = (s: string) => ON.good + s + OFF;
export const warn = (s: string) => ON.warn + s + OFF;
/** A line only for someone at this window, like which key to press. A coding agent doesn't pass it on. */
export const typed = (s: string) => "\u000e" + s;
export const isTyped = (s: string) => s.includes("\u000e");
/** Black on white whatever the window's colors are, for a code a camera reads. */
export const paper = (s: string) => ON.code + s + OFF;
export const isPaper = (s: string) => s.includes(ON.code);

const INK: Record<string, string> = { [ON.bold]: "\x1b[1m", [ON.quiet]: "\x1b[2m", [ON.good]: "\x1b[32m", [ON.warn]: "\x1b[33m", [ON.code]: "\x1b[30;107m", [OFF]: "\x1b[0m" };

/** The words alone. */
export const bare = (s: string) => s.replace(/[\u0001-\u0006\u000e]/g, "");

/** The words with their marks as the terminal's own styles. With no color, bold and quiet stay. */
export const inked = (s: string, color = true) =>
  s.replace(/\u000e/g, "").replace(/[\u0001-\u0006]/g, (c) => (!color && (c === ON.good || c === ON.warn) ? "" : INK[c]));

/** How many spaces a character takes. Good enough for names and folders. */
function wide(ch: string): number {
  const c = ch.codePointAt(0)!;
  if (c < 0x20 || (c >= 0x300 && c <= 0x36f) || c === 0x200d || (c >= 0xfe00 && c <= 0xfe0f)) return 0;
  return (c >= 0x1100 && c <= 0x115f) || (c >= 0x2e80 && c <= 0xa4cf) || (c >= 0xac00 && c <= 0xd7a3) || (c >= 0xf900 && c <= 0xfaff)
    || (c >= 0xfe30 && c <= 0xfe6f) || (c >= 0xff00 && c <= 0xff60) || (c >= 0x1f300 && c <= 0x1faff) ? 2 : 1;
}
export const width = (s: string) => [...bare(s)].reduce((n, ch) => n + wide(ch), 0);

/** A word that's wider than a whole row, like a long path, in pieces that fit. */
function broken(word: string, max: number): string[] {
  const out = [""];
  for (const ch of word) {
    if (width(out.at(-1)! + ch) > max) out.push("");
    out[out.length - 1] += ch;
  }
  return out;
}

/** One line as rows no wider than `max`. Rows after the first line up under its words, past a list's number. */
export function wrap(line: string, max: number): string[] {
  if (width(line) <= max) return [line];
  const lead = bare(line).match(/^\s*(?:\d+\s{2,})?/)![0].length;
  const out: string[] = [];
  let row = "";
  let mark = "";
  for (const word of line.split(/(?<=\S)(?= )/).flatMap((w) => broken(w, Math.max(4, max - lead)))) {
    if (row && width(row + word) > max) {
      out.push(mark ? row + OFF : row);
      row = " ".repeat(lead) + mark + word.trimStart();
    } else row += word;
    for (const c of word) if (/[\u0001-\u0004\u0006]/.test(c)) mark = c; else if (c === OFF) mark = "";
  }
  return [...out, row];
}

/** "Claude, OpenAI and Gemini" */
export const list = (items: string[], and = "and") =>
  items.length < 2 ? items.join("") : `${items.slice(0, -1).join(", ")} ${and} ${items.at(-1)}`;
export const count = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
