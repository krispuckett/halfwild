// The guide's window: what's on it, what goes into its history, and how it's left.
import "../helpers.ts";
import { test } from "node:test";
import assert from "node:assert/strict";
import { Animal, ROWS } from "../../guide/animals/animal.ts";
import { canDraw, Screen, stoppedLine } from "../../guide/screen.ts";
import { sleep } from "../../guide/front.ts";
import { bare, bold, good, paper, quiet, width, wrap } from "../../guide/words.ts";
import { Terminal } from "./terminal.ts";

process.env.HALFWILD_PACE = "20";
const PIXELS = /[▀▄█]/;
function open(options: { rows?: number; cols?: number; color?: boolean; animal?: boolean; moves?: boolean; sound?: () => void } = {}) {
  const t = new Terminal(options.rows, options.cols);
  const color = options.color ?? true;
  return { t, screen: new Screen({ input: t.input, output: t.output, color, animal: options.animal ?? true, moves: options.moves ?? color, sound: options.sound, random: () => 0.1 }) };
}
const words = (t: Terminal) => t.window.map((_, r) => t.text(r)).filter((r) => r && !PIXELS.test(r)).map((r) => r.trim());
const drawn = (t: Terminal) => t.window.some((_, r) => PIXELS.test(t.text(r)));
const QUESTION = { at: "name", text: [bold("What should it be called?"), "", quiet("Any name.")], prompt: "Name:" };

test("a question shows the animal, the words under it, and the cursor where typing goes", async () => {
  const { t, screen } = open();
  const answer = screen.ask(QUESTION);
  assert.ok(t.window.slice(0, ROWS).some((_, r) => PIXELS.test(t.text(r))));
  assert.deepEqual(words(t), ["What should it be called?", "Any name.", "Name:"]);
  assert.equal(t.text(t.row), "  Name:");
  assert.equal(t.col, 8);
  assert.equal(t.modes.get("?25"), true, "the cursor shows");
  t.type("Robjn");
  t.type("\x7f\x7f");
  t.type("in\r");
  assert.equal(await answer, "Robin");
  screen.close();
});

test("arrows, Control-U, a paste and letters from anywhere all edit the line", async () => {
  const { t, screen } = open();
  const answer = screen.ask(QUESTION);
  t.type("wrong\x15");
  t.type("\x1b[200~/Users/sam/my\nagent \x1b[201~");
  assert.equal(t.text(t.row), "  Name: /Users/sam/my agent", "a line end inside a paste doesn't send it");
  t.type("\x1b[D\x1b[D\x1b[DX\x1b[H>\x1b[F!é漢");
  assert.equal(t.text(t.row), "  Name: >/Users/sam/my ageXnt !é漢");
  t.type("\r");
  assert.equal(await answer, ">/Users/sam/my ageXnt !é漢");
  screen.close();
});

test("a long line keeps the end that's being typed in view, and never wraps", async () => {
  const { t, screen } = open({ cols: 60 });
  const answer = screen.ask(QUESTION);
  t.type("a".repeat(100) + "END");
  assert.match(t.text(t.row), /^ {2}Name: a+END$/);
  assert.ok(t.text(t.row).length < 60);
  t.type("\r");
  assert.equal((await answer).length, 103);
  screen.close();
});

test("in a narrow window the prompt and the stop line wrap like the rest, with the cursor after the last word", async () => {
  const prompt = "Press Return if you have them, or s for a pretend iPhone:";
  for (const cols of [60, 40, 24]) {
    const { t, screen } = open({ cols });
    const answer = screen.ask({ at: "iphone", text: ["You'll need your iPhone, on iOS 27 or newer, and its cable."], prompt });
    const shown = words(t);
    assert.ok(shown.join(" ").endsWith(prompt), shown.join("|"));
    assert.equal(t.text(t.row).trim(), t.col > 3 ? shown.at(-1) : "");
    t.type("simulator");
    assert.ok(t.text(t.row).endsWith("simulator"));
    t.type("\r");
    assert.equal(await answer, "simulator");
    void screen.ask({ at: "x", text: ["Next."], prompt });
    screen.close(stoppedLine(true));
    assert.ok(words(t).join(" ").endsWith(bare(stoppedLine(true)).slice(-20)));
    assert.equal(t.text(t.row), "");
  }
});

test("a code that wouldn't show whole is known before it's drawn", () => {
  assert.ok(open({ rows: 24 }).screen.fits(24, 41));
  assert.ok(!open({ rows: 20 }).screen.fits(24, 41));
  assert.ok(!open({ cols: 42 }).screen.fits(24, 41));
});

