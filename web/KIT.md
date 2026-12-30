# Halfwild for the web

Halfwild is an iPhone app you connect your own AI agent to. This folder is its look in plain HTML, CSS and JavaScript, with all eight animals, so you can make a web page of your own that feels like the app.

Open `desktop.html` first. It’s a whole web app on practice replies, and it opens straight from the folder. `example.html` is the smaller one, close to the phone, and `parts.html` shows every color, size and part with its HTML to copy. Then hand this file to your coding agent and tell it what you want to make.

The kit is free under the [MIT License](../LICENSE), and it comes as is. I don’t offer support for it. The rest of this file is written for your coding agent.

## What’s here

| File | What it’s for |
|---|---|
| `tokens.css` | Every color, type size, space, radius and duration, light and dark. Change the look here |
| `icons.css` | The icons, from Lucide, drawn in CSS |
| `kit.css` | The parts. Needs the two above it |
| `desktop.css` | A web app at a desk: three columns, sizes for a mouse, and the parts only a desktop has |
| `animals.js`, `animals/` | The `<halfwild-animal>` element, and its films and pictures |
| `bar.js`, `land/` | The animal on the message bar, and the pieces of its land. Only for `card: "bar"` |
| `kit.js` | The parts at work: a thread, a streamed reply, cards |
| `practice.js` | Practice replies. Take it out when you have a real agent. `Halfwild.sample()` in it is what the examples start with |
| `desktop.html` | A web app: threads, search, to-dos, settings |
| `example.html` | A chat page, close to the phone |
| `parts.html` | Every color, size and part, with HTML to copy |
| `REAL-AGENT.md` | How a page could reach a real Halfwild server. Nothing in it is built |
| `tools/` | How the animals’ films and their land were made from the app. A page never needs it |

There’s nothing to install or build. It needs Safari 17.5, Chrome 123, Firefox 128 or newer.

## Start a page

```html
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Robin</title>
<link rel="stylesheet" href="tokens.css">
<link rel="stylesheet" href="icons.css">
<link rel="stylesheet" href="kit.css">
<script src="animals.js"></script>
<script src="kit.js"></script>
<script src="practice.js"></script>
<body class="hw">
<div class="hw-app"></div>
<script>
  const thread = Halfwild.thread({
    title: "New thread",
    agent: "Robin",
    animal: "wolf",
    starters: ["Plan a slow Saturday.", "Pack for the weekend."],
    answer: Halfwild.practice,
  });
  document.querySelector(".hw-app").append(thread.element);
</script>
```

- `class="hw"` goes on `<body>`, or on the one element that holds your parts. Nothing outside it changes.
- The page follows the device’s light or dark. `data-theme="light"` or `data-theme="dark"` on `<html>` holds one.
- Load `animals.js` with a plain `<script src>`, since it finds `animals/` beside itself. In a framework, put the folder where your static files go and add the script to the page’s HTML.
- `.hw-app` fills the window. Give it a `.hw-panel` too and the threads sit in a column on the left. Under 820 pixels it shows one at a time, picked by `data-view="threads"` or `data-view="thread"`.

## A web app on a desktop

Start from a copy of `desktop.html`. It adds `desktop.css` after `kit.css`, and `hw-desk` on `<body>`:

```html
<body class="hw hw-desk">
<div class="hw-app" data-view="thread">
  <nav class="hw-panel" aria-label="Threads">Search, the pages, the threads</nav>
  <section class="hw-thread">The thread, from Halfwild.thread</section>
  <aside class="hw-side" aria-label="Your to-dos"><div class="hw-side-body">The to-dos</div></aside>
</div>
```

| How wide | What’s there |
|---|---|
| 1180 pixels and up | All three columns. `data-side="closed"` on `.hw-app` puts the right one away |
| 820 to 1179 | Two columns. The right one comes over the page when it’s asked for, and Escape or a click beside it puts it away |
| Under 820 | The phone’s layout and the phone’s sizes, one thing at a time |

