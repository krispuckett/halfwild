// A small terminal for the guide's tests: it takes what the guide writes and keeps the window and
// its history the way a real one does, colors and cursor included.
import { EventEmitter } from "node:events";

export type Spot = { ch: string; style: string };
const blank = (): Spot => ({ ch: " ", style: "" });

export class Terminal {
  rows: number;
  cols: number;
  window: Spot[][];
  history: string[] = [];
  row = 0;
  col = 0;
  modes = new Map<string, boolean>();
  raw = false;
  /** Everything written, one entry a write. */
  writes: string[] = [];
  input: any;
  output: any;
  private style = "";
  private held = "";

  constructor(rows = 24, cols = 80) {
    this.rows = rows;
    this.cols = cols;
    this.window = Array.from({ length: rows }, () => this.line());
    this.input = Object.assign(new EventEmitter(), { isTTY: true, setRawMode: (on: boolean) => { this.raw = on; }, setEncoding() {}, resume() {}, pause() {} });
    this.output = Object.assign(new EventEmitter(), { isTTY: true, columns: cols, rows, write: (s: string) => { this.take(s); return true; } });
  }

  private line = () => Array.from({ length: this.cols }, blank);

  type(keys: string) { this.input.emit("data", keys); }

  resize(rows: number, cols: number) {
    this.window = Array.from({ length: rows }, (_, r) => Array.from({ length: cols }, (_, c) => this.window[r]?.[c] ?? blank()));
    Object.assign(this, { rows, cols, row: Math.min(this.row, rows - 1), col: 0 });
    Object.assign(this.output, { rows, columns: cols });
    this.output.emit("resize");
  }

  take(text: string) {
    this.writes.push(text);
    // A real terminal's reads may cut a control in half.
    text = this.held + text;
    this.held = text.match(/\x1b(\[[?0-9;]*)?$/)?.[0] ?? "";
    text = text.slice(0, text.length - this.held.length);
    for (const [part, params, end] of text.matchAll(/\x1b\[([?0-9;]*)([A-Za-z])|[\s\S]/gu)) {
      if (end) this.control(params, end);
      else if (part === "\n") { if (this.row === this.rows - 1) this.scroll(); else this.row++; }
      else if (part === "\r") this.col = 0;
      else {
        if (this.col >= this.cols) throw new Error(`Wrote past the edge on row ${this.row + 1}: ${this.text(this.row)}`);
        this.window[this.row][this.col++] = { ch: part, style: this.style };
      }
    }
  }

  private scroll() {
    this.history.push(this.window.shift()!.map((s) => s.ch).join("").trimEnd());
    this.window.push(this.line());
  }

  private control(params: string, end: string) {
    const n = params.split(";").map(Number);
    if (end === "H") { this.row = (n[0] || 1) - 1; this.col = (n[1] || 1) - 1; }
    else if (end === "K") for (let c = this.col; c < this.cols; c++) this.window[this.row][c] = blank();
    else if (end === "J") { for (let c = this.col; c < this.cols; c++) this.window[this.row][c] = blank(); for (let r = this.row + 1; r < this.rows; r++) this.window[r] = this.line(); }
    else if (end === "m") this.style = params === "0" || params === "" ? "" : `${this.style};${params}`;
    else if (end === "h" || end === "l") this.modes.set(params, end === "h");
    else throw new Error(`The test terminal doesn't know ESC[${params}${end}`);
  }

  text(row: number): string { return this.window[row].map((s) => s.ch).join("").trimEnd(); }
  screen(): string { return this.window.map((_, r) => this.text(r)).join("\n").trimEnd(); }
  /** Every word that was ever on it, history first. */
  all(): string { return [...this.history, ...this.window.map((_, r) => this.text(r))].join("\n"); }
}