test("a hidden answer is never on screen, in the history or in anything written", async () => {
  const { t, screen } = open();
  const key = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz4f2a";
  const answer = screen.ask({ ...QUESTION, prompt: "Key:", hidden: true, shown: (a) => `Got it, ending ${a.slice(-4)}.` });
  t.type(key);
  assert.equal(t.text(t.row), "  Key: ••••••••••••", "dots say the paste came through");
  t.type("\r");
  assert.equal(await answer, key);
  const next = screen.ask(QUESTION);
  assert.ok(t.history.includes("  Key: Got it, ending 4f2a."));
  t.type("\r");
  await next;
  screen.close();
  assert.ok(!t.writes.join("").includes("abcdefgh"));

  const other = open();
  void other.screen.ask({ ...QUESTION, prompt: "Key:", hidden: true });
  other.t.type(key);
  other.screen.close(stoppedLine());
  assert.ok(!other.t.writes.join("").includes("abcdefgh"));
  assert.ok(!other.t.all().includes("•"));
});

test("turning a page puts its words in the history as plain text, with no picture in it", async () => {
  const { t, screen } = open();
  const first = screen.ask(QUESTION);
  t.type("Robin\r");
  await first;
  screen.tell(good("That's a good name."));
  const second = screen.ask({ at: "you", text: ["And yours?"], prompt: "You:" });
  assert.deepEqual(t.history.filter(Boolean), ["  What should it be called?", "  Any name.", "  Name: Robin"]);
  assert.deepEqual(words(t), ["That's a good name.", "And yours?", "You:"]);
  t.type("Sam\r");
  await second;
  await screen.end([bold("All done.")]);
  assert.ok(!t.history.some((r) => PIXELS.test(r)));
  assert.ok(t.history.includes("  You: Sam"));
});