- **Left is where you go.** Search, then New thread and To-dos by name, then the threads. The main conversation and Settings stay at the foot.
- **The middle is what you’re reading**, never wider than `--hw-column`. A page like To-dos or Settings is a `.hw-page` in the same place.
- **The right belongs to the middle.** Beside a thread it has the to-dos. On the To-dos page it has the one that’s picked.
- **The animal lives on the message bar.** Load `bar.js` and pass `card: "bar"` to `Halfwild.thread`. It rests there with a small piece of its land. When a message goes, the land runs the length of the bar and the animal sets off along it, and it stops where it is when the answer’s in. If it has gone a good way by then, the next message sends it off the right end and back on at the left.
- **The words say the rest.** While it’s on its way, one quiet line in the reply has the agent’s step and the time. It makes way for the first words. Nothing you’re reading moves when the animal stops.
- **Somewhere else, the list keeps you posted.** A thread’s line on the left has the same step, then the answer and an unread mark. There’s no second animal.
- **Sizes step down for a mouse.** Text goes from 17 to 15 pixels and controls from 48 to 40, at the top of `desktop.css`. With a touch screen, controls stay 48.
- **The sides sit a shade back.** They’re on `--hw-wash`, and the page in the middle is on `--hw-paper`. Keep it to those two.
- **A narrow list gives its titles the whole width.** On the right, a to-do’s time goes under its title, with the reason after it on the same line.
- **A field you’re typing in shows only its caret**, as in the app. The keyboard’s ring goes on everything else, in that control’s own shape. When you add a control, give it a radius and press Tab to look at it.
- **Under the pointer is a light fill, and picked is a stronger one.** Anything that only shows on hover, like a thread’s menu, is also somewhere you can reach without a mouse.

These keys work in `desktop.html`, so keep them if you change it: Command or Control K for search, the up and down arrows through the threads and in a menu, Return to send, Shift Return for a new line, and Escape to close what’s open.

### How things move

Three helpers in `kit.js` do the moving. They use the speeds in `tokens.css`, and with Reduce Motion on they do nothing but the change itself.

| | |
|---|---|
| `Halfwild.settle(root, change)` | `change` is your function that redraws a list. Lines with a `data-key` move from where they were to where they are, and new ones fade in |
| `Halfwild.glide(root)` | Draws what’s picked in `root` as one fill that moves: the `aria-current="true"` one, or the checked radio. It gives back a function. Call it after you redraw or pick another, inside `change` when you use both |
| `Halfwild.move(node, frames, "--hw-spring")` | One movement of your own. `"--hw-fade"` is the quicker one |

A message comes up out of the composer. From a new thread, the animal leaves its window from the spot it was sitting on and goes down to the bar. Keep a list’s elements between redraws, as `row` and `draw` do there, so a reply that’s coming in never takes the keyboard’s place away.

`parts.html` has the HTML for the parts only a desktop has: `hw-find`, `hw-place`, `hw-segments`, `hw-input`, `hw-button`, `hw-pick`, `hw-popup`, `hw-dialog` and `hw-notice`. Give a page one `hw-button`, with `data-size="large"` when it opens the page, and a `hw-word` for anything beside it.

## The animals

```html
<halfwild-animal name="wren" state="working" style="width: 384px; height: 160px"></halfwild-animal>
```

| Attribute | |
|---|---|
| `name` | `wren`, `crow`, `whale`, `dolphin`, `wolf`, `lion`, `bat` or `corgi` |
| `state` | `rest` is at home and still. `working` keeps going for as long as the agent does. `landed` brings it down |
| `light` | `dawn`, `day`, `dusk` or `night`. Left out, it goes by the clock |
| `view` | `card` is the wide one, 290 by 120 art pixels. `home` is its window in a new thread, 128 by 117, and it’s always still |

Set `working` when the agent starts and `landed` when the answer is in. It finishes the stretch it’s on, which takes about a second, then lands and settles over the next five. After that it stays put, and a `landed` event fires. Setting `working` again sends it off.

It fills the box you give it. Around 160 pixels tall is the app’s size. With Reduce Motion on it’s the animal at rest, and `landed` fires right away.

An animal’s film loads the first time that animal is needed. Most are under 350 KB, and the bat is about 680. `Halfwild.animals` lists all eight with their names, for a picker.

### On the message bar

`card: "bar"` is all a thread needs. For a composer of your own, `Halfwild.perch({root, animal, light})` puts one on it. `root` is a `.hw-thread` with a `.hw-messages`, and a `.hw-composer` in its `.hw-dock`. It gives back `begin()`, `end()` and `look({animal, light})`: call the first as the agent starts and the second when the answer is in or won’t be coming.

The land is cut along the bar’s own rounded outline, and it sinks behind the bar at both ends. With no `light` it goes with the page: on a dark page, or at night, it has the light of dusk. With Reduce Motion on the animal stays where it rests.

