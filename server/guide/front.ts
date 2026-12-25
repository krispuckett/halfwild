// How the guide talks to whoever is there. Three ways, and the steps (journey.ts) don't know which:
//   screen.ts   a person at a terminal, with the animal at the top
//   Plain       a person at a terminal that can only print
//   Agent       nobody at the keyboard: a coding agent. It never asks. It does what it can, then
//               ends with one line of JSON that says what it needs next

import { ANYWHERE, bare, COMMAND, isTyped } from "./words.ts";

export type Question = {
  /** A short name for this moment, the same for a person and for a coding agent. */
  at: string;
  text: string[];
  prompt: string;
  /** Nothing shows as it's typed. */
  hidden?: boolean;
  /** What's kept on screen in place of a hidden answer. */
  shown?: (answer: string) => string;
  /** For a coding agent: the flag that answers it, and what it can be. */
  flag?: string;
  choices?: string[];
  /** What an empty answer means: "" when the question can simply be skipped. Left out when it needs an answer. */
  usual?: string;
  /** What was answered before, for a coding agent whose next command came without the flag. */
  before?: string;
  /** Only a person at this Mac can answer. `say` tells them how. */
  person?: { say: string; then?: string; wait?: number };
  /** More for a coding agent to pass on, like what a folder would start by itself. */
  more?: object;
};

export type Wait<T> = {
  at: string;
  text: string[];
  /** Who it's waiting for: the Mac (the animal flies) or the person (it sits). */
  for: "mac" | "person";
  /** Asked over and over. Anything but undefined ends the wait. */
  look: () => Promise<T | undefined>;
  /** A line that changes while it waits. */
  line?: () => string;
  /** Milliseconds between looks. */
  every?: number;
  /** Keys that end the wait with an answer: "" is Return. */
  keys?: Record<string, T>;
  /** With no keyboard, seconds until it's worth asking again. */
  again?: number;
};

export interface Front {
  readonly keyboard: boolean;
  /** One short thing that's now true. It leads the next page. */
  tell(line: string): void;
  ask(q: Question): Promise<string>;
  wait<T>(w: Wait<T>): Promise<T>;
  /** These answers are kept in a file now, so a coding agent needn't pass them again. */
  settled(...flags: string[]): void;
  /** The last page. The words stay on screen. */
  end(text: string[], glad?: boolean): Promise<void>;
  /** Whether a page with this many rows and columns shows whole. Left out: it does. */
  fits?(rows: number, columns: number): boolean;
  /** What a coding agent's command answered already with this flag. The next command has it too. */
  given?(flag: string): string | undefined;
  /** Puts the terminal back as it was. Safe to call twice. */
  close(last?: string): void;
}

/** A flag's value as it's typed in a command: in quotes when it holds anything the shell would read. */
const inCommand = (value: string, bare = value) => (/^[\w./:@-]+$/.test(bare) ? value : `"${value.replace(/["\\$`]/g, "\\$&")}"`);

/** Flags with nothing after them. */
export const BARE = new Set(["hello"]);

/** What a coding agent gets when the guide can't go on alone. */
export type Need = {
  at: string;
  /** null: it's all done. "fix": something is broken, and the words say what. */
  needs: "person" | "answer" | "time" | "fix" | null;
  say: string;
  choices?: string[];
  wait?: number;
  then: string | null;
  [more: string]: unknown;
};
export const EXIT = { fix: 1, person: 10, answer: 11, time: 12 } as const;

/** Moments where nothing the person taps would help: something has to be mended first. */
const BROKEN = new Set(["build", "server", "simulator", "unknown", "error", "config", "flag"]);

/** Ends the run: the guide can't go on. The words are for the person. */
export class Stopped extends Error {
  text: string[];
  at: string;
  then?: string;
  constructor(at: string, text: string[], then?: string) { super(bare(text.join(" "))); this.at = at; this.text = text; this.then = then; }
}
/** Ends the run for a coding agent, with what it needs. */
export class Needed extends Error {
  need: Need;
  constructor(need: Need) { super(need.say); this.need = need; }
}

