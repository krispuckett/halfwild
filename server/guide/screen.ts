// A person at a terminal. Each question or wait is a page: the animal at the top, the words under
// it, and the line being typed. Turning a page puts the old page's words, and only its words, into
// the terminal's history, so scrolling back reads as plain text with no pictures in it.
//
// Nothing flickers, because nothing is cleared and drawn again: what should be on screen is
// compared with what is, and only the difference is written, in one go. The window's own state (the
// cursor, pasting, typed letters showing) is put back however the program ends.

import { Animal, NARROWEST, ROWS, type Cell } from "./animals/animal.ts";
import { pace, sleep, type Front, type Question, type Wait } from "./front.ts";
import { ANYWHERE, inked, isPaper, warn, width, wrap } from "./words.ts";

const WIDEST = 78;
const MARGIN = "  ";
const START = "\x1b[?2026h\x1b[?25l"; // hold the picture still while it changes, and hide the cursor
const DONE = "\x1b[?2026l";
const RESTORE = "\x1b[?2026l\x1b[?2004l\x1b[0m\x1b[?25h";
/** After a wait this long, a sound says the person is needed. */
const FAR_AWAY = 20_000;

export type Terminal = {
  input: NodeJS.ReadStream;
  output: NodeJS.WriteStream;
  color: boolean;
  /** The animal is drawn at all, and it moves. */
  animal: boolean;
  moves: boolean;
  /** Makes the sound that calls someone back. */
  sound?: () => void;
  random?: () => number;
};

/** Whether this terminal shows a picture in true color (or, with NO_COLOR, its shape). */
export function canDraw(env: NodeJS.ProcessEnv, macOS: number): boolean {
  if (env.CI || env.TERM === "dumb" || env.HALFWILD_ANIMAL === "off") return false;
  if (env.NO_COLOR || /^(truecolor|24bit)$/i.test(env.COLORTERM ?? "")) return true;
  if (env.TMUX) return false; // it may not pass true color on
  if (env.TERM_PROGRAM === "Apple_Terminal") return macOS >= 26;
  return ["iTerm.app", "WezTerm", "ghostty", "vscode"].includes(env.TERM_PROGRAM ?? "") || /kitty|ghostty|alacritty/.test(env.TERM ?? "");
}

type Typing = { label: string; value: string; at: number; hidden: boolean };

export class Screen implements Front {
  readonly keyboard = true;
  private t: Terminal;
  private animal?: Animal;
  private text: string[] = [];     // this page's words, before wrapping
  private live = "";               // the line that changes while waiting
  private typing?: Typing;
  private told: string[] = [];     // what's true since the last page
  private have: string[] = [];     // what each row of the window shows
  private cells: Cell[][] = [];    // what the animal's rows show
  private opened = false;
  private closed = false;
  private timer?: NodeJS.Timeout;
  private onKey?: (key: string) => void;
  private ending = false;          // the last page leaves a row for the prompt
  private left = 0;                // when the last wait began

  constructor(t: Terminal) {
    this.t = t;
    if (t.animal) this.animal = new Animal(this.cols, t.random);
  }

  private get cols() { return this.t.output.columns || 80; }
  private get rows() { return this.t.output.rows || 24; }

  // MARK: What should be on screen

  private get widest() { return Math.max(8, Math.min(this.cols - MARGIN.length - 1, WIDEST)); }

  private words(): string[] {
    const max = this.widest;
    return [...this.text, ...(this.live ? ["", this.live] : [])].flatMap((l) => (l ? wrap(l, max).map((r) => MARGIN + r) : [""]));
  }

