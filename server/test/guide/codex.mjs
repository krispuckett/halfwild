// A pretend Codex for the guide's tests: `codex app-server` answering from the same made up
// messages the Codex suite plays, as often as it's asked.
import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";
const text = readFileSync(`${process.env.FAKE_MAC}/codex.jsonl`, "utf8").replaceAll("{{server}}", "halfwild").replaceAll("{{folder}}", process.cwd());
let steps = [];
const write = (m) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.id === undefined) return;
  // The name of the limits is new each time the server starts, so it's said back as it came.
  steps = text.replaceAll("{{profile}}", m.params?.permissions ?? "").split("\n").filter(Boolean).map((l) => JSON.parse(l));
  const at = steps.findIndex((s) => s.on === m.method);
  write({ id: m.id, result: at < 0 ? {} : steps[at + 1].answer });
  if (at >= 0) for (const s of steps.slice(at + 2)) { if (s.on) break; if (s.say) write(s.say); }
}).on("close", () => process.exit(0));
