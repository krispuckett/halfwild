// The gate every Antigravity tool goes through before it runs: a hook that Antigravity starts,
// asks, and obeys. It keeps the agent in its folder, out of keys and the server's own files, and with
// `look` to tools that only read. antigravity.ts writes the hook that starts it.
//
//   node antigravity-gate.ts <policy as JSON>     the tool call comes on stdin, the answer goes on stdout
//
// Antigravity lets a tool run when a hook crashes, so whatever goes wrong here has to answer "deny".

import { realpathSync, writeFileSync, writeSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve, sep } from "node:path";
import { text } from "node:stream/consumers";

export type Policy = {
  access: "look" | "full";
  folder: string;
  /** Globs nothing opens (folder.ts NEVER_READ), and folders nothing opens (halfwildFolders). */
  never: string[];
  closed: string[];
  /** Our own tool server and its tools, which need no yes from the person. */
  server: string;
  tools: string[];
  /** Written when the hook runs before the model does, so the server knows the gate is there. */
  sign: string;
};
export type Answer = { decision?: "allow" | "auto_approve" | "deny"; reason?: string };

const no = (reason: string): Answer => ({ decision: "deny", reason });

/**
 * All `look` has. The older names are there for a folder whose own agent still lists them. The old
 * searches aren't: they'd look inside every file on the way, keys as well.
 */
const READS = ["read_file", "view_file", "list_dir", "list_directory"];
const WRITES = ["write_file", "edit_file", "write_to_file", "replace_file_content"];
/** Antigravity's own rules decide these. A page to read needs the person's saved rule, since nobody here says yes to one. */
const THEIRS = ["search_web", "read_url", "read_url_content", "list_resources", "read_resource"];
/** What else `full` has, from Antigravity's own list of tools. One that isn't here is new, and nobody has looked at it. */
const WORKS = ["generate_image", "manage_task", "invoke_subagent", "define_subagent", "send_message", "manage_subagents"];
/** What would go on after the reply, or wait for an answer nobody is there to give. */
const NEVER = ["schedule", "ask_question"];

/** Where a path really is: links followed, for as much of it as exists. */
function real(path: string): string {
  try { return realpathSync.native(path); } catch {
    const up = dirname(path);
    return up === path ? path : join(real(up), basename(path));
  }
}
const inside = (path: string, folder: string) => path === folder || path.startsWith(folder.endsWith(sep) ? folder : folder + sep);

/** Whether a name is one of the globs' (each is a name anywhere: **\/.env*, **\/*.pem). Case doesn't matter on a Mac. */
export function named(path: string, globs: string[]): boolean {
  const names = globs.map((g) => new RegExp(`^${g.replace(/^\*\*\//, "").replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*")}$`, "i"));
  return path.split(sep).some((part) => names.some((n) => n.test(part)));
}

/** Why this path can't be opened, or nothing when it can. */
function shut(given: unknown, p: Policy, extra: string[]): string | undefined {
  if (typeof given !== "string" || !given.trim()) return "It didn't say which file.";
  // A home path or an address may mean something else to Antigravity than it does here.
  if (/^~|^[a-z][a-z0-9+.-]*:/i.test(given) || given.includes("\0")) return "Give the file's full path.";
  const asked = resolve(p.folder, given);
  const path = real(asked);
  if (named(asked, p.never) || named(path, p.never)) return "That file may hold keys or passwords.";
  if (p.closed.some((c) => inside(path, c) || inside(asked, c))) return "That folder is closed to you.";
  if (![p.folder, ...extra].some((f) => inside(path, real(f)))) return "That's outside your folder.";
  return undefined;
}

/** Every path in a call, however deep. All that's under a name like "ImagePaths" or "File" counts as one. */
function pathsIn(given: unknown, isPath = false): unknown[] {
  if (Array.isArray(given)) return given.flatMap((v) => pathsIn(v, isPath));
  if (given && typeof given === "object") return Object.entries(given).flatMap(([key, v]) => pathsIn(v, isPath || /path|dir|file|folder|uri/i.test(key)));
  return isPath ? [given] : [];
}

export function decide(p: Policy, call: { name?: unknown; args?: any }, artifacts?: unknown): Answer {
  const name = String(call?.name ?? "");
  const args = call?.args ?? {};
  // Our own tools, however Antigravity hands them on.
  if (name === "call_mcp_tool" && args.ServerName === p.server) return p.tools.includes(args.ToolName) ? { decision: "auto_approve" } : no("There's no tool by that name.");
  if (p.tools.some((t) => name === `mcp_${p.server}_${t}`)) return { decision: "auto_approve" };
  if (name === "call_mcp_tool" || name.startsWith("mcp_") || THEIRS.includes(name)) return { decision: "allow" };
  if (NEVER.includes(name)) return no("Not here: finish with a reply instead.");

  const reads = READS.includes(name);
  if (reads || (p.access === "full" && [...WRITES, ...WORKS].includes(name))) {
    const paths = pathsIn(args);
    if (!paths.length && !WORKS.includes(name)) return no("It didn't say which file.");
    const work = typeof artifacts === "string" && artifacts ? [artifacts] : [];
    const skills = reads ? [".gemini/config/skills", ".gemini/config/rules", ".gemini/skills", ".gemini/antigravity-cli/skills", ".agents/skills"].map((f) => join(homedir(), f)) : [];
    for (const path of paths) {
      const why = shut(path, p, [...work, ...skills]);
      if (why) return no(why);
    }
    return { decision: "allow" };
  }
  if (p.access !== "full") return no("You can only read here. Say what you would change instead.");
  // Commands stay in Antigravity's sandbox, which holds them to the folder.
  if (name === "run_command") return args.BypassSandbox ? no("Commands stay in the sandbox here.") : { decision: "auto_approve" };
  return no("That tool isn't one you have here.");
}

if (process.argv[1] === import.meta.filename) {
  let answer: Answer = no("The check on this tool didn't work.");
  try {
    const policy: Policy = JSON.parse(process.argv[2]);
    const said = JSON.parse(await text(process.stdin));
    if (said.hookEventName === "PreInvocation") { writeFileSync(policy.sign, ""); answer = {}; } else answer = decide(policy, said.toolCall, said.artifactDirectoryPath);
  } catch { /* the answer is already no */ }
  writeSync(1, JSON.stringify(answer)); // this program's own answer, not the server's log
}