  /** The prompt, wrapped like the page, with the line being typed after its last word. A long one keeps the cursor's end in view. */
  private entry(): { rows: string[]; column: number } | undefined {
    if (!this.typing) return undefined;
    const { label, value, at, hidden } = this.typing;
    const above = wrap(label, this.widest).map((r) => MARGIN + r);
    // With no room left after it, typing starts on a row of its own.
    if (this.cols - width(above.at(-1)!) < 12) above.push(" ");
    const front = `${above.pop()} `;
    const letters = [...(hidden ? "•".repeat(Math.min(value.length, 12)) : value)];
    const cursor = hidden ? letters.length : at;
    const room = Math.max(8, this.cols - width(front) - 2);
    let from = 0;
    while (width(letters.slice(from, cursor).join("")) > room) from++;
    let row = letters.slice(from).join("");
    while (width(row) > room) row = [...row].slice(0, -1).join("");
    return { rows: [...above, front + row], column: width(front) + width(letters.slice(from, cursor).join("")) + 1 };
  }

  fits(rows: number, columns: number) { return rows <= this.rows && columns + MARGIN.length < this.cols; }

  /** The page as rows of text, whether the animal fits over it, and where the cursor goes. */
  private layout() {
    const entry = this.entry();
    let body = [...this.words(), ...(entry ? ["", ...entry.rows] : [])];
    const fits = Boolean(this.animal) && this.cols >= NARROWEST && body.length + ROWS <= this.rows;
    // A window too short for the words loses the blank rows first, then the oldest words.
    if (body.length > this.rows) body = body.filter((r) => r);
    if (body.length > this.rows) body = body.slice(-this.rows);
    // A blank row under the animal, when there's one to spare.
    const top = !fits ? 0 : body.length + ROWS + 1 + (this.ending ? 1 : 0) <= this.rows ? ROWS + 1 : ROWS;
    return { body, fits, top, cursor: entry && { row: top + body.length, column: entry.column } };
  }

  // MARK: Writing only what changed

  private at = (row: number, column = 1) => `\x1b[${row};${column}H`;
  private write(s: string) { if (s && !this.closed) this.t.output.write(s); }

