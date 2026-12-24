// Claude in the person's own folder: its CLAUDE.md, skills, subagents and tool servers, with the
// person's own Claude settings, and what it may do there.
//
// `look` hides every tool that changes a file or runs a command, so no rule, skill or subagent in
// the folder can bring one back, and one that has hooks of its own stays shut (brings.ts). `full` edits the folder and runs commands, inside Claude's own
// sandbox. With both, Claude stays out of keys, web pages and tool servers need the person's own
// rule, and nothing waits for a yes nobody is there to give.

import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { brings } from "./brings.ts";
import { NEVER_READ, halfwildFolders } from "../folder.ts";
import { TOOL_SERVER } from "../tool-server.ts";
import { allowedByRule, type Rule } from "./rules.ts";
import { tempFolder } from "../../temp.ts";

/** A reply stops once it has cost this much. The words for `budget` say the same number. */
export const MAX_USD = 2;

/** All Claude has with `look`. Grep and Glob are named because on a Mac it searches with commands otherwise. */
const LOOK = ["Read", "Grep", "Glob", "Skill", "Agent", "ToolSearch", "WebSearch", "WebFetch"];

/** What nobody could answer, what goes on after the reply has ended, and the person's other Claude sessions. */
const NEVER = [
  "AskUserQuestion", "EnterPlanMode", "ExitPlanMode", "EnterWorktree", "ExitWorktree",
  "Monitor", "Workflow", "CronCreate", "CronDelete", "CronList", "ScheduleWakeup", "RemoteTrigger",
  "ListAgents", "SendMessage",
];

/** What changes files or runs commands. With `look`, Claude must not say it has one of these. */
const CHANGES = ["Bash", "PowerShell", "REPL", "Edit", "Write", "NotebookEdit", "Monitor"];

/** A path as a rule takes it: "//" is the top of the disk, and gitignore's own characters mean themselves. */
const rulePath = (path: string) => `/${path.replace(/[\\*?[\]]/g, "\\$&")}`;

/** Keys, and Halfwild's own folders, for the tools that read and the ones that write. */
export function denied(): string[] {
  const paths = [...NEVER_READ.map((glob) => `//${glob}`), ...halfwildFolders().map((folder) => `${rulePath(folder)}/**`)];
  return ["Read", "Edit"].flatMap((tool) => paths.map((path) => `${tool}(${path})`));
}

/** Otherwise Claude opens every "@path" in a message by itself, from anywhere on the Mac and past every rule here. The path could come from a page in an earlier reply. */
export const ONLY_WORDS = { CLAUDE_CODE_DISABLE_FILE_MENTIONS: "1" };

/** With a key: settings files can't change the account, the address or the key, and nothing the program starts gets the key. Claude takes no sign-in of the person's either while this is on, so a plan has its own (`plan.ts`). */
const WITH_KEY = { CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST: "1" };

/**
 * What keeps the key and the bill where they are. Given to the program, and again as settings,
 * which win over an `env` in the folder's own.
 */
const keep = (passEnv: string[], account: Record<string, string>) => ({
  ...ONLY_WORDS,
  ...account,
  // Takes everything that looks like a key from what it starts, so it's off once the person has
  // allowed names: it empties ${LINEAR_API_KEY} in a tool server's settings too.
  CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: passEnv.length ? "0" : "1",
});

/**
 * What Claude runs its commands through. When a command is done, so is anything it left running
 * with "&". Only a program that takes itself out of the command's group can outlive it. Hooks and
 * tool servers go through it too, and it leaves those alone: only a sandboxed command has the mark.
 */
const RUNNER = `#!/bin/sh
[ -n "$SANDBOX_RUNTIME" ] || exec /bin/bash -c "$1"
case "$SHELL" in */bash|*/zsh) ;; *) SHELL=/bin/zsh ;; esac
"$SHELL" -c "$1"
code=$?
trap '' TERM
kill -TERM -$$ 2>/dev/null
exit $code
`;
let runnerAt = "";

/** The runner as a file. It's outside Halfwild's folder, which commands can't open, and made again if the Mac tidied it away. */
function runner(): string {
  if (!existsSync(runnerAt)) {
    runnerAt = join(tempFolder("agent-run"), "run.sh");
    writeFileSync(runnerAt, RUNNER, { mode: 0o500 });
  }
  return runnerAt;
}

export const folderEnv = (passEnv: string[], full: boolean, account: Record<string, string> = WITH_KEY) => ({
  ...keep(passEnv, account),
  ...(full ? { CLAUDE_CODE_SHELL_PREFIX: runner() } : {}),
  // Nothing goes on after the reply, and nothing is saved for later.
  CLAUDE_CODE_DISABLE_BACKGROUND_TASKS: "1",
  CLAUDE_CODE_DISABLE_CRON: "1",
  // Says why it couldn't start, like a session that's gone.
  CLAUDE_CODE_STARTUP_FAILURE_RESULTS: "1",
});