Leave their colors alone. They’re lit for four times of day, and each home is painted to match.

## A thread

`Halfwild.thread(options)` makes the title, the messages and the composer, and runs a reply from start to finish.

| Option | |
|---|---|
| `title`, `agent` | The thread’s name, and the agent’s |
| `animal`, `light` | Which one, and its light |
| `answer(text, signal)` | Gives the events of one reply. `signal` is aborted when the person presses Stop |
| `messages` | What’s already been said: `{role: "person", text}`, `{role: "agent", markdown, cards}` or `{day: "Today 10:44 AM"}` |
| `starters` | Messages to start from, under the animal in an empty thread |
| `keep(card, on)` | Puts a reminder card’s to-do on your list, or takes it off |
| `buttons` | `{left, right}`: elements for the header’s two corners |
| `card` | Where the animal works. `true` is the working card, above the words, where it stays until the next message. `"bar"` is on the message bar and needs `bar.js`. `false` is nowhere in the thread, for a page that shows it somewhere else. With those two, a quiet line in the reply says what’s going on |

It gives back `element`, `field`, `send(text)`, `show(message)`, `stop()`, `busy`, `title` and `look({animal, light})`. The element fires `sent` with `{text}` as a message goes. Then it fires `working` with `{question, started, animal}`, `status` with `{text}`, and one of `answered`, `failed` or `stopped`, with the reply’s words in `text`. Copy shows under a reply when a mouse is on it or the keyboard reaches it, and copies its markdown.

`Halfwild.card`, `Halfwild.working` and `Halfwild.markdown` make one part each, for a layout of your own. In a framework, `ref` an empty element and append what they give you, or write the HTML below as components.

## What a reply sends

`answer` is an async generator of `{event, data}`. The events are the ones a Halfwild server streams, from [CONTRACT.md](../CONTRACT.md) (Send a message: the stream).

| Event | Data | What the thread does |
|---|---|---|
| `accepted` | `{"id"}` | The message arrived. The card says “Working” |
| `queued` | `{"behind"}` | “Finishing another reply first” when `behind` is `home`, and “Waiting in line” otherwise |
| `status` | `{"text", "tool"}` | The card says `text`, and it’s kept as a step to open later. `tool` is optional |
| `delta` | `{"markdown", "replace"}` | Adds to the reply. `replace: true` replaces what’s there |
| `card` | A card | Adds it under the reply. One it doesn’t know is dropped, with a line in the console |
| `done` | `{"id", "durationMs"}` | The animal lands, and the label says how long it took |
| `error` | `{"message", "retryable"}` | Shows the words, with Retry when `retryable`. `stopped: true` reads as stopped |

It skips any other event, and `images` and `suggestions` in `done` aren’t drawn yet. End every reply with `done` or `error`. If the stream ends without one, the thread says the reply stopped partway.

Send these events from a server of your own and the page is one function away:

```js
answer: async function* (text, signal) {
  const response = await fetch("/messages", {
    method: "POST", signal,
    headers: { "Content-Type": "application/json", Accept: "text/event-stream" },
    body: JSON.stringify({ text, clientId: crypto.randomUUID(), timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone }),
  });
  yield* Halfwild.read(response);
}
```

A model’s key stays on the server. Never put one in a page.

### Cards

```json
{"type": "checklist", "title": "Weekend bag", "items": ["E-reader", "Running shoes"]}
{"type": "choice", "question": "Which should I draft first?", "options": ["The barrel list", "The sign-up sheet"]}
{"type": "reminder", "id": "coffee-beans", "title": "Get coffee beans", "due": "2026-12-29T09:00", "notes": "The dark roast"}
```

A checklist sends back `Weekend bag, checked:` and a line for each. A choice sends the option’s own words. Both go as the person’s next message. The app’s other cards (link, place, decision and thread) aren’t in the kit. To add a kind, write a function beside these three in `kit.js` that returns `null` when a field is missing.

## The parts

This is the HTML that `kit.js` makes, for when you write your own. An icon is always the same line, with its name in `data-icon`: `<span class="hw-icon" data-icon="pin" aria-hidden="true"></span>`.

**Header and round buttons**

```html
<header class="hw-header">
  <button class="hw-round" aria-label="Threads"><span class="hw-icon" data-icon="menu" aria-hidden="true"></span></button>
  <h1 class="hw-title">Rain garden</h1>
  <button class="hw-round" aria-label="New thread"><span class="hw-icon" data-icon="plus" aria-hidden="true"></span></button>
</header>
```