  private paint(before = "") {
    const { body, fits, top, cursor } = this.layout();
    let out = before;
    if (fits) out += this.drawAnimal(); else this.cells = [];
    for (let r = fits ? ROWS : 0; r < this.rows; r++) {
      const want = body[r - top] ?? "";
      if (this.have[r] === want) continue;
      out += `${this.at(r + 1)}${inked(want, this.t.color)}\x1b[0m\x1b[K`;
      this.have[r] = want;
    }
    if (fits) for (let r = 0; r < ROWS; r++) this.have[r] = "\u0000"; // the animal's own
    this.write(out && `${START}${out}${cursor ? `${this.at(cursor.row, cursor.column)}\x1b[?25h` : ""}${DONE}`);
    if (!out && cursor) this.write(this.at(cursor.row, cursor.column));
  }

  /** The animal's cells that changed, side by side ones together. */
  private drawAnimal(): string {
    const want = this.animal!.cells();
    let out = "";
    want.forEach((row, r) => {
      if (!this.cells[r] && this.have[r] !== "") out += `${this.at(r + 1)}\x1b[0m\x1b[K`;
      let gap = true;
      row.forEach((cell, c) => {
        const was = this.cells[r]?.[c] ?? { top: "", bottom: "" };
        if (cell.top === was.top && cell.bottom === was.bottom) { gap = true; return; }
        if (gap) out += this.at(r + 1, c + 1);
        gap = false;
        out += this.animal!.ink(cell, this.t.color);
      });
    });
    this.cells = want;
    return out;
  }

  /** The next step of the animal, and the one after it, for as long as the page is up. */
  private animate() {
    clearTimeout(this.timer);
    if (!this.animal || !this.t.moves || this.closed) return;
    const next = () => {
      if (this.closed) return;
      const wait = this.animal!.step();
      this.paint();
      this.timer = setTimeout(next, wait);
    };
    this.timer = setTimeout(next, 60);
  }

  // MARK: Pages

  /** Puts this page's words in the terminal's history and leaves the window empty, in one write with what comes next. */
  private turn(): string {
    if (!this.opened) {
      this.opened = true;
      this.t.input.setRawMode?.(true);
      this.t.input.setEncoding("utf8");
      this.t.input.on("data", this.hear);
      this.t.input.resume();
      this.t.output.on("resize", this.resized);
      process.once("exit", this.restore);
      this.have = new Array(this.rows).fill("");
      this.cells = [];
      // What was in the window goes up into its history.
      return `\x1b[?2004h${this.at(this.rows)}${"\n".repeat(this.rows)}`;
    }
    const kept = this.kept();
    const out = `${kept.map((row, i) => `${this.at(i + 1)}\x1b[0m${inked(row, this.t.color)}\x1b[0m\x1b[K`).join("")}${this.at(kept.length + 1)}\x1b[J${this.at(this.rows)}${"\n".repeat(kept.length ? kept.length + 1 : 0)}`;
    this.have = new Array(this.rows).fill("");
    this.cells = [];
    return out;
  }

  /** The page's rows as they're kept: its words, and what was typed. A code for the camera is only good on its own page. */
  private kept(): string[] {
    const { body } = this.layout();
    return body.filter((row) => !isPaper(row)).slice(0, this.rows - 1);
  }

  private page(text: string[], mode: "sit" | "fly" | "glad") {
    const gone = this.turn();
    this.text = [...this.told.splice(0), ...text];
    this.live = "";
    this.typing = undefined;
    this.animal?.resize(this.cols);
    if (this.t.moves) this.animal?.be(mode); else this.animal?.settle();
    return gone;
  }

  tell(line: string) { this.told.push(line, ""); }
  settled() {}

  async ask(q: Question): Promise<string> {
    this.call();
    const gone = this.page(q.text, "sit");
    this.typing = { label: q.prompt, value: "", at: 0, hidden: Boolean(q.hidden) };
    this.paint(gone);
    this.animate();
    const answer = await new Promise<string>((resolve) => { this.onKey = (key) => { const done = this.type(key); if (done !== undefined) { this.onKey = undefined; resolve(done); } }; });
    const kept = q.hidden ? q.shown?.(answer) ?? "" : answer;
    this.typing = { label: q.prompt, value: kept, at: [...kept].length, hidden: false };
    return answer;
  }

  async wait<T>(w: Wait<T>): Promise<T> {
    // What's already true needs no page.
    const now = await w.look();
    if (now !== undefined) return now;
    if (w.for === "person") this.call();
    const gone = this.page(w.text, w.for === "mac" ? "fly" : "sit");
    this.live = w.line?.() ?? "";
    this.paint(gone);
    this.animate();
    if (w.for === "mac") this.left ||= Date.now();
    let key: T | undefined;
    this.onKey = (k) => {
      const name = k === "\r" || k === "\n" ? "" : k.toLowerCase();
      if (w.keys && name in w.keys) key = w.keys[name];
    };
    try {
      for (;;) {
        const until = Date.now() + pace(w.every);
        while (Date.now() < until && key === undefined) await sleep(Math.min(50, until - Date.now()));
        if (this.closed) await new Promise(() => {}); // left while waiting: nothing comes after
        if (key !== undefined) return key;
        const found = await w.look();
        if (found !== undefined) return found;
        const line = w.line?.() ?? "";
        if (line !== this.live) { this.live = line; this.paint(); }
      }
    } finally { this.onKey = undefined; this.live = ""; }
  }

  /** Someone who walked away during a long wait hears that they're needed. */
  private call() {
    if (this.left && Date.now() - this.left > FAR_AWAY) this.t.sound?.();
    this.left = 0;
  }

  async end(text: string[], glad = false) {
    this.call();
    const gone = this.page(text, glad ? "glad" : "sit");
    this.ending = true;
    this.paint(gone);
    if (glad && this.animal && this.t.moves) { this.animate(); await sleep(1800); clearTimeout(this.timer); this.animal.settle(); this.paint(); }
    this.leave();
  }

  // MARK: Leaving

  /** Takes the animal away, leaves the words with `last` under them, and gives the terminal back. */
  close(last?: string) {
    if (this.closed) return;
    const under = last ? ["", ...wrap(last, this.widest).map((r) => MARGIN + r)] : [];
    if (!this.opened) { if (last) this.t.output.write(`\n${inked(last, this.t.color)}\n`); this.closed = true; return; }
    clearTimeout(this.timer);
    this.typing = this.typing?.hidden ? { ...this.typing, value: "", at: 0 } : this.typing;
    const rows = this.kept().slice(0, Math.max(0, this.rows - 1 - under.length));
    this.write(START + [...rows, ...under].map((r, i) => `${this.at(i + 1)}\x1b[0m${inked(r, this.t.color)}\x1b[0m\x1b[K`).join("\r\n") + "\r\n\x1b[J" + DONE);
    this.restore();
  }

  /** The last page stays as it is, animal and all, with the prompt under it. */
  private leave() {
    clearTimeout(this.timer);
    const { body, top } = this.layout();
    this.write(`${this.at(Math.min(this.rows, top + body.length))}\r\n${top + body.length < this.rows - 1 ? "\r\n" : ""}`);
    this.restore();
  }

  private restore = () => {
    if (this.closed) return;
    this.write(RESTORE);
    this.closed = true;
    clearTimeout(this.timer);
    process.removeListener("exit", this.restore);
    this.t.output.off("resize", this.resized);
    this.t.input.off("data", this.hear);
    try { this.t.input.setRawMode?.(false); } catch { /* the window is gone */ }
    this.t.input.pause();
  };

  private resized = () => {
    this.have = [];
    this.cells = [];
    this.animal?.resize(this.cols);
    this.paint(`${this.at(1)}\x1b[J`);
  };

  // MARK: Typing

  private pasting = false;

  /** Keys as they come: a paste arrives between two marks, and an arrow is several characters. */
  private hear = (chunk: string) => {
    for (const key of chunk.match(/\x1b\[20[01]~|\x1b\[[0-9;]*[A-Za-z~]|\x1bO[A-Z]|\x1b.|[\s\S]/gu) ?? []) {
      if (key === "\x1b[200~") { this.pasting = true; continue; }
      if (key === "\x1b[201~") { this.pasting = false; continue; }
      if (key === "\x03" || key === "\x04") { process.kill(process.pid, "SIGINT"); return; }
      this.onKey?.(this.pasting && /[\r\n]/.test(key) ? " " : key);
    }
  };

  /** One key in the line being typed. Answers the line when it's Return. */
  private type(key: string): string | undefined {
    const t = this.typing!;
    const letters = [...t.value];
    const set = (value: string[], at: number) => { t.value = value.join(""); t.at = Math.max(0, Math.min(at, value.length)); };
    if (key === "\r" || key === "\n") return t.value.trim();
    if (key === "\x7f" || key === "\b") { if (t.at) set([...letters.slice(0, t.at - 1), ...letters.slice(t.at)], t.at - 1); }
    else if (key === "\x1b[3~") set([...letters.slice(0, t.at), ...letters.slice(t.at + 1)], t.at);
    else if (key === "\x1b[D" || key === "\x02") set(letters, t.at - 1);
    else if (key === "\x1b[C" || key === "\x06") set(letters, t.at + 1);
    else if (key === "\x01" || key === "\x1b[H") set(letters, 0);
    else if (key === "\x05" || key === "\x1b[F") set(letters, letters.length);
    else if (key === "\x15") set(letters.slice(t.at), 0);
    else if (key === "\x17") { const before = letters.slice(0, t.at).join("").replace(/\S+\s*$/, ""); set([...before, ...letters.slice(t.at)], [...before].length); }
    else if (!/[\x00-\x1f\x7f]/.test(key)) set([...letters.slice(0, t.at), key, ...letters.slice(t.at)], t.at + 1);
    this.paint();
    return undefined;
  }
}

/** What Control-C leaves behind. */
export const stoppedLine = (goesOn = false) => warn(`Stopped. ${goesOn ? "The download goes on. " : ""}Run ${ANYWHERE} and it picks up where it left off.`);