/** Between two looks. The tests make it short with HALFWILD_PACE. */
export const pace = (ms = 1000) => Math.min(ms, Number(process.env.HALFWILD_PACE) || ms);
export const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/** A page's words as a few sentences: the blank lines, the list's spaces and which key to press go. */
export const spoken = (text: string[]) => text.filter((l) => !isTyped(l)).map((l) => bare(l).trim().replace(/^(\d+)\s{2,}/, "$1. ")).filter(Boolean).join("\n");

// MARK: Nobody at the keyboard

export class Agent implements Front {
  readonly keyboard = false;
  private told: string[] = [];
  private answers: Map<string, string>;
  private until: number;
  /** Flags this run was given that no file remembers yet, so the next command has them too. */
  private carry = new Map<string, string>();
  private out: (line: string) => void;
  /** The command this run is, after ./halfwild, so the next one is the same: "agent", or nothing for the guide itself. */
  private verb: string;

  constructor(answers: Map<string, string>, until: number, out: (line: string) => void, verb = "") {
    this.verb = verb;
    this.answers = answers;
    this.until = until;
    this.out = out;
  }

  private command(more = "") {
    const flags = [...this.carry].map(([flag, value]) => (value === "yes" && BARE.has(flag) ? `--${flag}` : `--${flag} ${inCommand(value)}`));
    return [COMMAND, this.verb, ...flags, more].filter(Boolean).join(" ");
  }
  /** From here on, the next command is this one. */
  as(verb: string) { this.verb = verb; }
  /** "pass-" stands for every flag that begins with it. */
  settled(...flags: string[]) { for (const f of this.carry.keys()) if (flags.some((s) => (s.endsWith("-") ? f.startsWith(s) : f === s))) this.carry.delete(f); }
  private say(text: string[]) { return spoken([...this.told, ...text]); }

  tell(line: string) { this.told.push(line); }
  given(flag: string) { const value = this.answers.get(flag); if (value) this.carry.set(flag, value); return value; }

  async ask(q: Question): Promise<string> {
    const given = q.flag && (this.answers.get(q.flag) ?? q.before);
    if (given !== undefined && (given !== "" || q.usual !== undefined)) {
      this.answers.delete(q.flag!); // a second time means it wasn't a good answer
      this.carry.set(q.flag!, given);
      return given;
    }
    // It wasn't a good answer, so it isn't passed on.
    if (q.flag) this.carry.delete(q.flag);
    if (q.person) {
      throw new Needed({ at: q.at, needs: "person", say: this.say([...q.text, q.person.say]), wait: q.person.wait ?? 60, then: q.person.then ?? this.command() });
    }
    throw new Needed({
      at: q.at, needs: "answer", say: this.say([...q.text, ...(q.usual === undefined ? [] : [q.usual ? `Or leave it as ${q.usual}.` : "You can skip this."])]), ...(q.usual === undefined ? {} : { usual: q.usual }), ...(q.choices ? { choices: q.choices } : {}), ...q.more,
      then: this.command(q.flag && BARE.has(q.flag) ? `--${q.flag}` : q.flag && `--${q.flag} ${q.choices ? inCommand(`<${q.choices.join("|")}>`, q.choices.join("")) : '"<their answer>"'}`),
    });
  }

  async wait<T>(w: Wait<T>): Promise<T> {
    // A person takes longer than one command may, so it looks twice and hands back.
    const until = w.for === "person" ? Math.min(this.until, Date.now() + 3000) : this.until;
    for (;;) {
      const found = await w.look();
      if (found !== undefined) return found;
      if (Date.now() >= until) {
        throw new Needed({
          at: w.at, needs: w.for === "person" ? "person" : "time", say: this.say([...w.text, ...(w.line ? [w.line()] : [])]),
          wait: w.again ?? (w.for === "person" ? 30 : 15), then: this.command(),
        });
      }
      await sleep(pace(Math.min(w.every ?? 1000, 1000)));
    }
  }

