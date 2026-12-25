// When a reply asks for a push: nobody was watching it land, or it was typed into a notification.
import { test } from "node:test";
import assert from "node:assert/strict";
import { copyFileSync } from "node:fs";
import { join } from "node:path";
import { serverDir, temp } from "./helpers.ts";

const home = temp("halfwild push");
copyFileSync(join(serverDir, "persona.example.md"), join(home, "persona.md"));
process.env.HALFWILD_HOME = home;
process.env.HALFWILD_PACE = "25";
const { Store } = await import("../store.ts");
const { Turns } = await import("../turn.ts");
const { nextStep, noticeWords, replyPayload } = await import("../apns.ts");

const config = { name: "Halfwild", model: "fake", port: 0 };

test("a reply carries whether anyone watched it land, and whether it came from a notification", async () => {
  const replies: any[] = [];
  const turns = new Turns(new Store(join(home, "data.db"), "Halfwild"), config, (r) => { replies.push(r); });
  let open = true;
  await turns.send("messages", { text: "hi", clientId: "push-0001" }, { emit: () => {}, connected: () => open });
  await turns.send("messages", { text: "hi", clientId: "push-0002", fromNotification: true }, { emit: () => {}, connected: () => open });
  await turns.send("messages", { text: "slow", clientId: "push-0003" }, { emit: (e) => { if (e === "delta") open = false; }, connected: () => open });
  await new Promise((r) => setTimeout(r, 20));
  assert.deepEqual(replies.map((r) => [r.watched, r.fromNotification]), [[true, false], [true, true], [false, false]]);
  assert.ok(replies.every((r) => r.id.startsWith("m_") && r.threadId === "messages"));
});

test("the reply push carries the thread and the reply's messageId", () => {
  const payload: any = replyPayload("Halfwild", "messages", "**It opens at 8.**\n\nMore at [the site](https://example.com/hours).", "m_51c3");
  assert.equal(payload.messageId, "m_51c3");
  assert.equal(payload.threadId, "messages");
  assert.equal(payload.aps.category, "AGENT_REPLY");
  assert.equal(payload.aps.alert.body, "It opens at 8. More at the site.");
});

