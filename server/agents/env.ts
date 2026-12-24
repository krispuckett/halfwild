// The environment an agent's program starts with: what a program needs to run, its one key, and
// the names the person allowed. Nothing else in the server's own environment reaches it.

/** What any program needs to find its files and speak the person's language. */
const BASE = ["HOME", "PATH", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SHELL"];

/** `extra` holds the provider's key and settings of ours, and wins. `pass` is config.json's agent.passEnv. */
export function childEnv(extra: Record<string, string> = {}, pass: string[] = [], from: NodeJS.ProcessEnv = process.env): Record<string, string> {
  const out: Record<string, string> = {};
  for (const name of [...BASE, ...pass]) if (from[name]) out[name] = from[name]!;
  return { ...out, ...extra };
}
