// Cards the model writes in its own words: a fenced `card` block, taken out of the text and sent
// on its own. CONTRACT.md section: Cards.
//
// Only the types in MODEL_CARDS are taken from the model's words. Something it read (a page, a
// file, an email) can put words in its mouth, and a card like `link` makes the phone fetch an
// address by itself, which could carry the person's private words out. Any other card comes from
// the server's own tools, like the to-do cards in todos.ts.

import { logError } from "./log.ts";

/** What the model is taught. A new type here needs its line in MODEL_CARDS too. */
export const CARD_RULES = `
You are talking with your person through a phone app. Write replies in short markdown.

When a short list of steps or things to do would help, add a card after your words, as a fenced block:

\`\`\`card
{"type": "checklist", "title": "A short title", "items": ["First thing", "Second thing"]}
\`\`\`

When you want them to pick between a few options, use:

\`\`\`card
{"type": "choice", "question": "Which one?", "options": ["One", "Two", "Three"]}
\`\`\`

At most one card per reply, and only when it earns its place. Never mention the card format.
In the conversation so far, a card of yours is a note in square brackets. Never write that note yourself: a card is always the block.`;

const words = (v: unknown): v is string => typeof v === "string" && v.trim() !== "";
const list = (v: unknown, min: number, max: number): v is string[] => Array.isArray(v) && v.length >= min && v.length <= max && v.every(words);

/** Each type the model may write: its fields and nothing else, or nothing when one is missing. */
const MODEL_CARDS: Record<string, (card: any) => object | undefined> = {
  checklist: ({ title, items }) => (words(title) && list(items, 1, 50) ? { type: "checklist", title, items } : undefined),
  choice: ({ question, options }) => (words(question) && list(options, 2, 5) ? { type: "choice", question, options } : undefined),
};

export const FENCE = /```card\s*([\s\S]*?)```/g;

/** The words the person should see: card fences removed, and a fence still being written held back. */
export function visible(raw: string): string {
  let text = raw.replace(FENCE, "");
  const open = text.indexOf("```card");
  if (open >= 0) text = text.slice(0, open);
  return text.trim();
}

/** The cards in the model's words. One it may not write, or that's malformed, is dropped, with a line in the log. */
export function cards(raw: string): object[] {
  const out: object[] = [];
  for (const match of raw.matchAll(FENCE)) {
    let card: any;
    try { card = JSON.parse(match[1]); } catch { logError("Dropped a card that isn't JSON."); continue; }
    const type = typeof card?.type === "string" ? card.type : "";
    // The thread's name comes the same way, and isn't a card (names.ts).
    if (type === "name") continue;
    const read = Object.hasOwn(MODEL_CARDS, type) ? MODEL_CARDS[type] : undefined;
    const kept = read?.(card);
    if (kept) out.push(kept);
    else logError(`Dropped a card of type "${type.replace(/[^\w-]/g, "").slice(0, 30)}": ${read ? "a required field is missing or not valid" : "the model may write only " + Object.keys(MODEL_CARDS).join(" and ")}.`);
  }
  return out;
}

const line = (text: unknown) => String(text ?? "").replace(/\s+/g, " ").trim();

/**
 * What a stored reply's cards held, for the agent to read later: "[a checklist, Camp: Tent, Stove]".
 * Never as the block it was written in, which a small model copies back. A to-do can be read with its
 * own tool, so its card is only there when the reply had no words (`alone`) and would come out empty.
 */
export function cardNotes(cards: Record<string, any>[], alone: boolean): string {
  return cards.flatMap((c) => {
    if (c.type === "checklist") return [`[a checklist, ${line(c.title)}: ${c.items.map(line).join(", ")}]`];
    if (c.type === "choice") return [`[asked: ${line(c.question)} ${c.options.map(line).join(", ")}]`];
    if (!alone) return [];
    return [String(c.type).startsWith("reminder") ? `[a to-do card: ${line(c.title ?? c.match)}]` : "[a card]"];
  }).join("\n");
}
