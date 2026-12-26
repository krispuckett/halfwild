// What Codex reads its folder with when it may only look.
//
// Codex has no tool of its own for reading a file: it runs a command for it. With look, commands
// are off, so Halfwild gives it these three. They only read, only inside the folder with links
// followed, and never a file NEVER_READ names or Codex's own sign-in.

import { open, readdir, realpath, stat } from "node:fs/promises";
import { join, relative, resolve, sep } from "node:path";
import { codexSignIns, NEVER_READ } from "./folder.ts";

const text = { type: "string" };
const tool = (name: string, description: string, properties: object, required: string[] = []) =>
  ({ type: "function", name, description, inputSchema: { type: "object", properties, required, additionalProperties: false } });

/** As thread/start's dynamicTools takes them. Codex asks for one with item/tool/call. */
export const READ_TOOLS = [
  tool("list_files", "Lists what's in one folder of the working folder. Names ending in / are folders.",
    { path: { ...text, description: "Which folder. Left out: the working folder itself." } }),
  tool("read_file", "Reads a text file in the working folder.",
    { path: text, from_line: { type: "integer", minimum: 1, description: "Where to start, for a long file." } }, ["path"]),
  tool("search_files", "Finds the lines that hold some words, in every text file below a folder of the working folder. Capitals don't matter. It takes plain words, never a pattern.",
    { words: text, path: { ...text, description: "Which folder. Left out: the working folder itself." } }, ["words"]),
];

/** What Codex is told about them. Its own instructions talk about commands it doesn't have here. */
export const READ_RULES = `# This folder
You can read the working folder with list_files, read_file and search_files, and read a skill's SKILL.md with read_file. You can't run commands or change files here. When something needs that, say so in plain words. The person can only allow it on their Mac, never from here.`;

const NEVER = NEVER_READ.map((glob) => new RegExp(`^${glob.replace("**/", "").replace(/[.+^${}()|[\]\\]/g, "\\$&").replaceAll("*", ".*")}$`, "i"));
const never = (path: string) => path.split(sep).some((part) => NEVER.some((n) => n.test(part)));

const LINES = 1500;
const BYTES = 200_000;
const NAMES = 500;
const HITS = 100;
const BIGGEST = 1_000_000; // a file larger than this isn't searched
const FILES = 20_000;
const SEARCH_MS = 10_000;
/** Folders full of other people's files. */
const SKIP = new Set([".git", "node_modules"]);

/** Says no in words the model can pass on. */
class No extends Error {}

/** Where a path really is, or No when that's outside the folder or a file that's never read. */
async function inside(folder: string, path: unknown): Promise<string> {
  const asked = resolve(folder, typeof path === "string" && path ? path : ".");
  // Decided before the disk is asked, so an answer never tells what's outside.
  const within = (p: string) => p === folder || p.startsWith(folder + sep);
  if (!within(asked)) throw new No("That's outside the working folder.");
  if (never(relative(folder, asked))) throw new No("That file may hold keys or passwords, so it can't be read here.");
  let real: string;
  try { real = await realpath(asked); } catch { throw new No("There's nothing there by that name."); }
  if (!within(real)) throw new No("That's a link to somewhere outside the working folder.");
  if (never(relative(folder, real)) || codexSignIns().includes(real)) throw new No("That file may hold keys or passwords, so it can't be read here.");
  return real;
}

/** The first `most` bytes of a file, or undefined when it isn't text. */
async function textOf(path: string, most: number): Promise<string | undefined> {
  const file = await open(path, "r");
  try {
    const { buffer, bytesRead } = await file.read(Buffer.alloc(most), 0, most, 0);
    const bytes = buffer.subarray(0, bytesRead);
    return bytes.includes(0) ? undefined : bytes.toString("utf8");
  } finally { await file.close(); }
}

async function list(folder: string, path: unknown): Promise<string> {
  const at = await inside(folder, path);
  if (!(await stat(at)).isDirectory()) throw new No("That's a file. Read it with read_file.");
  const names = (await readdir(at, { withFileTypes: true })).filter((e) => !never(e.name)).map((e) => e.name + (e.isDirectory() ? "/" : "")).sort();
  if (!names.length) return "It's empty.";
  return names.slice(0, NAMES).join("\n") + (names.length > NAMES ? `\n(and ${names.length - NAMES} more)` : "");
}

async function read(folder: string, path: unknown, from: unknown): Promise<string> {
  const at = await inside(folder, path);
  const about = await stat(at);
  if (about.isDirectory()) throw new No("That's a folder. List it with list_files.");
  if (!about.isFile()) throw new No("That isn't a file.");
  const words = await textOf(at, Math.min(about.size, 20 * BYTES));
  if (words === undefined) throw new No("That isn't a text file.");
  const lines = words.split("\n");
  const start = Number.isInteger(from) && (from as number) > 1 ? (from as number) - 1 : 0;
  let size = 0, end = start;
  while (end < lines.length && end - start < LINES && (end === start || size + lines[end].length <= BYTES)) size += lines[end++].length + 1;
  const shown = lines.slice(start, end).join("\n").slice(0, BYTES);
  if (start >= lines.length) return `It has only ${lines.length} lines.`;
  return shown + (end < lines.length ? `\n(${lines.length - end} more lines: read on with from_line ${end + 1})` : "");
}

async function search(folder: string, words: unknown, path: unknown): Promise<string> {
  const looking = typeof words === "string" ? words.trim().toLowerCase() : "";
  if (!looking) throw new No("Say which words to look for.");
  const top = await inside(folder, path);
  const until = Date.now() + SEARCH_MS;
  const hits: string[] = [];
  const waiting = [top], signIns = codexSignIns();
  let files = 0;
  const enough = () => hits.length >= HITS || files >= FILES || Date.now() > until;
  while (waiting.length && !enough()) {
    const at = waiting.shift()!;
    for (const e of await readdir(at, { withFileTypes: true }).catch(() => [])) {
      if (enough()) break;
      const full = join(at, e.name);
      if (never(e.name) || signIns.includes(full)) continue;
      if (e.isDirectory()) { if (!SKIP.has(e.name)) waiting.push(full); continue; }
      if (!e.isFile()) continue; // a link could lead outside
      files++;
      const about = await stat(full).catch(() => undefined);
      if (!about || about.size > BIGGEST) continue;
      const lines = (await textOf(full, about.size).catch(() => undefined))?.split("\n") ?? [];
      for (let i = 0; i < lines.length && hits.length < HITS; i++) {
        if (lines[i].toLowerCase().includes(looking)) hits.push(`${relative(folder, full)}:${i + 1}: ${lines[i].trim().slice(0, 200)}`);
      }
    }
  }
  const more = enough() ? "\n(There may be more. Look in a smaller folder.)" : "";
  return (hits.join("\n") || "Nothing holds those words.") + more;
}

/** Runs one of them. `folder` is the real folder, with links already followed. */
export async function readTool(folder: string, name: string, args: any): Promise<{ text: string; success: boolean }> {
  try {
    const { path, from_line, words } = args ?? {};
    const said = name === "list_files" ? await list(folder, path) : name === "read_file" ? await read(folder, path, from_line)
      : name === "search_files" ? await search(folder, words, path) : undefined;
    return said === undefined ? { text: "There's no such tool.", success: false } : { text: said, success: true };
  } catch (err) {
    return { text: err instanceof No ? err.message : "That couldn't be read.", success: false };
  }
}