**Thread list.** `data-unread` and a badge in place of the time mark an unread thread, and `aria-current="true"` marks the open one. Add `hw-glass` for the main conversation, alone at the foot.

```html
<h2 class="hw-section">Recent</h2>
<ul>
  <li><button class="hw-row">
    <span class="hw-icon" data-icon="message-square-text" aria-hidden="true"></span>
    <span class="hw-row-title">Slow Saturday</span>
    <time>Yesterday</time>
    <span class="hw-row-text">Done. 75 easy, still out the door at 7.</span>
  </button></li>
  <li><button class="hw-row" data-unread>
    <span class="hw-icon" data-icon="message-square-text" aria-hidden="true"></span>
    <span class="hw-row-title">Autumn reading</span>
    <span class="hw-badge"><span class="hw-spoken">Unread: </span>1</span>
    <span class="hw-row-text">That’s the part people remember.</span>
  </button></li>
</ul>
```

**Bubble and reply.** They go in `.hw-messages`, which goes in `.hw-thread` with the header and the composer.

```html
<p class="hw-bubble"><span class="hw-spoken">You: </span>Pack for the weekend</p>
<article class="hw-reply">
  <details>
    <summary class="hw-reply-label">Halfwild, 2 seconds, 1 step</summary>
    <ul class="hw-steps"><li><span>Reading last trip’s list.</span><span>Read</span><time>1s</time></li></ul>
  </details>
  <div class="hw-prose"><p>Here’s the list from last time.</p></div>
</article>
```

**Composer**

```html
<div class="hw-dock">
  <form class="hw-composer hw-glass" data-kind="field">
    <textarea rows="1" placeholder="Message this thread" aria-label="Message this thread"></textarea>
    <button class="hw-send" aria-label="Send" disabled><span class="hw-icon" data-icon="arrow-up" aria-hidden="true"></span></button>
  </form>
</div>
```

For Attach or Talk, put a `<div class="hw-composer-tools">` with your buttons between the two, and it gets a second row. The kit has no Talk of its own.

**Checklist card.** Change `data-icon` from `circle` to `checked` when a box is ticked.

```html
<div class="hw-card" role="group" aria-label="Weekend bag">
  <h3 class="hw-card-title">Weekend bag</h3>
  <div class="hw-checks">
    <label class="hw-check"><input type="checkbox" data-icon="circle"><span>E-reader</span></label>
    <label class="hw-check"><input type="checkbox" data-icon="checked" checked><span>Running shoes</span></label>
  </div>
  <div class="hw-card-foot"><span role="status">1 checked</span><button class="hw-word">Send</button></div>
</div>
```

**Choice card.** Once one is picked, disable them all and add a `checked` icon to it.

```html
<div class="hw-card" role="group" aria-label="Which should I draft first?">
  <p class="hw-question">Which should I draft first?</p>
  <div class="hw-options">
    <button class="hw-option" aria-pressed="false">The barrel list</button>
    <button class="hw-option" aria-pressed="false">The sign-up sheet</button>
  </div>
</div>
```

**Reminder card**

```html
<div class="hw-card" role="group" aria-label="Get coffee beans">
  <div class="hw-reminder-head">
    <div><h3 class="hw-card-title">Get coffee beans</h3><p class="hw-due">Tomorrow, 9:00 AM</p></div>
    <span class="hw-icon" data-icon="bell" aria-hidden="true"></span>
  </div>
  <p class="hw-notes">The dark roast from Riverside</p>
  <div class="hw-card-foot"><span role="status">In To-dos</span><button class="hw-word">Undo</button></div>
</div>
```

**To-do**

```html
<ul>
  <li class="hw-todo"><label>
    <input type="checkbox" data-icon="circle">
    <span class="hw-todo-title">Bring the bins in</span>
    <time>6:00 PM</time>
    <span class="hw-todo-why">Pickup was this morning</span>
  </label></li>
</ul>
```

**Working card.** The Lock Screen’s, at any width up to 384 pixels. In a reply its words leave once the animal is down, because the answer is right under it. Anywhere else, put the answer in the card: a `.hw-working-answer` in place of the status and the question. `.hw-away` around it floats it over the page while the person is somewhere else.