test("while it waits the animal flies, and only what changed is written", async () => {
  const { t, screen } = open();
  let done = false;
  let line = "10%";
  const wait = screen.wait({ at: "ios", for: "mac", text: ["Downloading."], line: () => line, look: async () => (done ? "ok" : undefined) });
  await sleep(300);
  assert.deepEqual(words(t), ["Downloading.", "10%"]);
  assert.equal(t.modes.get("?25"), false, "no cursor to blink");
  const at = t.writes.length;
  await sleep(500);
  const during = t.writes.slice(at);
  assert.ok(during.length >= 4, "it moves");
  for (const w of during) {
    assert.ok(!/\x1b\[2?J/.test(w), "nothing is cleared to be drawn again");
    assert.ok(!w.includes("Downloading"), "words that stay are left alone");
    assert.ok(w.startsWith("\x1b[?2026h") && w.endsWith("\x1b[?2026l"), "each step is one picture");
  }
  line = "55%";
  await sleep(60);
  assert.deepEqual(words(t), ["Downloading.", "55%"]);
  done = true;
  assert.equal(await wait, "ok");
  screen.close();
});

test("a key can end a wait, and what's already true shows no page at all", async () => {
  const { t, screen } = open();
  assert.equal(await screen.wait({ at: "x", for: "mac", text: ["Never seen."], look: async () => 1 }), 1);
  assert.equal(t.writes.length, 0);
  const wait = screen.wait<string>({ at: "x", for: "person", text: ["Plug it in."], look: async () => undefined, keys: { s: "simulator", "": "skip" } });
  await sleep(30);
  t.type("S");
  assert.equal(await wait, "simulator");
  screen.close();
});

for (const moment of ["asking", "waiting"] as const) {
  test(`Control-C while ${moment} leaves the words and a way back, and nothing else`, async () => {
    const { t, screen } = open();
    if (moment === "asking") { void screen.ask(QUESTION); t.type("Rob"); }
    else { void screen.wait({ at: "x", for: "mac", text: ["Downloading."], line: () => "10%", look: async () => undefined }).catch(() => {}); await sleep(400); }
    screen.close(stoppedLine());
    assert.ok(!drawn(t), "the animal is gone");
    assert.deepEqual(words(t), [...(moment === "asking" ? ["What should it be called?", "Any name.", "Name: Rob"] : ["Downloading.", "10%"]), "STOPPED"].flatMap((l) => (l === "STOPPED" ? wrap(bare(stoppedLine()), 77) : [l])));
    assert.equal(t.text(t.row), "", "the prompt comes on a row of its own");
    assert.equal(t.text(t.row - 1), `  ${wrap(bare(stoppedLine()), 77).at(-1)}`);
    assert.equal(t.modes.get("?25"), true);
    assert.equal(t.modes.get("?2004"), false);
    assert.equal(t.modes.get("?2026"), false);
    assert.equal(t.raw, false);
    const after = t.writes.length;
    await sleep(200);
    screen.close("twice");
    assert.equal(t.writes.length, after, "nothing is written once it's left");
  });
}

test("the last page keeps the animal, whole, with the prompt under the words", async () => {
  for (const lines of [3, 11]) {
    const { t, screen } = open();
    await screen.end(Array.from({ length: lines }, (_, i) => `Line ${i + 1}`));
    assert.equal(words(t).length, lines);
    assert.ok(drawn(t));
    assert.ok(!t.history.some((r) => PIXELS.test(r)), "none of it scrolled away");
    assert.equal(t.text(t.row), "");
    assert.equal(t.raw, false);
  }
});

test("a code for the camera goes with its page", async () => {
  const { t, screen } = open();
  const wait = screen.wait({ at: "connect", for: "person", text: [paper("▀▄█ █▄▀"), "Point your camera at it."], look: async () => undefined, keys: { "": 1 } });
  await sleep(30);
  assert.ok(t.window.some((r) => r.some((s) => /30;107/.test(s.style))), "black on white in any window");
  t.type("\r");
  await wait;
  await screen.end(["Done."]);
  assert.deepEqual(t.history.filter(Boolean), ["  Point your camera at it."]);
});

test("words that need the room get it: the animal steps aside, and comes back", async () => {
  const { t, screen } = open();
  const long = screen.ask({ at: "x", text: Array.from({ length: 14 }, (_, i) => `Line ${i + 1}`), prompt: "Ready:" });
  assert.ok(!drawn(t));
  assert.equal(words(t).length, 15);
  t.type("\r");
  await long;
  void screen.ask(QUESTION);
  assert.ok(drawn(t));
  screen.close();
  const tiny = open({ rows: 8, cols: 40 });
  void tiny.screen.ask({ at: "x", text: Array.from({ length: 14 }, (_, i) => `Line ${i + 1}`), prompt: "Ready:" });
  assert.equal(tiny.t.text(tiny.t.row), "  Ready:", "the line being typed is always there");
  tiny.screen.close();
});

test("a window that changes size is drawn again, whole", async () => {
  const { t, screen } = open();
  const answer = screen.ask(QUESTION);
  t.type("Rob");
  t.resize(30, 100);
  assert.ok(drawn(t));
  assert.deepEqual(words(t), ["What should it be called?", "Any name.", "Name: Rob"]);
  t.resize(20, 50);
  assert.ok(!drawn(t));
  assert.deepEqual(words(t), ["What should it be called?", "Any name.", "Name: Rob"]);
  t.type("in\r");
  assert.equal(await answer, "Robin");
  screen.close();
});

test("with NO_COLOR or reduced motion it's drawn once and stays still", async () => {
  for (const color of [true, false]) {
    const { t, screen } = open({ color, moves: false });
    void screen.wait({ at: "x", for: "mac", text: [good("Downloading.")], look: async () => undefined }).catch(() => {});
    await sleep(30);
    const writes = t.writes.length;
    assert.ok(drawn(t));
    if (!color) assert.ok(!/\x1b\[[0-9;]*(3[0-7]|38)[;m]/.test(t.writes.join("")), "no color anywhere");
    await sleep(300);
    assert.equal(t.writes.length, writes);
    screen.close();
  }
});

test("a sound calls someone back only after a long wait", async () => {
  let sounds = 0;
  const { t, screen } = open({ sound: () => sounds++ });
  const real = Date.now;
  try {
    for (const minutes of [0, 5]) {
      let done = false;
      const wait = screen.wait({ at: "x", for: "mac", text: ["Building."], look: async () => (done ? 1 : undefined) });
      await sleep(40);
      Date.now = () => real() + minutes * 60_000;
      done = true;
      await wait;
      const ask = screen.ask(QUESTION);
      t.type("\r");
      await ask;
      Date.now = real;
      assert.equal(sounds, minutes ? 1 : 0);
    }
  } finally { Date.now = real; screen.close(); }
});

test("only a terminal that can draw it gets a picture", () => {
  assert.ok(canDraw({ COLORTERM: "truecolor" }, 27));
  assert.ok(canDraw({ TERM_PROGRAM: "Apple_Terminal" }, 26));
  assert.ok(!canDraw({ TERM_PROGRAM: "Apple_Terminal" }, 15), "Terminal had no true color before macOS 26");
  assert.ok(!canDraw({ COLORTERM: "truecolor", CI: "1" }, 27));
  assert.ok(!canDraw({ COLORTERM: "truecolor", TERM: "dumb" }, 27));
  assert.ok(!canDraw({ TERM: "xterm-256color" }, 27));
  assert.ok(canDraw({ TERM: "xterm-256color", NO_COLOR: "1" }, 27), "its shape needs no color");
});

test("the animal lands on its twig from anywhere in the air, and every frame stays in its box", () => {
  for (let wait = 1; wait < 60; wait++) {
    const animal = new Animal(80, () => 0.3);
    const sitting = JSON.stringify(animal.cells());
    animal.be("fly");
    for (let i = 0; i < wait; i++) assert.ok(animal.step() >= 50);
    animal.be("sit");
    for (let i = 0; i < 14; i++) animal.step();
    animal.settle();
    assert.equal(JSON.stringify(animal.cells()), sitting);
    assert.equal(animal.cells().length, ROWS);
  }
});

test("lines wrap at words, line up under a list's number, and keep their style", () => {
  assert.deepEqual(wrap("one two three", 7), ["one two", "three"]);
  assert.deepEqual(wrap("  1  On this Mac, open it", 16), ["  1  On this", "     Mac, open", "     it"]);
  assert.deepEqual(wrap("1 to 3 use it", 8), ["1 to 3", "use it"]);
  for (const row of wrap(quiet("a quiet line that is long enough to wrap twice over"), 20)) { assert.ok(width(row) <= 20); assert.match(row, /^\u0002.*\u0005$/); }
  assert.equal(width("René 漢字"), 9);
});
