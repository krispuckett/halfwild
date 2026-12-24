// The person's own permission rules in Claude, for the two things that need one from the phone: a
// web page and another tool server. It imports nothing, since gate.ts starts afresh for each of them.

/** A permission rule as Claude lists it, and which settings it's from. */
export type Rule = { behavior: string; source: string; rule: string; notInEffect?: boolean };

/** Settings files, where the person's own yes is kept. A skill's own list of tools is "command". */
const SAVED = ["userSettings", "projectSettings", "localSettings", "policySettings"];

const escaped = (words: string) => words.replace(/[.+?^${}()|[\]\\]/g, "\\$&");
const host = (name: string) => name.toLowerCase().replace(/\.$/, "");

/** mcp__linear, mcp__linear__* or mcp__linear__get_issue. */
function rulesTool(rule: string, tool: string): boolean {
  if (!/^mcp__[^*]/.test(rule)) return false;
  if (rule.split("__").length === 2) return tool.startsWith(`${rule}__`);
  return new RegExp(`^${rule.split("*").map(escaped).join(".*")}$`).test(tool);
}

/** WebFetch, or WebFetch(domain:...) with Claude's stars: "*." in front is any number of names, any other stays in one. */
function rulesPage(rule: string, url: unknown): boolean {
  if (rule === "WebFetch") return true;
  const domain = host(rule.match(/^WebFetch\(domain:(.+)\)$/)?.[1] ?? "");
  if (!domain || !URL.canParse(String(url))) return false;
  if (domain === "*") return true;
  const under = domain.startsWith("*.") ? ".+\\." : "";
  return new RegExp(`^${under}${domain.slice(under ? 2 : 0).split("*").map(escaped).join("[^.]*")}$`).test(host(new URL(String(url)).hostname));
}

/** Whether one of the person's saved rules allows this page or this server's tool. */
export function allowedByRule(rules: Rule[], tool: string, input: any): boolean {
  return rules.some((r) => r.behavior === "allow" && !r.notInEffect && SAVED.includes(r.source)
    && (tool === "WebFetch" ? rulesPage(r.rule, input?.url) : rulesTool(r.rule, tool)));
}