```html
<div class="hw-working" data-state="working">
  <halfwild-animal name="whale" state="working" aria-hidden="true"></halfwild-animal>
  <div class="hw-working-words">
    <span class="hw-working-status" role="status">Reading last trip’s list.</span>
    <span class="hw-working-clock" aria-hidden="true">0:04</span>
    <span class="hw-working-question">Pack for the weekend</span>
  </div>
</div>
```

**The quiet line**, in a reply that has no card.

```html
<p class="hw-status"><span role="status">Reading last trip’s list.</span><span class="hw-status-clock" aria-hidden="true">0:04</span></p>
```

**New thread**

```html
<div class="hw-home">
  <halfwild-animal name="wren" view="home"></halfwild-animal>
  <div class="hw-starters">
    <button class="hw-starter hw-glass" data-kind="field">Plan a slow Saturday.<span class="hw-icon" data-icon="arrow-up-left" aria-hidden="true"></span></button>
  </div>
</div>
```

## Design rules

These are the app’s own, and they’re what keeps a page looking like it.

- Colors, sizes, radii and durations come from `tokens.css`. Change a value there to make the look yours, and never write a color into a part.
- Glass is for controls that float over the page: round buttons, the composer, starters, a menu. Everything you read sits on the paper. Never put glass on glass or a card inside a card.
- The agent speaks in prose on the paper. The person speaks in bubbles on the right.
- One main action per card or dialog. Anything else is a quiet word beside it.
- Buttons are verbs, like Add, Done and Undo. Sections are nouns. Use sentence case, and no em dashes.
- Show what’s picked with a soft fill or a check. No outlines, no colored side bars, no small capitals over a title.
- One animal moves at a time, and only while the agent works. Nothing else on the page loops.
- Things settle with `--hw-spring` and fade with `--hw-fade`. With Reduce Motion on, they’re simply there.
- Sizes and gaps go up in eights, and corners in fours (Sizes and corners, below). With a finger, anything you press is at least 44 tall. With a mouse a button is 32 and a line in a list is 40.
- A new screen starts as a copy of the closest one in `desktop.html` or `example.html`, with only what it needs changed.
- Icons come from [Lucide](https://lucide.dev), added to `icons.css` at the same thin line. Apple’s SF Symbols are only for apps on Apple’s platforms. Never use a sparkles icon for the agent.

## Sizes and corners

Sizes and gaps go up in eights, with fours for what’s close together. Text sits on lines of 16, 20, 24, 28, 32 or 40, and each size has its own in `tokens.css`: `--hw-text-body` goes with `--hw-lead-body`.

| | With a finger | With a mouse |
|---|---|---|
| `--hw-tap`, a button, a line in a menu, a word you press | 44 | 32 |
| `--hw-row`, a line in a list, a field, a choice in a card | 48 | 40 |
| `--hw-tap-large`, the button a page opens with | 48 | 48 |
| `--hw-field`, the message bar | 56 | 48 |

| Corner | On a phone | On a desktop |
|---|---|---|
| `--hw-radius-window`, a picture, a dialog | 32 | 24 |
| `--hw-radius-card`, a card, a message | 24 | 20 |
| `--hw-radius-menu`, a menu, a starter | 20 | 16 |
| `--hw-radius-option`, a field, a choice, a line in a list | 16 | 12 |
| `--hw-radius-small`, a small thing inside a line | 8 | 8 |

Four rules pick the rest:

- **The more something holds, the taller it is and the bigger its corner.** A button is shorter than the field above it, and the message bar is the tallest line on the page. That’s what tells you what matters before you read a word.
- **Buttons are round all the way,** and so is the message bar, which has one inside it. A field or a line in a list has a corner, so nobody takes it for a button.
- **A corner inside another is the outside corner, less the gap between them.** A menu has 16 and its lines sit 8 inside, so they have 8. When that comes to nothing or less, the shape is clear of the corner and keeps its own: a choice sits 20 inside a card with a corner of 20. To put a shape in a corner, turn it round: the gap is the outside corner, less the shape’s own.
- **Icons are a little smaller than the line they’re on,** so the words lead. Each has `--hw-mark` of room and is centered in it, with `--hw-mark-gap` after. Search, the pages and the threads all start their words at the same place because of it. In a round button the icon is about half the button.

When a number and your eye disagree, go with your eye, then find the step it’s closest to.

Before a page is done, look at it in light and dark, at 390 pixels wide, with the browser’s text at 200 percent, by keyboard alone, with Reduce Motion on, and in Safari as well as Chrome.
