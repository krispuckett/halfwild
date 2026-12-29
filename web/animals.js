/* Halfwild's eight animals, for any web page. No dependencies. MIT License.

   <script src="animals.js"></script>
   <halfwild-animal name="wren" state="working"></halfwild-animal>

   name    wren, crow, whale, dolphin, wolf, lion, bat or corgi
   state   rest      at home and still (the usual one)
           working   on its way, for as long as the agent works
           landed    comes down within about a second, settles, and stays. Fires a "landed" event once it's still
   light   dawn, day, dusk or night. Left out, it follows the clock
   view    card      the wide one, 290 by 120 art pixels (the usual one)
           home      its window in a new thread, 128 by 117, always still

   It fills the box you give it and loads its film from animals/ beside this file, the first time it's needed.
   With Reduce Motion on, it's always the animal at rest. */
(() => {
  const Halfwild = (window.Halfwild = window.Halfwild || {});
  Halfwild.films = Halfwild.films || {};
  Halfwild.animals = [
    { id: "wren", name: "Wren" }, { id: "crow", name: "Crow" }, { id: "whale", name: "Whale" }, { id: "dolphin", name: "Dolphin" },
    { id: "wolf", name: "Wolf" }, { id: "lion", name: "Lion" }, { id: "bat", name: "Bat" }, { id: "corgi", name: "Corgi" },
  ];
  const HERE = new URL("animals/", document.currentScript ? document.currentScript.src : document.baseURI).href;
  const LIGHTS = ["night", "dawn", "day", "dusk"], COLUMNS = 290, ROWS = 120;
  const still = matchMedia("(prefers-reduced-motion: reduce)");

  /** Which light the hour has: the sun rises at six and sets at six. */
  Halfwild.light = (date = new Date()) => {
    const hour = date.getHours() + date.getMinutes() / 60, sun = 52 * Math.sin((Math.PI * (hour - 6)) / 12);
    return sun > 4 ? "day" : sun < -6 ? "night" : hour < 12 ? "dawn" : "dusk";
  };

  // ---- Files: a film is a script, so a page opened from a folder can load it too ----

  const kept = new Map();
  const once = (key, make) => {
    if (!kept.has(key)) {
      const it = make();
      kept.set(key, it);
      it.catch(() => kept.delete(key));
    }
    return kept.get(key);
  };
  const picture = (name, file) => once(name + "/" + file, () => new Promise((yes, no) => {
    const image = new Image();
    image.onload = () => yes(image);
    image.onerror = () => no(new Error("Halfwild: no " + image.src));
    image.src = HERE + name + "/" + file + ".png";
  }));
  const film = (name) => once(name, async () => {
    if (!Halfwild.films[name]) await new Promise((yes, no) => {
      const script = document.createElement("script");
      script.src = HERE + name + ".js";
      script.onload = yes;
      script.onerror = () => no(new Error("Halfwild: no " + script.src));
      document.head.append(script);
    });
    const { pack, ...facts } = Halfwild.films[name];
    const zipped = Uint8Array.from(atob(pack), (c) => c.charCodeAt(0));
    const bytes = await new Response(new Blob([zipped]).stream().pipeThrough(new DecompressionStream("gzip"))).arrayBuffer();
    return { ...facts, ...parse(bytes) };
  });

  // ---- The film: tools/record/pack.py says how it's written ----

  function parse(buffer) {
    const view = new DataView(buffer), bytes = new Uint8Array(buffer), u16 = (i) => view.getUint16(i, true);
    const width = u16(0), height = u16(2), colors = u16(6), wide = bytes[9];
    let at = 10 + colors * 16;
    const lengths = [0, 1, 2, 3, 4, 5].map((i) => view.getUint32(at + i * 4, true));
    at += 24;
    const [shifts, runs, skips, news, low, high] = lengths.map((n) => bytes.subarray(at, (at += n)));
    // One table of whole pixels for each light.
    const table = LIGHTS.map((_, light) => {
      const out = new Uint32Array(colors), raw = new Uint8Array(out.buffer);
      for (let c = 0; c < colors; c++) for (let i = 0; i < 4; i++) raw[c * 4 + i] = bytes[10 + c * 16 + light * 4 + i];
      return out;
    });
    return { width, height, wide, table, shifts: new Int8Array(shifts.buffer, shifts.byteOffset, shifts.length), runs, skips, news, low, high };
  }

  /** One reading of a film. `frame` is the next to be read; `pixels` is the last one that was. */
  function reader(film) {
    const { width, height } = film, pixels = new Uint16Array(width * height);
    let frame = 0, skip = 0, count = 0, value = 0, first = null;
    const it = {
      pixels,
      get frame() { return frame; },
      step() {
        for (let y = 0; y < height; y++) {
          const by = film.shifts[frame * height + y], row = y * width;
          if (by > 0) { pixels.copyWithin(row, row + by, row + width); pixels.fill(0, row + width - by, row + width); }
          else if (by < 0) { pixels.copyWithin(row - by, row, row + width + by); pixels.fill(0, row, row - by); }
        }
        let p = 0;
        for (let left = film.runs[frame * 2] | (film.runs[frame * 2 + 1] << 8); left > 0; left--) {
          let n = film.skips[skip++];
          if (n > 127) n = (n & 127) | (film.skips[skip++] << 7);
          p += n;
          n = film.news[count++];
          if (n > 127) n = (n & 127) | (film.news[count++] << 7);
          for (; n > 0; n--, value++) pixels[p++] = film.low[value] | (film.wide ? film.high[value] << 8 : 0);
        }
        // The loop starts here, and comes back here.
        if (++frame === 2 && !first) first = { pixels: pixels.slice(), skip, count, value };
      },
      /** Back to the loop's first frame. */
      again() { pixels.set(first.pixels); frame = 2; ({ skip, count, value } = first); },
      /** On to a landing, straight from the frame of the loop it leaves. */
      land(k) { frame = 1 + film.loop + k * film.landing; [skip, count, value] = film.cues[k]; },
    };
    it.step();
    return it;
  }

  const canvas = (width, height) => Object.assign(document.createElement("canvas"), { width, height });

  class Animal extends HTMLElement {
    static observedAttributes = ["name", "state", "light", "view"];

    constructor() {
      super();
      this.attachShadow({ mode: "open" }).innerHTML =
        "<style>:host{display:block;position:relative;overflow:hidden}:host([hidden]){display:none}canvas{position:absolute;inset:0;width:100%;height:100%}</style><canvas></canvas>";
      this.out = this.shadowRoot.querySelector("canvas");
      this.flat = canvas(COLUMNS, ROWS);
      this.tick = this.tick.bind(this);
      this.load = this.load.bind(this);
      this.size = new ResizeObserver(() => this.draw());
      this.seen = new IntersectionObserver(([entry]) => { this.visible = entry.isIntersecting; this.wake(); });
    }
    connectedCallback() {
      if (!this.hasAttribute("role")) this.setAttribute("role", "img");
      this.size.observe(this);
      this.seen.observe(this);
      still.addEventListener("change", this.load);
      this.clock = setInterval(() => this.getAttribute("light") || this.load(), 60000);
      this.load();
    }
    disconnectedCallback() {
      this.size.disconnect();
      this.seen.disconnect();
      still.removeEventListener("change", this.load);
      clearInterval(this.clock);
      cancelAnimationFrame(this.raf);
      this.raf = 0;
    }
    attributeChangedCallback(name, was, now) { if (this.isConnected && was !== now) this.load(); }

    get name() { const id = this.getAttribute("name"); return Halfwild.animals.some((a) => a.id === id) ? id : "wren"; }
    set name(id) { this.setAttribute("name", id); }
    get state() { return this.getAttribute("state") || "rest"; }
    set state(state) { this.setAttribute("state", state); }
    get light() { const light = this.getAttribute("light"); return LIGHTS.includes(light) ? light : Halfwild.light(); }
    set light(light) { light ? this.setAttribute("light", light) : this.removeAttribute("light"); }

    /** Gets what the attributes ask for, then shows it. What was there stays until the new one is ready. */
    async load() {
      const { name, light } = this, wanted = (this.wanted = {}), home = this.getAttribute("view") === "home";
      if (!this.hasAttribute("aria-label") || this.labelled) {
        this.labelled = true;
        this.setAttribute("aria-label", Halfwild.animals.find((a) => a.id === name).name);
      }
      try {
        const got = home ? { rest: await picture(name, "rest-" + light) } : await (async () => {
          const [behind, reel] = await Promise.all([picture(name, "home-" + light), film(name)]);
          return { behind, reel, land: reel.land ? await picture(name, "land-" + light) : null };
        })();
        if (this.wanted !== wanted) return;
        if (got.reel && (!this.got || this.got.reel !== got.reel)) this.start(got.reel);
        this.got = got;
        this.shades = got.reel && got.reel.table[LIGHTS.indexOf(light)];
      } catch (error) {
        if (this.wanted === wanted) this.dispatchEvent(new CustomEvent("failed", { detail: error }));
        return console.error(error);
      }
      if (this.got.reel) this.change();
      this.draw();
      this.wake();
    }
    start(reel) {
      this.reader = reader(reel);
      this.film = canvas(reel.width, reel.height);
      this.image = new ImageData(reel.width, reel.height);
      this.phase = "rest";
      this.time = this.moved = 0;
      this.sunk = 0;
    }
    /** Takes up the state it was given. */
    change() {
      const { reel } = this.got, state = still.matches ? "rest" : this.state;
      if (state === "working" && this.phase !== "working") {
        // Off again after a landing: the old picture melts into the new one.
        if (this.phase !== "rest" || this.shown) { this.old = canvas(COLUMNS, ROWS); this.old.getContext("2d").drawImage(this.flat, 0, 0); this.melt = 1; }
        if (this.reader.frame > 1) this.reader.again(); else this.reader.step();
        this.phase = "working";
        this.time = this.moved = 0;
        this.sunk = reel.sink;
      } else if (state === "rest" && this.phase !== "rest") {
        this.start(reel);
      } else if (this.state === "landed" && this.phase === "rest") {
        // It's down already, or it never left.
        queueMicrotask(() => this.dispatchEvent(new CustomEvent("landed")));
      }
    }

    wake() {
      if (!this.raf && this.visible && this.isConnected && this.reader && (this.phase === "working" || this.phase === "landing")) {
        this.last = 0;
        this.raf = requestAnimationFrame(this.tick);
      }
    }
    tick(now) {
      this.raf = 0;
      const step = this.last ? Math.min((now - this.last) / 1000, 0.1) : 0;
      this.last = now;
      this.go(step);
      this.draw();
      if (this.visible && this.phase !== "settled" && this.phase !== "rest") this.raf = requestAnimationFrame(this.tick);
      else if (this.phase === "settled") this.dispatchEvent(new CustomEvent("landed"));
    }
    go(step) {
      const { reel } = this.got, { reader } = this, speed = reel.speed;
      this.time += step;
      if (this.melt) this.melt = Math.max(0, this.melt - step / 0.24);
      if (this.phase === "working") {
        const frames = Math.floor((this.time / reel.seconds) * reel.loop), fifth = reel.loop / 5;
        // `reader.frame - 2` is the frame of the loop on show.
        while (this.count(reader) < frames) {
          const next = reader.frame - 1;
          if (this.state === "landed" && next % fifth === 0) {
            reader.land((next / fifth) % 5);
            reader.step();
            this.phase = "landing";
            this.time = 0;
            this.from = (next / reel.loop) * reel.seconds * speed;
            break;
          }
          if (next === reel.loop) { reader.again(); this.time -= reel.seconds; break; }
          reader.step();
        }
        this.moved = this.time * speed;
      }
      if (this.phase === "landing") {
        const end = Math.min(Math.floor(this.time * 60), reel.landing - 1);
        while ((reader.frame - 2 - reel.loop) % reel.landing < end) reader.step();
        const t = Math.min(this.time, 1.5), u = Math.min(Math.max((this.time - 0.1) / 0.9, 0), 1);
        this.moved = this.from + speed * (t - (t * t) / 3);
        this.sunk = reel.sink * (1 - u * u * (3 - 2 * u));
        if (end === reel.landing - 1) this.phase = "settled";
      }
    }
    count(reader) { return reader.frame - 2; }

    draw() {
      const box = this.getBoundingClientRect(), ratio = window.devicePixelRatio || 1, got = this.got;
      const width = Math.round(box.width * ratio), height = Math.round(box.height * ratio);
      if (!got || !width || !height) return;
      let from = got.rest, columns = 128, rows = 117;
      if (!from) { this.paint(); from = this.flat; columns = COLUMNS; rows = ROWS; this.shown = true; }
      if (this.out.width !== width || this.out.height !== height) Object.assign(this.out, { width, height });
      // It covers the box from its bottom left corner, as the app's card does; the window keeps to its middle.
      const art = Math.max(width / columns, height / rows), whole = Math.ceil(art - 0.01), context = this.out.getContext("2d");
      const x = got.rest ? Math.round((width - columns * art) / 2) : 0, y = height - rows * art;
      let sharp = from;
      if (Math.abs(art - whole) > 0.01) {
        // Between whole sizes, some art pixels would be wider than others and shimmer. Drawn up a whole number of times
        // and then brought down, they're all the same.
        sharp = this.big && this.big.width === columns * whole ? this.big : (this.big = canvas(columns * whole, rows * whole));
        const up = sharp.getContext("2d");
        up.imageSmoothingEnabled = false;
        up.drawImage(from, 0, 0, sharp.width, sharp.height);
      }
      context.imageSmoothingEnabled = sharp !== from;
      context.imageSmoothingQuality = "high";
      context.drawImage(sharp, x, y, columns * art, rows * art);
    }
    /** The card, one pixel to an art pixel: its home, the land going by, then the animal. */
    paint() {
      const { behind, land, reel } = this.got, context = this.flat.getContext("2d"), { pixels } = this.reader, { shades } = this;
      const last = Math.round(behind.height / ROWS) - 1, line = reel.sink ? Math.min(Math.round((reel.sink - this.sunk) / 4), last) : 0;
      context.imageSmoothingEnabled = false;
      context.drawImage(behind, 0, line * ROWS, COLUMNS, ROWS, 0, 0, COLUMNS, ROWS);
      if (land) for (let x = -(Math.floor(this.moved) % reel.land); x < COLUMNS; x += reel.land) context.drawImage(land, x, ROWS - reel.band);
      const out = new Uint32Array(this.image.data.buffer);
      for (let i = 0; i < out.length; i++) out[i] = shades[pixels[i]];
      this.film.getContext("2d").putImageData(this.image, 0, 0);
      context.drawImage(this.film, 0, reel.top);
      if (this.melt) { context.globalAlpha = this.melt; context.drawImage(this.old, 0, 0); context.globalAlpha = 1; }
    }
  }
  customElements.define("halfwild-animal", Animal);
})();
