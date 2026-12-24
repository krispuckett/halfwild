// The gate a web page or another tool server goes through, when Claude runs with the person's plan
// (plan.ts). Claude starts it as a hook before each one, and obeys it. It says no unless a rule in
// the person's own Claude settings says yes: a skill in the folder can carry its own yes
// (`allowed-tools`), and this no wins over it. With an API key, folder.ts does the same inside the SDK.
//
//   node gate.ts <a file with the policy>     the call comes on stdin, the answer goes on stdout
//
// It runs once as Claude starts too, and signs the file `sign`. The message waits for that, so
// nothing is asked of a Claude that hasn't got the gate.

import { readFileSync, writeFileSync, writeSync } from "node:fs";
import { text } from "node:stream/consumers";
import { allowedByRule } from "./rules.ts";

/** The person's saved rules, Halfwild's own tool server, which needs none, and where to sign. */
export type Policy = { rules: string[]; server: string; sign: string };

const deny = (why: string) => ({ hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: why } });

export function decide({ rules, server }: Policy, tool: unknown, input: unknown): object {
  if (typeof tool === "string") {
    if (tool.startsWith(`mcp__${server}__`)) return {};
    // Claude still asks its own rules after this, so an empty answer isn't a yes.
    if (allowedByRule(rules.map((rule) => ({ behavior: "allow", source: "userSettings", rule })), tool, input)) return {};
  }
  return deny("This needs a rule in the person's own Claude settings, and there isn't one.");
}

if (process.argv[1] === import.meta.filename) {
  let answer = deny("The check on this tool didn't work.");
  try {
    const policy: Policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
    const said = JSON.parse(await text(process.stdin));
    if (said.hook_event_name === "SessionStart") { writeFileSync(policy.sign, ""); answer = {} as typeof answer; } else answer = decide(policy, said.tool_name, said.tool_input) as typeof answer;
  } catch { /* the answer is already no */ }
  writeSync(1, JSON.stringify(answer)); // this program's own answer, not the server's log
}
