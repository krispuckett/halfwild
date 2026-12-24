// The skills, commands and subagents a folder and the person have for Claude, and which of them
// bring commands of their own.
//
// One can carry hooks, and a subagent tool servers too. Those start as it opens, outside every rule
// here, and nobody was shown them. So a skill opens by its name only when its file has neither, and
// one that isn't known here is up to Claude, which asks before it opens one with hooks: that's a no.

import { readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";

/** Either as a key, however YAML lets it be written: in quotes, after "?", through an alias, or with an escape. */
const OWN = /\b(hooks|mcpServers)["']?\s*:|\\[xuU\r\n]|(^|[{,])\s*(\?\s|\*\S+\s*:)/m;

const list = (folder: string) => { try { return readdirSync(folder); } catch { return []; } };
const read = (path: string) => { try { return readFileSync(path, "utf8").replace(/^\uFEFF/, ""); } catch { return undefined; } };
const markdown = (folder: string): string[] => { try { return readdirSync(folder, { recursive: true }).map(String).filter((p) => p.endsWith(".md")).map((p) => join(folder, p)); } catch { return []; } };

/** What a file says about itself, before its words. */
function front(path: string): { own: boolean; name?: string } | undefined {
  const text = read(path);
  if (text === undefined) return undefined;
  const top = text.match(/^---[^\n]*\n([\s\S]*?)(\n---|$(?![\s\S]))/)?.[1] ?? "";
  return { own: OWN.test(top), name: top.match(/^name:[ \t]*(["']?)([^"'\\\n#()*]+?)\1[ \t]*\r?$/m)?.[2] };
}

/** Rules that open what brings nothing of its own, and rules that keep the rest shut. */
export function brings(folder: string, person = process.env.HOME || homedir()): { opens: string[]; shut: string[] } {
  const places = new Set([person]);
  for (let at = folder; ; at = dirname(at)) { places.add(at); if (at === dirname(at)) break; }
  const opens = new Set<string>(), shut = new Set<string>();
  for (const place of places) {
    const at = join(place, ".claude");
    const skills = [
      ...list(join(at, "skills")).map((name) => ({ called: name, path: join(at, "skills", name, "SKILL.md") })),
      ...list(join(at, "commands")).filter((f) => f.endsWith(".md")).map((f) => ({ called: basename(f, ".md"), path: join(at, "commands", f) })),
    ];
    for (const { called, path } of skills) {
      const is = front(path);
      if (!is) continue;
      // It answers to its folder's name and to the one it gives itself. A rule takes only plain ones.
      for (const name of [called, is.name]) if (name && /^[\w.-]+$/.test(name)) (is.own ? shut : opens).add(`Skill(${name})`);
    }
    for (const path of markdown(join(at, "agents"))) {
      const is = front(path);
      if (is?.own) shut.add(is.name ? `Agent(${is.name})` : "Agent");
    }
  }
  return { opens: [...opens].filter((rule) => !shut.has(rule)), shut: [...shut] };
}