type Told = { folder: string; full: boolean; instructions: string; session?: string; passEnv: string[]; account?: Record<string, string> };

/** What the SDK is told for a folder, on top of what every turn gets. */
export function folderOptions({ folder, full, instructions, session, passEnv, account = WITH_KEY }: Told): Record<string, any> {
  return {
    cwd: folder,
    systemPrompt: { type: "preset", preset: "claude_code", append: instructions },
    settingSources: ["user", "project", "local"],
    ...(full ? {} : { tools: LOOK }),
    disallowedTools: NEVER,
    // The mode Claude falls back to while SUBPROCESS_ENV_SCRUB is on, whatever is asked for. With
    // nobody to ask, what isn't allowed by name is refused.
    permissionMode: "default",
    settings: {
      permissions: {
        deny: [...denied(), ...brings(folder).shut],
        // Claude's own tools stay in the folder, whatever other folders the person's settings add.
        blockFileToolReadsOutsideWorkingDirectories: true,
        blockWritesOutsideWorkingDirectories: true,
        // For commands too. It turns away every loop, `cd` and one-liner, so not with full.
        ...(full ? {} : { blockReadsOutsideWorkingDirectories: true }),
      },
      ...(full ? { sandbox: SANDBOX } : {}),
      // The commands a skill runs as it opens. Its words still reach Claude without them.
      ...(full ? {} : { disableSkillShellExecution: true }),
      crossSessionInbound: "refuse",
      env: keep(passEnv, account),
    },
    ...(full ? { managedSettings: NO_WAY_ROUND } : {}),
    settingsDelivery: "initialize",
    maxTurns: 40,
    maxBudgetUsd: MAX_USD,
    ...(session ? { resume: session } : {}),
  };
}

/**
 * What holds the commands Claude runs with `full`, and everything they start. The paths in `denied`
 * are closed to them as well, by macOS, however a command asks. They write in the folder and the
 * temporary one, and reach only the sites the person's own Claude settings open.
 */
const SANDBOX = {
  enabled: true,
  // Without it there's no reply, and no command gets a second try outside it.
  failIfUnavailable: true,
  allowUnsandboxedCommands: false,
  filesystem: { disabled: false },
  // An app that's told what to do by a command isn't in the sandbox.
  allowAppleEvents: false,
};

/** The person's own Claude settings may name commands that skip the sandbox, or open closed paths again. Not from the phone. */
const NO_WAY_ROUND = { sandbox: { allowManagedExcludedCommandsOnly: true, filesystem: {
  allowManagedReadPathsOnly: true,
  // Not a key: the public list of who to trust on the web, which curl reads.
  allowRead: ["/etc/ssl/cert.pem", "/private/etc/ssl/cert.pem"],
} } };

/** What Claude may use without asking, besides Halfwild's own tools. A web page or another tool server needs the person's own rule. */
export const folderAllows = (folder: string, full: boolean) => [...brings(folder).opens, "WebSearch", ...(full ? ["Bash", "Edit(/**)"] : [])]; // Edit is every tool that writes

/** The tools Claude says it has that `look` never gave it: a setting on this Mac got in the way. */
export const tooMuch = (init: { tools?: string[]; permissionMode?: string }): string[] => [
  ...(init.tools ?? []).filter((name) => CHANGES.includes(name)),
  ...(["default", "dontAsk"].includes(init.permissionMode ?? "") ? [] : [`mode ${init.permissionMode}`]),
];

/**
 * The model the folder or the person chose for Claude, read from the same files Claude reads, the
 * nearest first. Halfwild names it, so the line that says who pays has the one that answers.
 */
export function folderModel(folder: string, person = process.env.HOME || homedir()): string | undefined {
  for (const path of [join(folder, ".claude", "settings.local.json"), join(folder, ".claude", "settings.json"), join(person, ".claude", "settings.json")]) {
    try {
      const { model } = JSON.parse(readFileSync(path, "utf8"));
      if (typeof model === "string" && model.trim()) return model.trim();
    } catch { /* none there, or it isn't JSON: Claude skips that one too */ }
  }
  return undefined;
}

// MARK: Web pages and tool servers

/**
 * Says no to a web page or another tool server that no saved rule allows. Claude asks for that
 * itself, but a skill in the folder can carry its own yes (`allowed-tools`), and so can a hook.
 * This no wins over both. `rules` are the ones Claude has now; when they can't be had, it's no.
 */
export function folderHooks(rules: () => Promise<Rule[] | undefined>) {
  const check = async (call: any) => {
    const { tool_name: tool, tool_input: input } = call;
    if (tool.startsWith(`mcp__${TOOL_SERVER}__`)) return {};
    if (allowedByRule((await rules().catch(() => undefined)) ?? [], tool, input)) return {};
    return { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: "This needs a rule in the person's own Claude settings, and there isn't one." } };
  };
  return { PreToolUse: [{ matcher: "WebFetch|mcp__.*", hooks: [check], timeout: 20, onFailure: "block" }] };
}
