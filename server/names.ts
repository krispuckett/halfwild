// What a thread is called until the person names it: the first words they wrote, then the agent's
// own name for it, if its first reply brings a good one. A name the person typed always stays.
// CONTRACT.md section: Threads (how the starter names one).
//
// The agent isn't asked twice and nothing extra is billed: the name comes as a fenced `card` block
// at the end of a reply it was writing anyway. The block never reaches the phone.

import { FENCE } from "./cards.ts";
import { cut, plainWords } from "./store.ts";

const WORDS = 6;
const LONGEST = 40;

/** What the agent is told while its thread could use a name. */
export const NAME_NOTE = `This thread has no name yet. Write your reply as you would anyway, then end it with a name for the thread, two to four words from its subject, in one last block:

\`\`\`card
{"type": "name", "name": "Two to four words"}
\`\`\`

The block is taken out before they see it, and it doesn't count as your card. Never mention it.`;

/** The example above sent back, and names that say nothing. */
const NOT_NAMES = /^(two to four words|(a |the )?(new )?(thread|chat|conversation|name|title)|untitled)$/i;

/** Said when a name was all that came, so the first message in a thread never fails over it. */
export const ONLY_A_NAME = "All I sent back was a name for this thread. Ask me again.";

/** One line of plain words, with nothing in it that could turn the text around it. */
const plain = (text: string) => plainWords(text.replace(/[\u202a-\u202e\u2066-\u2069]/g, "").replace(/[\u0000-\u001f\u007f]/g, " "));

/** Loose marks off both ends, and a capital first unless the word has its own (iPhone). Nothing when no letter or number is left. */
function finish(words: string): string | undefined {
  const name = words.replace(/^["'“”‘’([{\s]+|["'“”‘’)\]}\s.,;:!?…。、！？-]+$/g, "");
  if (!/[\p{L}\p{N}]/u.test(name)) return undefined;
  return /^\p{Ll}[^\p{Lu}]*(\s|$)/u.test(name) ? name[0].toUpperCase() + name.slice(1) : name;
}

/** Small words a name shouldn't end on when it was cut there. */
const LOOSE = new Set("a an and are at but by for from if in is my of on or our so that the this to was with your".split(" "));

/** How a message to someone opens: a greeting, with the agent's name or "there", or the name by itself. */
const greeting = (name: string) => {
  const called = name.trim().replace(/[\\^$.*+?()[\]{}|/]/g, "\\$&") || "there";
  return new RegExp(`^((hi|hey|hello)(,? (${called}|there))?([\\s,.!]+|$)|${called},\\s*)`, "iu");
};

/** How asking often begins, which says nothing about what's asked. */
const ASKING = /^(please |(can|could|would|will) you |help me (to )?)+(?=\S)/i;

/** The end of a sentence: its mark, but not the dot after a short word like Dr. In Chinese and Japanese the mark has its own shapes. */
const ENDS = /([?!:;]|[\p{L}\p{N}]{3}\.)$/u;
const ENDS_WIDE = /[。！？]$/;

/**
 * A thread's name from the person's first message: up to six words, and no more than its first
 * sentence. A greeting to the agent (`name`) is left off, unless it's all they said. Nothing without words.
 */
export function firstWords(text: string, name = ""): string | undefined {
  // A link is named by its site, and a mark by itself (a list's dash) is no word.
  const said = plain(text.replace(/\bhttps?:\/\/(?:www\.)?([^\s/?#]+)\S*/gi, "$1").replace(/[。！？]+/g, "$& "))
    .split(" ").filter((word) => /[\p{L}\p{N}]/u.test(word)).join(" ");
  const words = (said.replace(greeting(name), "") || said).replace(ASKING, "").split(" ").filter(Boolean);
  const first: string[] = [];
  let ended = false;
  for (const word of words) {
    if (first.length === WORDS || [...first, word].join(" ").length > LONGEST) break;
    first.push(word);
    ended = ENDS_WIDE.test(word) ? first.join("").length > 6 : first.length > 2 && ENDS.test(word);
    if (ended) break;
  }
  // One long word, or a language that doesn't put spaces between them.
  if (!first.length && words.length) first.push(cut(words[0], LONGEST));
  if (!ended && first.length < words.length) while (first.length > 2 && LOOSE.has(first.at(-1)!.toLowerCase())) first.pop();
  return finish(first.join(" "));
}

/** The name block in a reply. `name` is left out when it isn't a good one. Nothing at all when there's no block. */
export function nameIn(raw: string): { name?: string } | undefined {
  let found: { name?: string } | undefined;
  for (const [, inside] of raw.matchAll(FENCE)) {
    let block: any;
    try { block = JSON.parse(inside); } catch { continue; }
    if (block?.type !== "name") continue;
    found ??= {};
    const name = typeof block.name === "string" ? finish(plain(block.name)) : undefined;
    if (name && !NOT_NAMES.test(name) && name.split(" ").length <= WORDS && name.length <= LONGEST) return { name };
  }
  return found;
}