test("a test push Apple refuses says what to do next", () => {
  const config = { keyFile: "AuthKey_A.p8", keyId: "A", teamId: "T", bundleId: "com.sam.robin.agent" };
  const say = (status: number, reason?: string, more = {}) => nextStep({ status, reason }, { ...config, ...more }, "~/halfwild/halfwild");
  assert.equal(say(0), "Check this Mac's internet connection, then send it again.");
  assert.match(say(400, "BadDeviceToken"), /^Open the app on that phone, then send it again\. If the app came from TestFlight or the App Store, .* setup --apns <path to the \.p8 file> --production$/);
  assert.match(say(410, "Unregistered", { production: true }), /If the app came from Xcode, .*file> --production no$/, "setup keeps what the last key was for until it's told");
  assert.match(say(403, "BadEnvironmentKeyIdInToken"), /^This key doesn't work for apps from Xcode\. Make one for both/);
  assert.match(say(400, "DeviceTokenNotForTopic"), /app id com\.sam\.robin\.agent/);
  assert.match(say(403, "InvalidProviderToken"), /^The key, its id and the team don't belong together\. Add it again: ~\/halfwild\/halfwild setup --apns/);
  assert.equal(say(503), "Send it again in a minute.");
});

test("a reply that was only a card still says something in its push", () => {
  const payload: any = replyPayload("Halfwild", "messages", "", "m_51c3");
  assert.equal(payload.aps.alert.body, "Sent you a card.");
});

test("a list in a notification reads as a sentence, with no dashes run into its words", () => {
  const says = (markdown: string, words: string) => assert.equal(noticeWords(markdown), words);
  says("Yes, a quick swap:\n\n- 1 cup of milk\n- 1 tablespoon of lemon juice\n\nStir them together.", "Yes, a quick swap: 1 cup of milk, 1 tablespoon of lemon juice. Stir them together.");
  says("1. **Mix**\n   - flour\n   - water\n2. Rest it\n3. Bake", "1. Mix: flour, water. 2. Rest it, 3. Bake.");
  says("1. The walk. Go early.\n2. The market?\n", "1. The walk. Go early. 2. The market?");
  says("- [x] Tent\n- [ ] **Stove.**\n- Bags,\n  the warm ones\n", "Tent, Stove. Bags, the warm ones.");
  says("It's 5 - 3 today.\n-4 at night\n\n---\n* one\r\n* two\r\n", "It's 5 - 3 today. -4 at night one, two.");
  says("1. Run it:\n   ```sh\n   - x\n   ```\n2. Done\n", "1. Run it: - x, 2. Done.");
  says("- a\n```card\n- b\n```", "a.");
  says("", "");
});

test("a notification takes out the marks and keeps the signs that are part of the words", () => {
  const says = (markdown: string, words: string) => assert.equal(noticeWords(markdown), words);
  says("Set `max_retries` in **my_config.py**, then _run it_.", "Set max_retries in my_config.py, then run it.");
  says("## C# or F#?\n\nC# it is. See issue #12.", "C# or F#? C# it is. See issue #12.");
  says("## Closed ##\n#garden is a tag", "Closed #garden is a tag");
  says("It takes ~20 minutes, ~~not 40~~ if 5 > 3.", "It takes ~20 minutes, not 40 if 5 > 3.");
  says("> Quoted _words_\n> go on", "Quoted words go on");
  says("```py\n# a note\ndef __init__(self, *args): return a_b\n```", "# a note def __init__(self, *args): return a_b");
  says("Use `[a](b)` or \\*this\\*.", "Use [a](b) or *this*.");
  says("A ***loud*** [link_name](https://example.com/a_b_c) and __bold__.", "A loud link_name and bold.");
  says("Go to https://example.com/a_b_c_d and _private stays", "Go to https://example.com/a_b_c_d and _private stays");
  says("- `a_b`\n- C#\n", "a_b, C#.");
  says("1. Run:\n   ```sh\n   echo hi!\n   ```\n2. Done", "1. Run: echo hi! 2. Done.");
});

test("a reply that's code or a table goes as its words, without what frames them", () => {
  const body = (markdown: string) => (replyPayload("Halfwild", "messages", markdown) as any).aps.alert.body;
  assert.equal(body("```js\nlet x = 1;\n```"), "let x = 1;");
  assert.equal(body("Run this:\n\n  ~~~sh\n  npm test | tail\n  ~~~"), "Run this: npm test | tail");
  assert.equal(body("```ls -la```"), "ls -la", "fenced on one line, it's all words");
  assert.equal(body("| Day | Plan |\n| :-- | --- |\n| Mon | **Rest** |"), "Day, Plan. Mon, Rest.");
  assert.equal(body("One\n\n---\n\n- Two"), "One Two.");
  assert.equal(body('Here.\n```card\n{"type":"checklist","title":"x","items":["y"]}\n```'), "Here.");
});

test("a long reply is cut between characters, and the push stays under Apple's 4 KB", () => {
  const body = (words: string) => {
    const payload: any = replyPayload("Halfwild", "messages", words, "m_51c3", 3);
    assert.ok(Buffer.byteLength(JSON.stringify(payload)) < 4096);
    return payload.aps.alert.body as string;
  };
  assert.equal(body("a".repeat(501)), "a".repeat(497) + "...");
  assert.equal(body("a".repeat(500)), "a".repeat(500));
  // The emoji sits right where the words are cut, and used to be cut in half.
  assert.equal(body("a".repeat(496) + "\u{1F33D}".repeat(9)), "a".repeat(496) + "\u{1F33D}...");
  assert.equal(body("\u{1F33D}".repeat(499)), "\u{1F33D}".repeat(499), "counted as a person counts them");
  assert.equal(body("市".repeat(600)), "市".repeat(497) + "...");
  const family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}"; // 25 bytes
  assert.equal(body(family.repeat(180)), family.repeat(79) + "...", "as many whole ones as there's room for");
});
