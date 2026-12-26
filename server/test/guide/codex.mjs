// A pretend Codex for the guide's tests: `codex app-server` answering from the same made up
// messages the Codex suite plays, as often as it's asked. codex-account.json says who's signed in to
// it: {"account"}, or {"refuse"} with what OpenAI says instead. Without that file, nobody is.
import { existsSync, readFileSync } from "node:fs";
import { createInterface } from "node:readline";
const text = readFileSync(`${process.env.FAKE_MAC}/codex.jsonl`, "utf8").replaceAll("{{server}}", "halfwild").replaceAll("{{folder}}", process.cwd());
let steps = [];
process.stderr.write("ERROR codex_core: something small\n"); // The real one does, now and then.
const who = `${process.env.FAKE_MAC}/codex-account.json`;
const signedIn = () => (existsSync(who) ? JSON.parse(readFileSync(who, "utf8")) : { account: null });
/** What only a ChatGPT sign-in is asked. */
const PLAN = {
  "config/read": () => ({ config: { model_provider: "openai", openai_base_url: "", chatgpt_base_url: "https://chatgpt.com/backend-api/", ...signedIn().config }, origins: {} }),
  "account/read": () => ({ account: signedIn().account ?? null, requiresOpenaiAuth: true, workspaceRouting: null }),
  "account/rateLimits/read": () => ({ rateLimits: {} }),
};
const write = (m) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.id === undefined) return;
  // The name of the limits is new each time the server starts, so it's said back as it came.
  steps = text.replaceAll("{{profile}}", m.params?.permissions ?? "").split("\n").filter(Boolean).map((l) => JSON.parse(l));
  if (m.method === "account/read" && signedIn().refuse) return write({ id: m.id, error: { code: -32603, message: signedIn().refuse } });
  if (m.params?.modelProvider === "openai" || PLAN[m.method]) {
    if (PLAN[m.method]) return write({ id: m.id, result: PLAN[m.method]() });
    for (const { answer } of steps) if (answer?.modelProvider) Object.assign(answer, { modelProvider: "openai", runtimeWorkspaceRoots: m.params.runtimeWorkspaceRoots ?? [] });
  }
  const at = steps.findIndex((s) => s.on === m.method);
  write({ id: m.id, result: at < 0 ? {} : steps[at + 1].answer });
  if (at >= 0) for (const s of steps.slice(at + 2)) { if (s.on) break; if (s.say) write(s.say); }
}).on("close", () => process.exit(0));
