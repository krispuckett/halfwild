/* Halfwild's parts at work: a thread that sends, streams a reply and draws its cards. MIT License. No dependencies.
   Load animals.js first. KIT.md says how to use each of these.

   Halfwild.thread(options)    a whole thread, with its composer
   Halfwild.card(data, does)   one card, or null for a kind it doesn't know
   Halfwild.working(options)   the working card
   Halfwild.markdown(text)     a reply's words as safe HTML
   Halfwild.read(response)     the events of a reply from a server
   Halfwild.settle(root, does) redraws a list, and its lines move to their new places
   Halfwild.glide(root)        one soft fill that moves to whatever's picked */
(() => {
  const Halfwild = (window.Halfwild = window.Halfwild || {});

  /** An element: el("p", "hw-status", "Working"), or with attributes and children. Words are always set as words. */
  const el = (tag, className, ...inside) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    for (const it of inside) {
      if (it == null || it === false) continue;
      if (typeof it === "object" && !(it instanceof Node)) {
        for (const [key, value] of Object.entries(it)) {
          if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
          else if (value === true) node.setAttribute(key, "");
          else if (value != null && value !== false) node.setAttribute(key, value);
        }
      } else node.append(it);
    }
    return node;
  };
  const icon = (name) => el("span", "hw-icon", { "data-icon": name, "aria-hidden": "true" });
  Halfwild.el = el;
  Halfwild.icon = icon;
  const count = (n, one) => `${n} ${one}${n === 1 ? "" : "s"}`;
  const lasting = (s) => (s < 60 ? count(s, "second") : count(Math.round(s / 60), "minute"));

  // ---- Motion ----

  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  /** Plays `frames` at one of the speeds in tokens.css. With Reduce Motion on, nothing moves. */
  const move = (node, frames, speed = "--hw-spring") => {
    if (calm.matches) return null;
    const [, time, easing] = getComputedStyle(document.documentElement).getPropertyValue(speed).trim().match(/^([\d.]+)s\s+(.+)$/s) || [0, 0.2, "ease-out"];
    try { return node.animate(frames, { duration: time * 1000, easing, id: "hw" }); } catch { return node.animate(frames, { duration: time * 1000, easing: "ease-out", id: "hw" }); }
  };
  Halfwild.move = move;

  /** Runs `change`, which redraws what's in `root`. A line that's in both, by its data-key, moves from where it was, and a new one fades in. */
  Halfwild.settle = (root, change) => {
    const lines = () => [...root.querySelectorAll("[data-key]")].filter((node) => node.getClientRects().length), top = (node) => node.getBoundingClientRect().top;
    if (calm.matches || !root.getClientRects().length) return change();
    const were = new Map(lines().map((node) => [node.dataset.key, top(node)]));
    lines().forEach((node) => node.getAnimations().forEach((a) => a.id === "hw" && a.cancel()));
    change();
    const now = lines().map((node) => [node, top(node)]);
    for (const [node, at] of now) {
      const by = were.get(node.dataset.key) - at;
      if (isNaN(by)) move(node, [{ opacity: 0 }, { opacity: 1 }], "--hw-fade");
      else if (Math.abs(by) > 0.5) move(node, [{ translate: `0 ${by}px` }, { translate: "0 0" }]);
    }
  };

  /** Draws what's picked in `root` as one fill that moves. Gives back a function to call after you redraw or pick another. */
  Halfwild.glide = (root, picked = '[aria-current="true"], label:has(:checked)') => {
    const fill = el("span", "hw-fill", { "aria-hidden": "true" });
    let was = null;
    const draw = (moves = true) => {
      const it = root.querySelector(picked), box = it && it.getBoundingClientRect();
      if (!box || !box.width) { was = null; fill.remove(); return; }
      if (fill.parentNode !== root) root.append(fill);
      // Where it comes to rest, when its line is still on the move.
      const line = it.closest("[data-key]"), moved = (line && parseFloat(getComputedStyle(line).translate.split(" ")[1])) || 0;
      const edge = root.getBoundingClientRect(), px = (n) => Math.round(n * 10) / 10 + "px";
      const now = { translate: `${px(box.left - edge.left + root.scrollLeft)} ${px(box.top - moved - edge.top + root.scrollTop)}`, width: px(box.width), height: px(box.height) };
      if (was && was.translate === now.translate && was.width === now.width && was.height === now.height) return;
      Object.assign(fill.style, now, { borderRadius: getComputedStyle(it).borderRadius });
      if (moves) move(fill, was ? [was, now] : [{ opacity: 0 }, { opacity: 1 }], was ? "--hw-spring" : "--hw-fade");
      was = now;
    };
    root.dataset.glide = "";
    root.addEventListener("change", () => draw());
    new ResizeObserver(() => draw(false)).observe(root);
    draw(false);
    return draw;
  };

  // ---- Words ----

  /** The markdown a reply uses, built from elements: nothing in it can become a tag or a script. */
  Halfwild.markdown = (text) => {
    const out = document.createDocumentFragment(), lines = text.replace(/\r/g, "").split("\n");
    const cells = (line) => line.trim().replace(/^\||\|$/g, "").split("|").map((c) => c.trim());
    const item = /^\s*([-*•]|\d+[.)])\s+/, starts = /^(#{1,4}\s|```|>|\s*([-*•]|\d+[.)])\s)/;
    for (let i = 0; i < lines.length; ) {
      const line = lines[i];
      if (!line.trim()) { i++; continue; }
      if (line.startsWith("```")) {
        const code = [];
        for (i++; i < lines.length && !lines[i].startsWith("```"); i++) code.push(lines[i]);
        i++;
        out.append(el("pre", "", { tabindex: "0" }, el("code", "", code.join("\n"))));
      } else if (/^#{1,4}\s/.test(line)) {
        out.append(el("h" + Math.min(line.match(/^#+/)[0].length + 1, 4), "", inline(line.replace(/^#+\s+/, ""))));
        i++;
      } else if (line.startsWith(">")) {
        const said = [];
        for (; i < lines.length && lines[i].startsWith(">"); i++) said.push(lines[i].replace(/^>\s?/, ""));
        out.append(el("blockquote", "", inline(said.join(" "))));
      } else if (item.test(line)) {
        const numbered = /^\s*\d/.test(line), list = el(numbered ? "ol" : "ul", "", numbered && { start: parseInt(line.trim(), 10) });
        for (; i < lines.length && item.test(lines[i]); i++) list.append(el("li", "", inline(lines[i].replace(item, ""))));
        out.append(list);
      } else if (line.includes("|") && /^[\s|:-]+$/.test(lines[i + 1] || "") && lines[i + 1].includes("-")) {
        const head = el("tr", ""), body = el("tbody", "");
        cells(line).forEach((c) => head.append(el("th", "", { scope: "col" }, inline(c))));
        for (i += 2; i < lines.length && lines[i].includes("|"); i++) body.append(el("tr", "", ...cells(lines[i]).map((c) => el("td", "", inline(c)))));
        out.append(el("div", "hw-table", { tabindex: "0" }, el("table", "", el("thead", "", head), body)));
      } else {
        const words = [line];
        for (i++; i < lines.length && lines[i].trim() && !starts.test(lines[i]); i++) words.push(lines[i]);
        out.append(el("p", "", inline(words.join(" "))));
      }
    }
    return out;
  };
  function inline(text) {
    const out = document.createDocumentFragment(), marks = /`([^`]+)`|\*\*(.+?)\*\*|\[([^\]]+)\]\(([^)\s]+)\)|(?<![\w*])[*_](?![\s*_])(.+?)[*_](?!\w)/g;
    let at = 0;
    for (const m of text.matchAll(marks)) {
      out.append(text.slice(at, m.index));
      if (m[1]) out.append(el("code", "", m[1]));
      else if (m[2]) out.append(el("strong", "", inline(m[2])));
      // Only web addresses become links.
      else if (m[3]) out.append(/^https?:\/\//i.test(m[4]) ? el("a", "", { href: m[4], target: "_blank", rel: "noopener noreferrer" }, m[3]) : m[3]);
      else out.append(el("em", "", inline(m[5])));
      at = m.index + m[0].length;
    }
    out.append(text.slice(at));
    return out;
  }

  // ---- Cards ----

  /** A reply's card. `does.send(text)` says it for the person; `does.keep(data, on)` puts a to-do on their list, or takes it off. */
  Halfwild.card = (data, does = {}) => {
    const make = data && Object.hasOwn(kinds, data.type) && kinds[data.type], card = make && make(data, does);
    if (!card) console.warn(`Dropped a card of type "${data && data.type}": Halfwild.card doesn't know it, or a field is missing.`);
    return card || null;
  };
  const words = (list) => Array.isArray(list) && list.length > 0 && list.every((w) => typeof w === "string" && w);
  const kinds = {
    checklist({ title, items }, { send }) {
      if (!title || !words(items)) return null;
      const state = el("span", "", { role: "status" }, "Nothing checked"), done = el("button", "hw-word", { type: "button", disabled: true }, "Send");
      const boxes = items.map((item) => el("input", "", { type: "checkbox", "data-icon": "circle", value: item }));
      const ticked = () => boxes.filter((b) => b.checked);
      const card = el("div", "hw-card", { role: "group", "aria-label": title },
        el("h3", "hw-card-title", title),
        el("div", "hw-checks", ...boxes.map((box, i) => el("label", "hw-check", box, el("span", "", items[i])))),
        el("div", "hw-card-foot", state, done));
      card.addEventListener("change", ({ target }) => {
        target.dataset.icon = target.checked ? "checked" : "circle";
        if (!done.isConnected) return;
        state.textContent = ticked().length ? `${ticked().length} checked` : "Nothing checked";
        done.disabled = !ticked().length;
      });
      done.addEventListener("click", () => {
        if (send && send(`${title}, checked:\n${ticked().map((b) => "- " + b.value).join("\n")}`) === false) return;
        state.textContent = "Sent";
        done.remove();
      });
      return card;
    },
    choice({ question, options }, { send }) {
      if (!question || !words(options) || options.length < 2) return null;
      const buttons = options.map((option) => el("button", "hw-option", { type: "button", "aria-pressed": "false" }, option));
      const card = el("div", "hw-card", { role: "group", "aria-label": question }, el("p", "hw-question", question), el("div", "hw-options", ...buttons));
      card.addEventListener("click", ({ target }) => {
        const picked = target.closest(".hw-option");
        if (!picked || picked.disabled || (send && send(picked.textContent) === false)) return;
        picked.setAttribute("aria-pressed", "true");
        picked.append(icon("checked"));
        buttons.forEach((b) => (b.disabled = true));
      });
      return card;
    },
    reminder(data, { keep }) {
      if (!data.title) return null;
      let on = true;
      const state = el("span", "", { role: "status" }, "In To-dos"), word = el("button", "hw-word", { type: "button" }, "Undo");
      word.addEventListener("click", () => {
        on = !on;
        state.textContent = on ? "In To-dos" : "Removed";
        word.textContent = on ? "Undo" : "Add";
        if (keep) keep(data, on);
      });
      if (keep) keep(data, true);
      return el("div", "hw-card", { role: "group", "aria-label": data.title },
        el("div", "hw-reminder-head", el("div", "", el("h3", "hw-card-title", data.title), data.due && el("p", "hw-due", Halfwild.due(data.due))), icon("bell")),
        data.notes && el("p", "hw-notes", data.notes),
        el("div", "hw-card-foot", state, word));
    },
  };
  /** "2026-12-29T09:00" as "Tomorrow, 9:00 AM". */
  Halfwild.due = (due) => {
    const whole = !due.includes("T"), date = new Date(whole ? due + "T00:00" : due);
    if (isNaN(date)) return due;
    const days = Math.round((new Date(date).setHours(0, 0, 0, 0) - new Date().setHours(0, 0, 0, 0)) / 864e5), near = days > 1 && days < 7;
    const day = days === 0 ? "Today" : days === 1 ? "Tomorrow" : date.toLocaleDateString([], near ? { weekday: "long" } : { month: "short", day: "numeric" });
    return whole ? day : `${day}, ${date.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`;
  };

  // ---- The working card ----

  /** `{animal, question, status, started, light}`. Gives back `{element, status(text), answer(text), land(), stop()}`. */
  Halfwild.working = ({ animal = "wren", question = "", status = "Working", started = Date.now(), light } = {}) => {
    const doing = el("span", "hw-working-status", { role: "status" }, status), asked = el("span", "hw-working-question", question);
    // The clock counts for the eye. A screen reader hears the status when it changes.
    const clock = el("span", "hw-working-clock", { "aria-hidden": "true" });
    const said = el("div", "hw-working-words", doing, clock, asked);
    const film = el("halfwild-animal", "", { name: animal, state: "working", light, "aria-hidden": "true" });
    const card = el("div", "hw-working", { "data-state": "working" }, film, said);
    const tick = () => {
      const s = Math.max(0, Math.floor((Date.now() - started) / 1000));
      clock.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
    };
    tick();
    const timer = setInterval(tick, 1000);
    const it = {
      element: card,
      status(text) { if (text !== doing.textContent) { doing.textContent = text; move(doing, [{ opacity: 0 }, { opacity: 1 }], "--hw-fade"); } },
      answer(text) { said.replaceChildren(el("span", "hw-working-answer", { role: "status" }, text), clock); it.land(); },
      land() { clearInterval(timer); card.dataset.state = "landed"; film.setAttribute("state", "landed"); },
      stop() { clearInterval(timer); card.remove(); },
    };
    return it;
  };

  // ---- A thread ----

  /** `answer(text, signal)` gives the events of one reply, as Halfwild.read does. The rest is in KIT.md. */
  Halfwild.thread = ({ title, agent = "Halfwild", animal = "wren", light, answer, keep, messages = [], starters = [], buttons = {}, card: shown = true }) => {
    const heading = el("h1", "hw-title", title);
    const list = el("div", "hw-messages", { role: "log", "aria-label": "Messages", tabindex: "0" });
    const field = el("textarea", "", { rows: "1", placeholder: "Message this thread", "aria-label": "Message this thread" });
    const go = el("button", "hw-send", { type: "submit", "aria-label": "Send", disabled: true }, icon("arrow-up"));
    const composer = el("form", "hw-composer hw-glass", { "data-kind": "field" }, field, go);
    const root = el("section", "hw-thread", { "aria-label": title },
      el("header", "hw-header", buttons.left || el("span"), heading, buttons.right || el("span")), list, el("div", "hw-dock", composer));
    let turn = null, last = null, home = null, perch = null;

    // Follows the reply down, until the person scrolls up to read.
    let follow = true;
    const down = () => { if (follow) list.scrollTop = list.scrollHeight; };
    list.addEventListener("scroll", () => { follow = list.scrollHeight - list.scrollTop - list.clientHeight < 60; }, { passive: true });
    new ResizeObserver(down).observe(list, { box: "border-box" });
    // A taller composer moves the thread up with it.
    new ResizeObserver(() => { root.style.setProperty("--hw-composer", composer.offsetHeight + "px"); down(); }).observe(composer);

    const tell = (type, detail) => root.dispatchEvent(new CustomEvent(type, { detail }));
    const add = (node, arrives = true) => { if (arrives) node.classList.add("hw-arrives"); list.append(node); return node; };
    const bubble = (text) => el("p", "hw-bubble", el("span", "hw-spoken", "You: "), text);
    const show = (message, arrives) => {
      if (message.day) return add(el("p", "hw-day", message.day), arrives);
      if (message.role === "person") return add(bubble(message.text), arrives);
      return add(el("article", "hw-reply", el("p", "hw-reply-label", agent),
        message.markdown && el("div", "hw-prose", Halfwild.markdown(message.markdown)),
        ...(message.cards || []).map((data) => Halfwild.card(data, { send, keep })), message.markdown && copy(message.markdown)), arrives);
    };
    /** Under a reply while the pointer's on it. The words go as they came, in markdown. */
    const copy = (markdown) => {
      const it = el("button", "hw-copy", { type: "button", onclick: async () => {
        try { await navigator.clipboard.writeText(markdown); } catch { return; }
        it.textContent = "Copied";
        setTimeout(() => { it.textContent = "Copy"; }, 1600);
      } }, "Copy");
      return it;
    };

    /** With no card in the reply, one quiet line says what's going on. It makes way for the words, and comes back for the next step. */
    const line = (words, started, back) => {
      const said = el("span", "", { role: "status" }, words), clock = el("span", "hw-status-clock", { "aria-hidden": "true" }), it = el("p", "hw-status", said, clock);
      const timer = setInterval(() => { const s = Math.floor((Date.now() - started) / 1000); clock.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; }, 1000);
      const over = () => { clearInterval(timer); it.remove(); };
      return {
        element: it, land: over, stop: over,
        hush() { it.remove(); },
        status(text) { if (!it.isConnected) back(it); if (said.textContent !== text) { said.textContent = text; move(said, [{ opacity: 0 }, { opacity: 1 }], "--hw-fade"); } },
      };
    };
    /** The animal leaves a new thread's window, which clears from under it. */
    const leave = (film) => {
      const from = film.getBoundingClientRect();
      if (!from.width) return null;
      Object.assign(film.style, { position: "fixed", left: from.left + "px", top: from.top + "px", width: from.width + "px", height: from.height + "px", margin: 0, borderRadius: "var(--hw-radius-window)", pointerEvents: "none" });
      root.prepend(film);
      const clears = move(film, [{ opacity: 1, scale: 1 }, { opacity: 0, scale: 0.97 }], "--hw-press"), gone = () => film.remove();
      if (clears) clears.finished.then(gone, gone); else gone();
      return from;
    };

    /** Says it for the person. Gives back false when a reply is still on its way. */
    function send(text) {
      text = text.trim();
      if (!text || turn) return false;
      tell("sent", { text });
      const from = home && perch && leave(home.querySelector("halfwild-animal"));
      if (home) { home.remove(); home = null; }
      follow = true;
      const said = add(bubble(text), false);
      run(text, from);
      // It comes up out of the composer.
      const by = Math.max(14, composer.getBoundingClientRect().top - said.getBoundingClientRect().top);
      move(said, [{ opacity: 0, translate: `0 ${by}px` }, { opacity: 1, offset: 0.35 }, { opacity: 1, translate: "0 0" }]);
      return true;
    }
    async function run(text, from) {
      const stop = new AbortController(), started = Date.now(), steps = [];
      const mine = (turn = { stop });
      // One animal at a time: the last reply's goes as the next one sets off.
      if (last) last.stop();
      const inside = shown && !perch;
      const card = (last = inside ? Halfwild.working({ animal, light, question: text, status: "Sending", started }) : line("Sending", started, (it) => { reply.append(it); down(); }));
      const label = el("p", "hw-reply-label", agent), prose = el("div", "hw-prose hw-arrives"), reply = add(el("article", "hw-reply", { "aria-busy": "true" }, label, card.element));
      if (perch) perch.begin(from);
      let markdown = "", drawing = 0, over = "";
      const draw = () => {
        drawing = 0;
        prose.replaceChildren(Halfwild.markdown(markdown));
        if (!prose.isConnected) (inside && card.element.isConnected ? card.element : label).after(prose);
        if (card.hush) card.hush();
        down();
      };
      const status = (words) => { card.status(words); tell("status", { text: words }); };
      const fail = (message, again) => {
        over = "failed";
        card.stop();
        reply.append(el("p", "hw-failure", { role: "alert" }, message));
        if (again) reply.append(el("button", "hw-word hw-again", { type: "button", onclick: () => { if (!turn) { reply.remove(); run(text); } } }, "Retry"));
      };
      ready();
      down();
      tell("working", { question: text, started, animal });
      try {
        for await (const { event, data } of answer(text, stop.signal)) {
          if (stop.signal.aborted) break;
          if (event === "accepted") status("Working");
          else if (event === "queued") status(data.behind === "home" ? "Finishing another reply first" : "Waiting in line");
          else if (event === "status") { steps.push({ text: data.text, tool: data.tool, at: Date.now() - started }); status(data.text); }
          else if (event === "delta") { markdown = data.replace ? data.markdown : markdown + data.markdown; drawing = drawing || requestAnimationFrame(draw); }
          else if (event === "card") {
            const made = Halfwild.card(data, { send, keep });
            if (made) { made.classList.add("hw-arrives"); reply.append(made); if (card.hush) card.hush(); down(); }
          } else if (event === "error") { if (data.stopped) stop.abort(); else fail(data.message, data.retryable); break; }
          else if (event === "done") {
            over = "answered";
            const took = Math.max(1, Math.round((data.durationMs || Date.now() - started) / 1000));
            if (steps.length) {
              label.replaceWith(el("details", "", el("summary", "hw-reply-label", `${agent}, ${lasting(took)}, ${count(steps.length, "step")}`),
                el("ul", "hw-steps", ...steps.map((s) => el("li", "", el("span", "", s.text), s.tool && el("span", "", s.tool), el("time", "", Math.round(s.at / 1000) + "s"))))));
            } else label.textContent = `${agent}, ${lasting(took)}`;
            card.land();
            if (markdown) reply.append(copy(markdown));
            break;
          }
        }
        if (!over && !stop.signal.aborted) fail("The reply stopped partway. Try again.", true);
      } catch (error) {
        if (!stop.signal.aborted) { console.error(error); fail("That one didn't go through. Try again.", true); }
      }
      if (drawing) { cancelAnimationFrame(drawing); draw(); }
      if (stop.signal.aborted) { over = "stopped"; card.stop(); label.textContent = `${agent}, stopped`; }
      if (perch) perch.end();
      reply.removeAttribute("aria-busy");
      if (turn === mine) turn = null;
      ready();
      down();
      // As one run of words, for a line in a list or the card: headings, tables and code stay in the thread.
      tell(over, { text: [...prose.querySelectorAll(":scope > p, li")].map((part) => part.textContent).join(" "), question: text });
    }

    // The composer: Send while there are words, Stop while a reply is on its way.
    function ready() {
      go.disabled = !turn && !field.value.trim();
      go.setAttribute("aria-label", turn ? "Stop" : "Send");
      go.replaceChildren(icon(turn ? "stop" : "arrow-up"));
    }
    const grows = CSS.supports("field-sizing", "content");
    const fit = () => {
      if (grows) return;
      field.style.height = "";
      field.style.height = field.scrollHeight + "px";
    };
    field.addEventListener("input", () => { fit(); ready(); });
    field.addEventListener("keydown", (e) => {
      // Return sends, and Shift with it is a new line. On a phone's keyboard, Return is a new line.
      if (e.key !== "Enter" || e.shiftKey || e.isComposing || matchMedia("(pointer: coarse)").matches) return;
      e.preventDefault();
      if (!turn) composer.requestSubmit();
    });
    composer.addEventListener("click", (e) => { if (!e.target.closest("button")) field.focus(); });
    composer.addEventListener("submit", (e) => {
      e.preventDefault();
      if (turn) return turn.stop.abort();
      if (send(field.value)) { field.value = ""; fit(); ready(); }
    });

    // On the message bar it's there between replies too, so it comes with the thread.
    if (shown === "bar") {
      if (Halfwild.perch) perch = Halfwild.perch({ root, animal, light });
      else console.warn('Halfwild: card: "bar" needs bar.js, so the reply has the card.');
    }

    if (messages.length) messages.forEach((m) => show(m, false));
    else home = add(el("div", "hw-home", el("halfwild-animal", "", { name: animal, light, view: "home" }),
      el("div", "hw-starters", ...starters.map((words) => el("button", "hw-starter hw-glass", { type: "button", "data-kind": "field", onclick: () => send(words) }, words, icon("arrow-up-left"))))), false);

    return {
      element: root, field, send, show,
      stop: () => turn && turn.stop.abort(),
      get busy() { return !!turn; },
      get title() { return heading.textContent; },
      set title(words) { heading.textContent = words; root.setAttribute("aria-label", words); },
      /** Another animal, or another light, here and in the next reply. */
      look(now) {
        if ("animal" in now) animal = now.animal;
        if ("light" in now) light = now.light;
        root.querySelectorAll("halfwild-animal:not(.hw-reel)").forEach((film) => { film.name = animal; film.light = light; });
        if (perch) perch.look({ animal, light: light || null });
      },
    };
  };

  // ---- A server's reply ----

  /** Reads a stream of Server-Sent Events: `for await (const { event, data } of Halfwild.read(await fetch(...)))`. */
  Halfwild.read = async function* (response) {
    if (!response.ok || !response.body) throw new Error(`The server answered ${response.status}`);
    const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
    let left = "";
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) return;
        const blocks = (left + value).replace(/\r\n/g, "\n").split("\n\n");
        left = blocks.pop();
        for (const block of blocks) {
          let event = "message", data = "", read;
          for (const line of block.split("\n")) {
            if (line.startsWith("event:")) event = line.slice(6).trim();
            else if (line.startsWith("data:")) data += line.slice(5);
          }
          // One that can't be read is skipped, and so is a keep-alive.
          try { read = JSON.parse(data); } catch { continue; }
          yield { event, data: read };
        }
      }
    } finally { reader.cancel().catch(() => {}); }
  };
})();
