/* The animal on the message bar: it lives there, sets off along it when the agent does, and stops when the answer's in,
   with a piece of its own land under it. MIT License. No dependencies. Load it after animals.js, and give Halfwild.thread
   `card: "bar"`. The land is in land/, beside this file. */
(() => {
  const Halfwild = (window.Halfwild = window.Halfwild || {}), HERE = new URL("land/", document.currentScript.src).href;
  const calm = matchMedia("(prefers-reduced-motion: reduce)"), nights = matchMedia("(prefers-color-scheme: dark)");

  // Where each animal is in its film, moving (`run`) and settled (`sit`), as left, top, right, bottom, and the columns that
  // are its own (`own`). `on` is the row that meets the land while it moves: its paws, or the line it swims at. One that flies
  // has none, and keeps clear of it. `rest` is that row once it's settled, when it isn't the lowest. `home` is how far its film
  // is from where it sits in a new thread's window. `size` is how big an art pixel is.
  const BODY = {
    wren: { home: [-73, 52], run: [110, 1, 143, 36], sit: [113, 13, 150, 35], own: [104, 152], size: 1.5 },
    crow: { home: [-65, 53], run: [123, 0, 187, 40], sit: [102, 6, 145, 39], own: [98, 190], size: 1.5 },
    whale: { home: [-75, 13], run: [83, 47, 188, 85], sit: [103, 69, 169, 83], own: [80, 192], size: 1, on: 74, rest: 80 },
    dolphin: { home: [-75, 56], run: [110, 3, 166, 47], sit: [116, 21, 143, 41], own: [106, 170], size: 1.5, on: 40 },
    wolf: { home: [-13, 76], run: [46, 0, 102, 24], sit: [55, 3, 80, 24], own: [40, 106], size: 1.5, on: 24 },
    lion: { home: [-75, 65], run: [109, 3, 185, 37], sit: [123, 0, 159, 37], own: [104, 190], size: 1.5, on: 37 },
    bat: { home: [-8, 42], run: [40, 0, 107, 55], sit: [42, 18, 130, 52], own: [36, 134], size: 1 },
    corgi: { home: [-73, 64], run: [124, 8, 182, 39], sit: [113, 14, 166, 39], own: [108, 186], size: 1.5, on: 39 },
  };
  // Its land. `up` is how far the row it stands on is over the bar, `apart` how many columns there are for each thing, and
  // `drift` how much slower than the ground they go by. `slow` is how the land goes by when its film has none of its own.
  // `by` is what stays beside it when it rests: which thing, and how far off.
  const LAND = {
    wren: { up: 6, apart: 74, by: [0, -33] }, crow: { up: 5, apart: 92, drift: 0.45, by: [1, 40] },
    whale: { up: 6, apart: 120, slow: 20, drift: 0.5, by: [2, 52] }, dolphin: { up: 6, apart: 104, slow: 26, by: [1, 34] },
    wolf: { up: 5, apart: 62, by: [1, -34] }, lion: { up: 6, apart: 104, by: [1, -37] },
    bat: { up: 6, apart: 88, by: [1, 40] }, corgi: { up: 5, apart: 64, by: [2, 40] },
  };
  // How tall the land's picture is, and how much of it is behind the bar, in art pixels.
  const ROWS = 72, TUCK = 5;

  const spring = (it, k, to, dt, stiff) => {
    if (calm.matches || !dt) { it[k] = to; it["v" + k] = 0; return; }
    const v = it["v" + k] || 0;
    it["v" + k] = v + (stiff * (to - it[k]) - 2 * Math.sqrt(stiff) * v) * dt;
    it[k] += it["v" + k] * dt;
  };

  // ---- Its land: a low hill that goes down behind the bar at both ends, so whatever stands on it comes up and sets ----

  const sheets = new Map();
  const sheet = (name, light) => {
    const key = name + "-" + light;
    if (!sheets.has(key)) sheets.set(key, Object.assign(new Image(), { src: HERE + key + ".png" }));
    return sheets.get(key);
  };
  const pieces = new Promise((yes, no) => document.head.append(Object.assign(document.createElement("script"), { src: HERE + "pieces.js", onload: yes, onerror: () => no(new Error("Halfwild: no " + HERE + "pieces.js")) })));
  pieces.catch((error) => console.error(error));
  const hash = (n, k) => { const x = Math.sin(n * 127.1 + k * 311.7) * 43758.5453; return x - Math.floor(x); };

  class Land {
    constructor(animal) {
      const make = () => Object.assign(document.createElement("canvas"), { ariaHidden: "true" });
      this.back = make(); this.front = make();
      animal.before(this.back); animal.after(this.front);
      Object.assign(this, { roll: 0, rise: 0, corner: 0, half: 0, middle: 0, calm: 1, beside: 0, spot: 0 });
    }
    set hidden(yes) { this.back.hidden = this.front.hidden = yes; }
    /** How far the hill has gone down at a column. */
    drop(x) {
      const u = Math.min(Math.max((Math.abs(x - this.middle) / Math.max(this.half, 1) - 0.62) / 0.5, 0), 1.6);
      return u * u * 22 + (1 - this.rise) * 26;
    }
    /** How far its feet are over the bar. At either end of it they go down behind it, all the way. */
    lift(x) {
      const u = Math.min(Math.max((36 - Math.min(x, this.columns - x)) / 24, 0), 1);
      return LAND[this.name].up - this.drop(x) - u * u * 70;
    }
    fit(width, up, dpr) {
      this.columns = Math.floor((width * dpr) / up);
      for (const it of [this.back, this.front]) if (it.width !== this.columns || it.up !== up) {
        Object.assign(it, { width: this.columns, height: ROWS, up });
        Object.assign(it.style, { width: (this.columns * up) / dpr + "px", height: (ROWS * up) / dpr + "px" });
      }
    }
    /** `at` is the animal's column, and `by` how many columns the land has gone. `wide`: all of the bar, or what's round the animal. */
    step(dt, { at, by, wide, quick }) {
      const edge = 14, full = this.columns / 2 - edge, small = Math.min(this.name === "whale" ? 78 : 60, full);
      const half = wide ? full : small, middle = wide ? this.columns / 2 : Math.min(Math.max(at, edge + small), this.columns - edge - small);
      // The first time, it comes up under wherever the animal's headed.
      if (this.rise < 0.02 && dt) { this.half = small * 0.6; this.middle = Math.min(Math.max(at, edge + small), this.columns - edge - small); }
      spring(this, "rise", 1, dt, 26);
      spring(this, "half", half, dt, wide ? (quick ? 60 : 12) : 14);
      spring(this, "middle", middle, dt, wide ? (quick ? 60 : 12) : 14);
      spring(this, "calm", wide ? 0 : 1, dt, 20);
      if (!calm.matches) this.roll += by;
      // Once the land has stopped, one thing comes up beside it. When it sets off again, that's left behind with the land.
      if (wide && this.beside) {
        this.mark = this.mark ?? this.spot + this.roll - by;
        this.spot = this.mark - this.roll;
        if (this.spot < -60) this.beside = 0;
      }
      if (!wide) {
        if (this.mark != null) { this.mark = null; this.beside = 0; }
        this.spot = at + LAND[this.name].by[1];
        spring(this, "beside", !dt || by < 0.12 ? 1 : 0, dt, 22);
      }
      return Math.abs(this.half - half) + Math.abs(this.middle - middle) < 0.4 && this.rise > 0.99 && (wide || Math.abs(this.beside - 1) < 0.01);
    }
    draw(at) {
      const image = sheet(this.name, this.light), all = Halfwild.pieces && Halfwild.pieces[this.name], back = this.back.getContext("2d"), front = this.front.getContext("2d");
      back.clearRect(0, 0, this.columns, ROWS);
      front.clearRect(0, 0, this.columns, ROWS);
      if (!all) return void pieces.then(() => this.draw(at), () => {});
      if (!image.complete) return void (image.onload = () => this.draw(at));
      if (!image.naturalWidth) return;
      const { up, apart, drift = 1, by } = LAND[this.name], foot = ROWS - TUCK - up, roll = Math.round(this.roll);
      const from = Math.max(0, Math.floor(this.middle - this.half * 1.2)), to = Math.min(this.columns, Math.ceil(this.middle + this.half * 1.2));
      // A strip that repeats, in runs of columns that are as far down as each other.
      const strip = (g, [x, y, wide, tall, , held], cut = 0) => {
        const down = (c) => Math.round(this.drop(c) + Math.max(0, this.corner + 8 - Math.min(c, this.columns - c)));
        for (let c = from; c < to;) {
          const d = down(c), sx = (((c + roll) % wide) + wide) % wide;
          let n = 1;
          while (c + n < to && sx + n < wide && down(c + n) === d) n++;
          g.drawImage(image, x + sx, y + cut, n, tall - cut, c, foot - held + cut + d, n, tall - cut);
          c += n;
        }
      };
      // One thing, kept whole. `under`: 0 where it stands, 1 when it's all the way down, as it is before the hill's end and
      // before the bar's round corners, where nothing would be under it.
      const stand = (g, x, y, wide, tall, left, c, held, under) => {
        const u = Math.max(under, 1 - this.rise, Math.min(Math.max((Math.abs(c - this.middle) / Math.max(this.half, 1) - 0.62) / 0.36, 0), 1), Math.min((this.corner + 14 + wide / 2 - Math.min(c, this.columns - c)) / 14, 1));
        const d = Math.round(this.drop(c) + u * u * (3 - 2 * u) * (held + up));
        if (d < held + up + TUCK) g.drawImage(image, x, y, wide, tall, left, foot - held + d, wide, tall);
      };
      const put = (n, at, under) => {
        const [x, y, wide, tall, cx, held] = all.things[n];
        stand(back, x, y, wide, tall, Math.round(at) - cx, Math.round(at), held, under);
      };
      if (this.beside > 0.01) put(by[0], this.spot, 1 - this.beside);
      const gone = roll * drift;
      for (let i = Math.floor((from + gone) / apart) - 1; i <= Math.ceil((to + gone) / apart) + 1; i++) {
        if (hash(i, 1) > 0.92) continue;
        put(((i * 2 + (hash(Math.floor(i / 3), 2) > 0.5 ? 1 : 0)) % 3 + 3) % 3, i * apart + hash(i, 3) * apart * 0.6 - gone, this.calm);
      }
      strip(back, all.ground);
      // The same ground again, from under its feet down, and what stands in front of them.
      strip(front, all.ground, all.ground[5] + 1);
      if (all.each) {
        // Every other one stands behind it. Once it has settled, none is left right where it lies.
        const [, y, wide, tall, , held] = all.front;
        for (let turn = Math.floor((from + roll) / wide); turn * wide - roll < to; turn++) all.each.forEach(([x, w], i) => {
          const left = turn * wide + x - roll, c = left + (w >> 1);
          if (c > from && c < to) stand(i % 2 ? back : front, x, y, w, tall, left, c, held, Math.abs(c - at) < 24 ? this.calm : 0);
        });
      } else if (all.front) strip(front, all.front);
      if (all.foam) {
        const [x, y, wide, tall, cx, held] = all.foam;
        front.drawImage(image, x, y, wide, tall, Math.round(at) - cx, foot - held + Math.round(this.drop(at)) + 1, wide, tall);
      }
      // Beside the bar's round corners there's nothing below its top line.
      const round = Math.ceil(this.corner);
      for (const g of [back, front]) { g.clearRect(0, ROWS - TUCK, round, TUCK); g.clearRect(this.columns - round, ROWS - TUCK, round, TUCK); }
    }
  }

  // ---- What moves, moves here ----

  const moving = new Set();
  let raf = 0, last = 0;
  const wake = (it) => { moving.add(it); if (!raf) { last = 0; raf = requestAnimationFrame(tick); } };
  function tick(now) {
    const dt = last ? Math.min((now - last) / 1000, 0.05) : 1 / 60;
    last = now;
    for (const it of [...moving]) if (it.frame(dt) === false) moving.delete(it);
    raf = moving.size ? requestAnimationFrame(tick) : 0;
  }

  /** When the page goes dark or light, its land goes with it. A thread that's been thrown away isn't kept for this. */
  const follow = (perch) => {
    const it = new WeakRef(perch), look = () => { const p = it.deref(); if (p && p.film.light !== p.light) p.look({}); };
    nights.addEventListener("change", look);
    new MutationObserver(look).observe(document.documentElement, { attributeFilter: ["data-theme", "class", "style"] });
  };

  // ---- The animal ----

  /** One for each thread. `x` and `y` are where its middle and its feet go, and `col` and `row` that same point in its film. */
  class Perch {
    constructor({ root, animal, light }) {
      Object.assign(this, { root, name: animal, wants: light, x: 0, y: 0, z: 1, col: 0, row: 0, vx: 0, vy: 0, turn: false, off: false, pace: 0 });
      this.list = root.querySelector(".hw-messages");
      this.bar = root.querySelector(".hw-composer");
      this.canvas = Object.assign(document.createElement("canvas"), { ariaHidden: "true" });
      this.zero = document.createElement("i");
      this.stage = Object.assign(document.createElement("div"), { className: "hw-perch" });
      this.stage.append(this.canvas, this.zero);
      root.querySelector(".hw-dock").prepend(this.stage);
      root.setAttribute("data-perch", "");
      this.land = new Land(this.canvas);
      this.be();
      const seen = new ResizeObserver(() => { if (!this.turn && !moving.has(this)) this.settle(); });
      // Its outside, since a taller bar changes the room inside it, and that would send this round twice.
      seen.observe(this.list, { box: "border-box" });
      seen.observe(this.bar, { box: "border-box" });
      follow(this);
    }

    // ---- Which animal, and in what light ----

    be() {
      if (this.film) this.film.remove();
      this.stale = false;
      this.film = Object.assign(document.createElement("halfwild-animal"), { name: this.name, light: this.light, ariaHidden: "true" });
      this.film.className = "hw-reel";
      this.stage.append(this.film);
      this.settle();
    }
    /** Another animal or light. One that's on its way takes the light at once, and finishes before another has its place. */
    look({ animal = this.name, light = this.wants }) {
      const same = animal === this.film.name;
      Object.assign(this, { name: animal, wants: light });
      if (!this.turn && !moving.has(this)) return this.be();
      if (same) this.film.light = this.light;
      this.stale = !same;
    }
    get body() { return BODY[this.film.name]; }
    /** Its land goes with the page: a noon meadow at the foot of a dark page is a lamp in your eyes. */
    get light() {
      if (this.wants) return this.wants;
      const says = getComputedStyle(this.root).colorScheme, hour = Halfwild.light();
      return says === "dark" || (says.includes("dark") && (!says.includes("light") || nights.matches)) || hour === "night" ? "dusk" : hour;
    }
    get ready() { return !!(this.film.got && this.film.shades && this.film.reader); }
    get still() { return this.film.phase === "rest" || this.film.phase === "settled"; }
    get shown() { return this.root.isConnected && !!this.list.offsetHeight; }
    /** The animal alone: what joins on to it in its film, and nothing that goes past. */
    alone() {
      const { width, height } = this.film.got.reel, { pixels } = this.film.reader, { shades } = this.film, [from, to] = this.body.own;
      if (!this.cut || this.cut.width !== width || this.cut.height !== height) {
        this.cut = Object.assign(document.createElement("canvas"), { width, height });
        this.image = new ImageData(width, height);
      }
      const out = new Uint32Array(this.image.data.buffer), group = new Int16Array(width * height), stack = [];
      const solid = (p) => shades[pixels[p]] >>> 25;
      let best = 0, most = 0, id = 0;
      for (let s = 0; s < group.length; s++) {
        const sx = s % width;
        if (group[s] || sx < from || sx > to || !solid(s)) continue;
        let n = 0;
        id++;
        stack.push(s);
        group[s] = id;
        while (stack.length) {
          const p = stack.pop(), x = p % width, y = (p / width) | 0;
          n++;
          for (let Y = Math.max(0, y - 1); Y <= Math.min(height - 1, y + 1); Y++) for (let X = Math.max(from, x - 1); X <= Math.min(to, x + 1); X++) {
            const q = Y * width + X;
            if (!group[q] && solid(q)) { group[q] = id; stack.push(q); }
          }
        }
        if (n > most) { most = n; best = id; }
      }
      for (let i = 0; i < out.length; i++) out[i] = best && group[i] === best ? shades[pixels[i]] : 0;
      this.cut.getContext("2d").putImageData(this.image, 0, 0);
      return this.cut;
    }

    // ---- Where it is ----

    /** How many of the screen's own pixels there are to one of its art pixels. Always a whole number. */
    get up() { return Math.max(1, Math.round(this.body.size * (devicePixelRatio || 1))); }
    /** The point of its film that goes where `place` says: its middle, and its feet. */
    hold() {
      const { run, sit, on, rest } = this.body, out = this.film.phase === "working", box = out ? run : sit;
      return { col: (box[0] + box[2]) / 2, row: out ? (on === undefined ? run[3] + 4 : on) : rest || sit[3] };
    }
    place(dt = 0) {
      const dock = this.zero.getBoundingClientRect(), bar = this.bar.getBoundingClientRect(), left = bar.left - dock.left, half = 26 * this.body.size;
      if (!this.at) this.at = 0.14;
      // It's really on its way: quick at first, then slower the longer it takes, and never at the end.
      if (this.turn && !this.off) this.at += (0.86 - this.at) * (1 - Math.exp(-dt / 9));
      const lift = this.land.columns ? this.land.lift((this.x - left) / this.unit) * this.unit : 0;
      return { x: left + half + (bar.width - 2 * half) * this.at, y: bar.top - dock.top - lift };
    }
    /** Its land is as wide as the bar, on the same grid as the animal. */
    ground(dt, by = 0) {
      const it = this.land, dpr = devicePixelRatio || 1, bar = this.bar.getBoundingClientRect(), { up } = this;
      if (!bar.width) return true;
      // It's cut along the bar's own outline, so none of it ever shows in the bar.
      const dock = this.stage.offsetParent.getBoundingClientRect(), w = bar.width, r = Math.min(parseFloat(getComputedStyle(this.bar).borderTopLeftRadius) || 0, bar.height / 2);
      Object.assign(this.stage.style, {
        left: bar.left - dock.left + "px", top: bar.top - dock.top + "px", width: w + "px", height: r + "px",
        clipPath: `path("M0 -3000H${w}V${r}A${r} ${r} 0 0 0 ${w - r} 0H${r}A${r} ${r} 0 0 0 0 ${r}Z")`,
      });
      const zero = this.zero.getBoundingClientRect(), px = (n) => Math.round(n * dpr) / dpr, left = bar.left - zero.left, at = ((this.x - left) * dpr) / up;
      Object.assign(it, { name: this.film.name, light: this.film.light, hidden: this.canvas.hidden });
      it.fit(w, up, dpr);
      this.unit = up / dpr;
      it.corner = r / this.unit;
      const there = it.step(dt, { at, by, wide: this.turn, quick: this.off });
      for (const c of [it.back, it.front]) c.style.transform = `translate(${px(left)}px, ${px(bar.top - zero.top - (ROWS - TUCK) * this.unit)}px)`;
      it.draw(at);
      return there;
    }
    /** Where it belongs, at once. In a new thread it's in its window, so there's none here. */
    settle() {
      if (!this.shown) return;
      this.canvas.hidden = this.land.hidden = !!this.root.querySelector(".hw-home");
      if (this.stale || (this.ready && !this.still)) return this.be();
      if (this.canvas.hidden) return;
      if (!this.ready) return void this.wait().then((yes) => { if (yes && !this.turn) this.settle(); });
      this.x = this.place().x;
      this.ground(0);
      Object.assign(this, this.place(), this.hold(), { z: 1, vx: 0, vy: 0, vcol: 0, vrow: 0, vz: 0 });
      this.draw();
    }
    /** Until its film's here. No, when there isn't one. */
    async wait() {
      for (const film = this.film; film === this.film && this.root.isConnected; await new Promise((on) => setTimeout(on, 40))) {
        if (this.ready) return true;
        if (film.failed) return false;
        film.addEventListener("failed", () => { film.failed = true; }, { once: true });
      }
      return false;
    }

    // ---- A turn ----

    /** Off it goes. `from` is where a new thread's window was, when it's leaving one. */
    async begin(from) {
      this.turn = true;
      if (this.stale || this.film.light !== this.light) this.be();
      if (!(await this.wait()) || !this.turn) return;
      if (calm.matches) return this.settle();
      this.film.state = "working";
      this.canvas.hidden = false;
      if (from && from.width) {
        // It leaves the picture from the very spot it was sitting on.
        const box = this.zero.getBoundingClientRect(), art = Math.max(from.width / 128, from.height / 117), [dx, dy] = this.body.home;
        Object.assign(this, this.hold(), { vcol: 0, vrow: 0, vx: 0, vy: 0, vz: 0, z: art / (this.up / (devicePixelRatio || 1)), beat: 0.13 });
        this.x = from.left - box.left + (from.width - 128 * art) / 2 + (this.col + 0.5 + dx) * art;
        this.y = from.bottom - box.top - 117 * art + (this.row + 1 + dy) * art;
      } else if (this.at > 0.3 && !calm.matches) this.off = true;
      wake(this);
    }
    /** The answer's in, or there won't be one. */
    end() {
      this.turn = this.off = false;
      this.film.state = "landed";
      wake(this);
    }
    frame(dt) {
      if (!this.shown) return this.turn && this.root.isConnected ? undefined : false;
      if (!this.ready) return this.turn ? undefined : false;
      const moved = this.film.moved, was = this.x;
      if (!this.still) this.film.go(dt);
      if (this.beat > 0 && !calm.matches) {
        // A beat on the spot, wings up, while its picture clears.
        this.beat -= dt;
        this.ground(dt);
        return void this.draw();
      }
      const to = this.place(dt);
      if (this.off) {
        // For another message it goes off one end of the bar, and comes back on at the other.
        const bar = this.bar.getBoundingClientRect(), left = bar.left - this.zero.getBoundingClientRect().left, edge = 14 * this.body.size;
        this.vx = Math.min((this.vx || 0) + 1500 * dt, 760);
        this.x += this.vx * dt;
        if (this.x > left + bar.width - edge) { this.x = left + edge; this.at = 0.12; this.off = false; }
      } else {
        spring(this, "x", to.x, dt, 30);
        spring(this, "y", to.y, dt, 60);
      }
      // The land goes by as fast as its feet do, less what it has moved along by itself, so no paw slips.
      const own = LAND[this.film.name].slow, film = Math.max(0, this.film.moved - moved);
      this.pace += ((this.turn ? 1 : 0) - this.pace) * (1 - Math.exp(-dt * 3));
      const set = this.ground(dt, Math.max(0, (own ? own * this.pace * dt : film) - (this.off ? 0 : Math.max(0, this.x - was) / this.unit)));
      if (this.off || !this.turn) this.y = to.y;
      const held = this.hold();
      spring(this, "col", held.col, dt, 40);
      spring(this, "row", held.row, dt, 40);
      spring(this, "z", 1, dt, 60);
      this.draw();
      const there = Math.hypot(this.x - to.x, this.y - to.y) < 0.2 && Math.abs(this.vx) + Math.abs(this.vy) < 1 && Math.abs(this.z - 1) < 0.002 && Math.abs(this.col - held.col) + Math.abs(this.row - held.row) < 0.05;
      if (!this.turn && this.still && there && set) { Object.assign(this, to, held, { z: 1 }); this.draw(); if (this.stale) this.be(); return false; }
    }
    draw() {
      const film = this.alone(), dpr = devicePixelRatio || 1, { canvas, up } = this, width = film.width * up, height = film.height * up;
      if (canvas.width !== width || canvas.height !== height) {
        Object.assign(canvas, { width, height });
        Object.assign(canvas.style, { width: width / dpr + "px", height: height / dpr + "px" });
      }
      const g = canvas.getContext("2d");
      g.imageSmoothingEnabled = false;
      g.clearRect(0, 0, width, height);
      g.drawImage(film, 0, 0, width, height);
      const px = (n) => Math.round(n * dpr) / dpr, ax = ((this.col + 0.5) * up) / dpr, ay = ((this.row + 1) * up) / dpr;
      canvas.style.transformOrigin = `${ax}px ${ay}px`;
      canvas.style.transform = `translate(${px(this.x - ax)}px, ${px(this.y - ay)}px)${Math.abs(this.z - 1) > 0.002 ? ` scale(${this.z})` : ""}`;
    }
  }
  Halfwild.perch = (options) => new Perch(options);
})();