  async end(text: string[]) { this.finish({ at: "done", needs: null, say: this.say(text), then: null }); }
  /** The one line of JSON. */
  finish(need: Need) { this.out(JSON.stringify(need)); }
  /** One step took longer than a command may. It's asked again from the start of that step. */
  late(): Need { return { at: "slow", needs: "time", say: this.say(["This is taking longer than usual. It's still going."]), wait: 15, then: this.command() }; }
  /** A stop's words as a need. */
  stopped(stop: Stopped): Need {
    // To open the folder in a coding agent is for someone who isn't in one.
    const say = this.say(stop.text.map((l) => l.replace(/ If it fails again, open this folder in Claude Code or Codex and say: .*/, "")));
    return { at: stop.at, ...(BROKEN.has(stop.at) ? { needs: "fix" as const, say } : { needs: "person" as const, say, wait: 60 }), then: stop.then ?? this.command() };
  }
  close() {}
}

// MARK: A terminal that only prints

export class Plain implements Front {
  readonly keyboard = true;
  private input: NodeJS.ReadStream;
  private out: (s: string) => void;
  private lines: string[] = [];
  private held = "";
  private wake?: () => void;
  private ended = false;
  private fresh = true;
  private raw = false;

  constructor(input: NodeJS.ReadStream, out: (s: string) => void) {
    this.input = input;
    this.out = out;
    input.setEncoding("utf8");
    input.on("data", (chunk: string) => {
      // While a key is typed nothing else looks after these two.
      if (this.raw && /[\x03\x04]/.test(chunk)) { process.kill(process.pid, "SIGINT"); return; }
      this.held += chunk;
      if (this.raw) while (/[^\x7f]\x7f/.test(this.held)) this.held = this.held.replace(/[^\x7f]\x7f/, "");
      const parts = this.held.split(/\r\n|\r|\n/);
      this.held = parts.pop()!;
      this.lines.push(...parts);
      this.wake?.();
    });
    input.on("end", () => { if (this.held) this.lines.push(this.held); this.ended = true; this.wake?.(); });
  }

  private print(text: string[]) {
    this.out((this.fresh ? "" : "\n") + text.map((l) => bare(l) + "\n").join(""));
    this.fresh = false;
  }

  tell(line: string) { this.print([line]); }
  settled() {}

  async ask(q: Question): Promise<string> {
    this.print([...q.text]);
    this.out(`${q.prompt} `);
    this.raw = Boolean(q.hidden && this.input.isTTY);
    if (this.raw) this.input.setRawMode(true);
    while (!this.lines.length) {
      if (this.ended) throw new Stopped(q.at, ["Nothing more was typed, so it stopped here.", `Run ${ANYWHERE} and it picks up where it left off.`]);
      await new Promise<void>((r) => (this.wake = r));
    }
    if (this.raw) this.input.setRawMode(false);
    this.raw = false;
    const answer = this.lines.shift()!.replace(/\x1b\[20[01]~/g, "");
    // What was typed already shows, except when it was hidden or came through a pipe.
    if (q.hidden) this.out(`${q.shown?.(answer.trim()) ?? ""}\n`);
    else if (!this.input.isTTY) this.out(`${answer}\n`);
    return answer.trim();
  }

  async wait<T>(w: Wait<T>): Promise<T> {
    this.print(w.text);
    let shown = "";
    let last = Date.now();
    for (;;) {
      const found = await w.look();
      if (found !== undefined) return found;
      if (w.keys && this.lines.length && this.lines[0].trim().toLowerCase() in w.keys) return w.keys[this.lines.shift()!.trim().toLowerCase()];
      const line = w.line?.() ?? "";
      if (line && line !== shown && (!shown || Date.now() - last > 30_000)) { this.out(bare(line) + "\n"); shown = line; last = Date.now(); }
      await sleep(pace(w.every));
    }
  }

  async end(text: string[]) { this.print(text); }
  close(last?: string) { if (this.raw) this.input.setRawMode(false); if (last) this.print([last]); this.input.pause(); }
}
