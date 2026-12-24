// The animal at the top of the guide: it sits on its twig while the guide asks, and flies while the
// guide waits. This folder is the only place that knows which animal it is. For another one, copy
// wren.json, redraw it (a letter for each pixel, from its palette) and name it in CHOSEN. The moves
// are a bird's: LIFT is how the body rides on its wings, and the twig drops away as it flies. For one
// that walks, change those here too.
//
// It's drawn with half blocks, two pixels to a letter's space, in its own colors. Nothing here
// writes to the terminal: screen.ts asks for the picture and draws what changed.

import { readFileSync } from "node:fs";
import { join } from "node:path";

const CHOSEN = "wren";

type Art = { x: number; y: number; rows: string[] };
type Data = {
  name: string;
  palette: Record<string, string>;
  /** The letters that make the eye, left open when there's no color. */
  eye: string;
  seat: Art;
  frames: Record<string, Art>;
  moves: { fly: string[]; rest: string[]; land: string[]; still: string; idle: string[][]; glad: string[] };
};

/** The picture's height in the terminal's own rows. Each is two pixels. */
export const ROWS = 12;
const TALL = ROWS * 2;
/** Where the body's center is while it sits: far enough in that the twig reaches the window's edge. */
const HOME = { x: 37, y: 12 };
/** The narrowest window it fits in. */
export const NARROWEST = 60;
/** How far the body rides up as the wings push down, frame by frame. */
const LIFT = [3, 2, 0, -2, -2, -1, 1, 2];
/** Beats of the wing between two short rests. */
const BEATS = 5;

type Mode = "sit" | "fly" | "land" | "glad";
/** One space of the terminal: its top and bottom pixels, as palette letters. "" is nothing there. */
export type Cell = { top: string; bottom: string };

export class Animal {
  private data: Data;
  private mode: Mode = "sit";
  private at = 0;               // steps since this mode began
  private frame: string;
  private y = HOME.y;
  private seat = 0;             // how far the twig has gone down, 0 to TALL
  private queue: string[] = []; // an idle move under way
  private dust: { x: number; y: number; speed: number }[] = [];
  private width: number;
  private random: () => number;

  constructor(width: number, random: () => number = Math.random, data = load()) {
    this.data = data;
    this.width = width;
    this.random = random;
    this.frame = data.moves.still;
  }

  resize(width: number) { this.width = width; }

  /** What it should be doing. From the air it lands first. */
  be(mode: "sit" | "fly" | "glad") {
    if (mode === "fly" ? this.mode === "fly" : mode === "sit" ? this.mode === "sit" || this.mode === "land" : false) return;
    if (this.mode === "fly" && mode === "sit") this.start("land");
    else this.start(mode);
  }

  private start(mode: Mode) { this.mode = mode; this.at = 0; this.queue = []; }

  /** Sits still at once, wherever it was. */
  settle() { this.start("sit"); this.frame = this.data.moves.still; this.y = HOME.y; this.seat = 0; this.dust = []; }

  /** Moves on by one step, and answers how long until the next, in milliseconds. */
  step(): number {
    const { moves } = this.data;
    const n = this.at++;
    if (this.mode === "fly") {
      const cycle = moves.fly.length * BEATS + moves.rest.length;
      const k = n % cycle;
      const beating = k < moves.fly.length * BEATS;
      this.frame = beating ? moves.fly[k % moves.fly.length] : moves.rest[k - moves.fly.length * BEATS];
      // Up off the twig first, then steady, sinking a little at each rest.
      this.y = 12 + (beating ? LIFT[k % LIFT.length] : 1);
      this.seat = Math.min(TALL, this.seat + 2);
      if (this.seat > 6) this.blow();
      return beating ? 65 : 80;
    }
    this.dust = this.dust.filter((d) => (d.x -= d.speed) > 0);
    if (this.mode === "land") {
      // The twig comes up to meet it, wings going, then the last two poses set it down.
      if (this.seat > 0) {
        this.frame = moves.fly[n % moves.fly.length];
        this.y = 12 + LIFT[n % LIFT.length];
        this.seat = Math.max(0, Math.min(this.seat, 12) - 2);
        return 55;
      }
      this.queue = this.queue.length || this.frame === moves.still ? this.queue : [...moves.land];
      this.frame = this.queue.shift() ?? moves.still;
      this.y = HOME.y;
      if (this.frame === moves.still) { this.start("sit"); this.dust = []; }
      return 110;
    }
    this.seat = 0;
    this.y = HOME.y;
    if (this.mode === "glad") {
      this.frame = moves.glad[n] ?? moves.still;
      if (n >= moves.glad.length) this.start("sit");
      return 110;
    }
    // Sitting: still for a few seconds, then a blink, a look round, or a flick of the tail.
    if (this.queue.length) { this.frame = this.queue.shift()!; return this.frame.includes("blink") ? 130 : 420; }
    this.frame = moves.still;
    if (n > 0) this.queue = [...moves.idle[Math.floor(this.random() * moves.idle.length)]];
    return 2200 + this.random() * 3200;
  }

  /** Specks going by, so it's plain it's getting somewhere. */
  private blow() {
    this.dust = this.dust.filter((d) => (d.x -= d.speed) > 0);
    if (this.dust.length < 7 && this.random() < 0.16) {
      this.dust.push({ x: this.width - 1, y: 1 + Math.floor(this.random() * (TALL - 2)), speed: 1 + Math.floor(this.random() * 2) });
    }
  }

  /** The picture now: ROWS rows of cells, each as wide as the window. */
  cells(): Cell[][] {
    const px: string[][] = Array.from({ length: TALL }, () => new Array(this.width).fill(""));
    const put = (x: number, y: number, c: string) => { if (c !== "." && y >= 0 && y < TALL && x >= 0 && x < this.width) px[y][x] = c; };
    const draw = (art: Art, x: number, y: number) => art.rows.forEach((row, j) => [...row].forEach((c, i) => put(x + art.x + i, y + art.y + j, c)));
    for (const d of this.dust) put(d.x, d.y, d.speed > 1 ? "q" : "p");
    if (this.seat < TALL) draw(this.data.seat, HOME.x, HOME.y + this.seat);
    draw(this.data.frames[this.frame], HOME.x, this.y);
    return Array.from({ length: ROWS }, (_, j) => px[j * 2].map((top, i) => ({ top, bottom: px[j * 2 + 1][i] })));
  }

  private rgb(letter: string): string {
    const hex = this.data.palette[letter];
    return [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16)).join(";");
  }

  /** One cell as text. With no color it's the shape alone, with the eye left open. */
  ink({ top, bottom }: Cell, color: boolean): string {
    if (!color) {
      const [a, b] = [top, bottom].map((c) => c !== "" && !this.data.eye.includes(c));
      return a && b ? "█" : a ? "▀" : b ? "▄" : " ";
    }
    if (!top && !bottom) return " ";
    if (!bottom) return `\x1b[38;2;${this.rgb(top)}m▀\x1b[0m`;
    if (!top) return `\x1b[38;2;${this.rgb(bottom)}m▄\x1b[0m`;
    return `\x1b[38;2;${this.rgb(top)};48;2;${this.rgb(bottom)}m▀\x1b[0m`;
  }
}

const load = (): Data => JSON.parse(readFileSync(join(import.meta.dirname, `${CHOSEN}.json`), "utf8"));
