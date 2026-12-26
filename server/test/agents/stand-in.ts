// The program that stands in for codex, agy or any agent that speaks JSON-RPC over stdio. play.ts
// starts it; the fixture it plays says what it answers.
//   node stand-in.ts <fixture> <file for what it hears> [the arguments the agent gave]
import { appendFileSync, readFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { callTool, parts, pause, readFixture, toolAddress } from "./play.ts";

const [fixture, heardFile, ...args] = process.argv.slice(2);
// Antigravity is asked for its version before anything else, and no fixture has to say it.
if (args[0] === "--version") { console.log(process.env.STAND_IN_VERSION ?? "1.6.2"); process.exit(0); }
const note = (o: object) => appendFileSync(heardFile, JSON.stringify(o) + "\n");
const before = readFileSync(heardFile, "utf8").split("\n").filter((l) => l.startsWith('{"started"')).length;
const env = process.env as Record<string, string>;
const started = { args, env, cwd: process.cwd() };
note({ started });

// The nth start plays the nth part.
const steps = parts([{ next: "start" }, ...readFixture(fixture)], (s) => s.next === "start")[before] ?? [];

const inbox: any[] = [];
const everything: any[] = [started];
let wake = () => {};
const write = (m: object) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  note(m);
  inbox.push(m);
  everything.push(m);
  wake();
}).on("close", () => process.exit(0));

/** The next message that fits. Anything asked before it that the fixture doesn't mention gets an empty answer. */
async function next(fits: (m: any) => boolean): Promise<any> {
  for (;;) {
    while (inbox.length) {
      const m = inbox.shift();
      if (fits(m)) return m;
      if (m.method && m.id !== undefined) write({ id: m.id, result: {} });
    }
    await new Promise<void>((resolve) => { wake = resolve; });
  }
}

const asked = new Map<string, any>();
let last: any;
let mine = 9000;
for (const s of steps) {
  if (s.on) { last = await next((m) => m.method === s.on); asked.set(s.on, last); }
  if (s.answer !== undefined) write({ id: (s.to ? asked.get(s.to) : last).id, result: s.answer });
  if (s.refuse !== undefined) write({ id: (s.to ? asked.get(s.to) : last).id, error: s.refuse });
  if (s.say) write(s.say);
  if (s.ask) { const id = ++mine; write({ id, ...s.ask }); await next((m) => m.id === id && !m.method); }
  if (s.tool) await callTool(toolAddress(everything), s.tool, s.with);
  if (s.stderr) process.stderr.write(s.stderr + "\n");
  if (s.wait) await pause(s.wait);
  if (s.exit !== undefined) process.exit(Number(s.exit));
}
// Nothing left to play: it stays, as a real one does, until its stdin closes.
await next(() => false);
