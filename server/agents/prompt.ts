// The message as one text, for every agent that takes words: the conversation so far when there's
// no session to pick up, the message, what came with it, and what's true right now.
// CONTRACT.md section: Photos, files and voice (what the agent reads).

import { readFileSync } from "node:fs";
import type { Can, Turn, TurnFile } from "./agent.ts";

/** The line for a file this agent can't open: it gets the name, and says so. */
export function cantOpen(name: string, can: Pick<Can, "images" | "pdfs">): string {
  const opens = [can.images ? "pictures" : "", can.pdfs ? "PDFs" : "", "text files"].filter(Boolean);
  const list = opens.length > 1 ? `${opens.slice(0, -1).join(", ")} and ${opens.at(-1)}` : opens[0];
  return `They attached "${name}", a file you can't open here (only ${list} come through).`;
}

/** The words the phone read off photo `i`, when it found any. */
export function photoWords(turn: Turn, i: number): string {
  const { words } = turn.message.images[i];
  return words ? `Words the phone read off ${turn.message.images.length > 1 ? `photo ${i + 1}` : "the photo"}: ${words}` : "";
}

/** Each file as text: a text file's words, and the line above for one that can't be opened. */
export function fileWords(files: TurnFile[], can: Can): string[] {
  return files.flatMap((f) => {
    if (f.kind === "text") return [`The file "${f.name}":\n\n${readFileSync(f.path, "utf8")}`];
    if ((f.kind === "pdf" && can.pdfs) || (f.kind === "image" && can.images)) return [];
    return [cantOpen(f.name, can)];
  });
}

/**
 * Everything the agent needs in one text. With `resuming`, the agent already has the conversation,
 * so only the new message goes. `extra` is what came with it, already in words (fileWords).
 */
export function promptText(turn: Turn, { resuming = false, extra = [] as string[] } = {}): string {
  const past = resuming ? [] : turn.history.map((m) => `${m.role === "person" ? "Them" : "You"}: ${m.text}`);
  return [
    ...(past.length ? ["The conversation so far:", ...past, "Their new message:"] : []),
    turn.message.text, ...extra, ...turn.message.notes,
  ].filter(Boolean).join("\n\n");
}
