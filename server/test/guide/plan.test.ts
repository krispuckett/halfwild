// What the guide and the doctor say about the Claude Code or Codex on someone's Mac, and what a plan covers.
//   node --no-warnings --test test/guide/plan.test.ts
import { temp } from "../helpers.ts";
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { Code, Variant } from "../../agents/agent.ts";
import { mac } from "../../mac.ts";
import { planFix, planLimits } from "../../guide/plan.ts";

const plan = { id: "claude", auth: "plan" } as const;

test("before the first reply, a model that some plans bill for is named", () => {
  const folder = temp("halfwild garden");
  mkdirSync(join(folder, ".claude"));
  assert.equal(planLimits({ ...plan, folder }).length, 2);
  writeFileSync(join(folder, ".claude", "settings.json"), JSON.stringify({ model: "claude-fable-5-2" }));
  assert.equal(planLimits({ ...plan, folder })[2], "Your Claude settings pick claude-fable-5-2, which some plans bill to usage credits, so this uses sonnet.");
  assert.equal(planLimits({ ...plan, folder, model: "fable" })[2], `Some plans bill fable to usage credits from the first reply. To pick another, stop here and run ${mac.command} setup --model sonnet`);
  assert.equal(planLimits({ ...plan, model: "opus" }).length, 2);
});

test("each thing that's wrong with Claude has its own words and its own next step", () => {
  const says = (code: Code, variant?: Variant, detail?: string) => planFix({ ok: false, code, variant, detail }).join(" ");
  assert.equal(says("auth", "on_hold"), "Your Claude account is on hold. See why, or appeal, here: https://claude.ai/restricted");
  assert.equal(says("auth", "enterprise"), `Claude Code on this Mac is signed in with an Enterprise plan, and many of those bill for each reply. Sign in with a Pro, Max, Ultra or Team plan. Or, to use an API key: ${mac.command} agent`);
  assert.equal(says("unsafe", "unreadable", "/Users/sam/.claude/settings.json"), "A settings file for Claude can't be read, so Claude wasn't started. Its JSON has a mistake in it. Fix it, or take the file away: /Users/sam/.claude/settings.json");
  assert.equal(says("unsafe", "account", "/x/settings.json sets apiKeyHelper"), "Claude's settings point it at another account or address, so it wasn't started. Take that out: /x/settings.json sets apiKeyHelper");
  assert.equal(says("unknown", "no_answer"), "The Claude Code on this Mac didn't answer. It may be busy, or updating itself. Wait a minute");
  assert.equal(says("auth", "org_off"), `Your organization has turned off Claude Code for its plan. Ask its admin to turn it on. To use an API key instead: ${mac.command} agent`);
});

test("the command to type fits how Claude Code got here, and where the shell keeps its sign-in", () => {
  const root = temp("halfwild mac"), before = { ...process.env };
  const put = (path: string) => { mkdirSync(join(root, path, ".."), { recursive: true }); writeFileSync(join(root, path), "#!/bin/sh\n", { mode: 0o755 }); return join(root, path); };
  const how = (variant: Variant) => planFix({ ok: false, code: variant === "old" ? "not_installed" : "auth", variant })[1];
  try {
    mkdirSync(join(root, "bin"));
    process.env.PATH = join(root, "bin");
    delete process.env.CLAUDE_CONFIG_DIR;
    for (const [cask, words] of [["claude-code", "brew upgrade claude-code"], ["claude-code@latest", "brew upgrade claude-code@latest"], ["", "claude update"]]) {
      rmSync(join(root, "bin", "claude"), { force: true });
      symlinkSync(put(cask ? `Caskroom/${cask}/2.1.200/claude` : "lib/claude"), join(root, "bin", "claude"));
      assert.ok(how("old").endsWith(`: ${words}`), how("old"));
    }
    assert.ok(how("signed_out").endsWith(": claude auth login"));
    process.env.CLAUDE_CONFIG_DIR = "/somewhere/else";
    assert.equal(how("signed_out"), "Your shell has CLAUDE_CONFIG_DIR set, and Halfwild looks only in the usual place. Sign in there with your Claude plan. Type this in Terminal, and press Return: env -u CLAUDE_CONFIG_DIR claude auth login");
    assert.ok(how("expired").endsWith(": env -u CLAUDE_CONFIG_DIR claude auth login"));
  } finally { process.env.PATH = before.PATH; if (before.CLAUDE_CONFIG_DIR) process.env.CLAUDE_CONFIG_DIR = before.CLAUDE_CONFIG_DIR; else delete process.env.CLAUDE_CONFIG_DIR; }
});

test("each thing that's wrong with Codex has its own words, and a command that fits how it got here", () => {
  const chatgpt = { id: "codex", auth: "chatgpt" } as const, root = temp("halfwild mac"), before = { ...process.env };
  const says = (code: Code, variant?: Variant, detail?: string) => planFix({ ok: false, code, variant, detail }, chatgpt).join(" ");
  try {
    mkdirSync(join(root, "bin"));
    process.env.PATH = join(root, "bin");
    delete process.env.CODEX_HOME;
    assert.match(says("not_installed"), /^Codex isn't on this Mac\. .* sign in to it with ChatGPT: https:\/\/learn\.chatgpt\.com\/docs\/cli$/);
    assert.match(says("auth", "signed_out"), /signed out\. Sign in with ChatGPT\. .*: codex login$/);
    assert.match(says("auth", "expired"), /has run out\. .*: codex login$/);
    assert.match(says("auth", "billed"), /each reply would be billed\. .* pick ChatGPT\. .*: codex login$/);
    assert.match(says("auth", "enterprise"), /a work or school plan, .* like Plus or Pro\. .*: codex login$/);
    assert.match(says("unsafe", "account", "openai_base_url as proxy.example"), /another account or address, .* What it said: openai_base_url as proxy\.example$/);
    assert.match(says("unsafe", undefined, "it may ask to go further"), /can't be kept to what you allowed here, .* What it said: it may ask to go further$/);
    process.env.CODEX_HOME = "/somewhere/else";
    assert.match(says("auth", "expired"), /CODEX_HOME set, and Halfwild looks only in ~\/\.codex\. .*: env -u CODEX_HOME codex login$/);
    for (const [path, words] of [["Caskroom/codex/0.160.0/codex", "brew upgrade --cask codex"], ["lib/node_modules/@openai/codex/bin/codex.js", "npm install -g @openai/codex@latest"], ["lib/codex", "curl -fsSL https://chatgpt.com/codex/install.sh | sh"]]) {
      const to = join(root, path);
      mkdirSync(join(to, ".."), { recursive: true });
      writeFileSync(to, "#!/bin/sh\n", { mode: 0o755 });
      rmSync(join(root, "bin", "codex"), { force: true });
      symlinkSync(to, join(root, "bin", "codex"));
      assert.ok(says("not_installed", "old").endsWith(`: ${words}`), says("not_installed", "old"));
    }
  } finally { process.env.PATH = before.PATH; if (before.CODEX_HOME) process.env.CODEX_HOME = before.CODEX_HOME; else delete process.env.CODEX_HOME; }
  assert.deepEqual(planLimits(chatgpt).length, 2);
});
