# The contract

This is everything the iPhone app and your server send each other: every call the app makes, what it sends, what it expects back, and every push it understands. The starter server in `server/` answers the core today: `server.ts` holds the routes, and each section's work lives in its own file (`connect.ts`, `phones.ts`, `store.ts`, `turn.ts`, `cards.ts`, `names.ts`, `media.ts`, `todos.ts`, `activities.ts`, `apns.ts`). It also answers renaming, pinning, archiving and unread, branching, search, to-dos, photos, files and voice memos, and with your Apple key, a turn's Live Activity. Each section says how much of it the starter does. The rest is yours to add (see Add a feature).

## How it works

**The one rule.** The app never calls a model. Every word the agent says comes from your server. The app draws what the server sends and tells the server what the person did.

**Pairing.** The app pairs by opening a link, usually from a QR code:

```
halfwild://pair?host=sams-macbook-air.tail1234.ts.net&code=<code>
```

- The scheme is `BRAND_URL_SCHEME` in `app/Brand.xcconfig` (`halfwild` until you change it).
- `host` is a host name with an optional port, and no slash. On the simulator it's this Mac, `localhost:8788`.
- `code` is a one time code: at least 16 letters, digits, dashes or underscores (the starter makes 32 hex digits). It's good for 10 minutes and one phone. The app trades it for a token of its own with `POST connect` (see Connect), and saves the pairing only once the server says `hello`.
- `./halfwild pair` prints this link and its QR code (`./halfwild pair --sim` opens it on the simulator).
- **The older link** carries `token=<token>`, at least 32 characters, in place of `code`: the one token every phone used to share. The app still takes it, and calls `POST connect` with that token. When a link has both, the app uses `code`.
- **A link while the app is paired.** To the Mac it's paired with, a link changes nothing while that pairing still works. When that Mac no longer knows the phone, the app pairs again from the link. A link to any other host asks the person first, and the old pairing stays until the new server says `hello`.

**Every call** goes to `https://<host>/app/v1/<path>`, always HTTPS, with the header `Authorization: Bearer <token>`, the phone's own token. One call goes without it: `POST connect` with a code. Bodies are JSON (`Content-Type: application/json`) unless a call says otherwise. Paths in this file are written without the `/app/v1/` in front. `:id` stands for a value in the path.

**The 404 rule.** A 404 means "this server doesn't do that yet". The app leaves that feature out, or leaves its list empty, and carries on. `GET health` also says which features your server has (see Health), so the app can leave them out before it ever calls them. Answer 404 to a wrong token too, as the starter does, and to a wrong pairing code, so your routes stay invisible. When a call answers 404, the app asks `GET threads` once more: a 404 there too means the token, and the app says "The server doesn't know this phone". On a route you do have, answer a missing thing with another status: the starter answers `410` with `{"error"}` for a thread it doesn't have, since a 404 from `PATCH threads/:id` would hide rename, pin and archive for every thread.

**Other errors.** Answer a 4xx or 5xx with `{"error": "plain words"}`. The app shows those words where it can. A 401 reads as "The server doesn't know this phone".

**The error line.** Two answers put a line over the message field (and in the threads panel) until a call succeeds again:
- A 401 on any call, or a 404 on `GET threads`, which every server has: "The server doesn't know this phone". The pairing is gone, so pair again.
- A 5xx with an `{"error"}` body, your server failing in its own words: "The server hit an error". A 502, 503, 504 or 520 to 530 with no body reads as a tunnel's error page instead, and the line says the server can't be reached.

**Data.**
- Dates are ISO 8601 strings with a zone, with or without fractions of a second: `2026-11-10T15:30:00Z` or `2026-11-10T08:30:00.250-07:00`. The app sends dates in UTC (`Z`). A few fields say otherwise.
- Fields the app doesn't know are ignored, so you can always send more than this file lists.
- Required fields are required. Most lists fail whole when one row is missing a required field, or has a `role` or `part` value the app doesn't know (an unknown thread `kind` or message `via` is read as the plain default). Two lists read each row on its own and drop a bad one: to-dos and cards.
- `timeZone` is the name of the phone's time zone. It goes with a send, the hello, a follow-up, the phone's push token and the to-do calls that carry a time (see Time zones).
- Ids in paths are percent-encoded. In query strings, `+` is sent as `%2B`.
- The app waits 60 seconds for an answer unless a call says otherwise. The send stream waits 10 minutes.

**How to use this file.** Pick a section. Ask your coding agent (Claude Code or Codex) to add it to `server/`, naming the section, and to add its name to the features in `GET health`. Restart the server and open the app: the feature shows up. "Add a feature" near the end suggests an order.

---

## Core

### Health

**In the starter server.**

`GET health` answers:

```json
{
  "ok": true,
  "name": "Halfwild",
  "model": "gpt-6.2-sol",
  "now": "2026-11-10T15:30:00Z",
  "features": ["threads.manage", "search", "branch", "todos", "images", "files", "memos"],
  "agent": {"id": "codex", "label": "Codex", "state": "ready", "problem": null, "access": "look", "folder": "garden"},
  "reads": ["images", "text"],
  "mac": {"name": "Sam's MacBook Air", "command": "~/halfwild/halfwild"}
}
```

`ok`, `name`, `model` and `now` are required. `model` is the model your server answers with; the starter says `fake` while the fake model is on (see Send a message). Keep `model` at the top level only: `./halfwild` finds it by its name.

`features` is optional: the names of the features your server answers. When it's there, the app shows a feature only when its name is listed. When it's left out, as an older server does, the app goes by the 404 rule alone, except for the four message actions: `reactions`, `branch`, `move` and `followUp` show only when they're listed. A 404 on a feature's call hides that feature either way. The core is always on. The starter lists `threads.manage`, `search`, `branch`, `files` and `memos`, `images` when the agent can see pictures, `todos` when it can use tools, and `liveActivity` when `config.json` has Apple's key (`apns`).

| Name | The feature |
|---|---|
| `threads.manage` | Rename, pin, archive and unread (Threads, more). |
| `search` | Search. |
| `todos` | To-dos. |
| `images` | Photos in a send, and pictures in a reply. |
| `files` | Files in a send. |
| `memos` | Voice memos (`POST uploads/audio`). |
| `speech` | `POST speak`: your server's own voice for talk. Optional: without it the phone reads replies out itself. |
| `liveActivity` | A turn's island kept up to date by push after the person leaves the app. |
| `reactions` | Tapbacks (Message actions). |
| `branch` | Branching a thread from a message (Message actions). |
| `move` | Moving messages to another thread, one or several (Message actions). |
| `followUp` | Follow-ups on a message (Message actions). |
| `messageActions` | The older name for those four together, from before they were split. See Message actions, Older apps. |

`agent`, `reads` and `mac` are optional too. An older server leaves them out, and an older app ignores them. The app reads each on its own, so one it can't read never fails the whole answer.

`agent` is which agent answers, and whether it can right now:

| Field | |
|---|---|
| `id` | `claude`, `codex`, `antigravity`, `api` (a model called with a key, or one on this Mac) or `fake`. The app shows `label`, so a new id needs no change in the app. |
| `label` | Its name for a person: `Claude`, `Codex`, `Gemini`, `Ollama`, `Practice replies`. Settings says "Halfwild runs on Codex". |
| `state` | `checking`, `ready` or `problem`. Any other value reads as `ready`. |
| `problem` | `{"code", "message"}` when `state` is `problem`, otherwise `null` or left out. The codes and words are under Connect. |
| `auth` | Only for Claude and Codex. `plan` when replies use the person's own Claude plan, `chatgpt` when they use their own ChatGPT plan, `key` when each one bills their Anthropic or OpenAI key. `./halfwild` reads it. The app doesn't need it. An older server leaves it out for Codex, which means `key`. |
| `access` | Only for an agent in a folder. `look`: it reads the folder and changes nothing. `full`: it can change and delete files there and run commands. It's chosen on the Mac, and no call changes it. |
| `folder` | Only for an agent in a folder: the folder's own name, never its path. |

The starter's check is free: it asks whether the key, the program and the model are there, and never asks for a reply. It runs when the server starts, after a turn that failed, when a phone connects, and otherwise when health is asked and the last one is over 10 minutes old. A check that takes over 20 seconds counts as failed, with `unknown`. Health never waits for it: it answers with what's known, or `checking`. A `problem` doesn't change `ok`, which only says the server is up.

`reads` is what the agent can open among what the person sends: `images`, `pdf`, `text`. The app hides nothing by it. A file the agent can't open still goes through, and the agent gets its name and says so.

`mac` is the computer the server runs on: `name`, as its owner named it, and `command`, the full path to `./halfwild` there, written so it can be pasted whole. The app keeps both, and uses `command` in its own words when one tells the person to run something.

To `./halfwild` on the Mac itself, the starter also answers `code`, a short mark of the code it started with. When the files have changed since, `./halfwild` starts the server again. A phone never gets it, and your server can leave it out.

The app asks this to learn whether your server can be reached. Any answer counts as reachable, except a 502, 503, 504 or 520 to 530 with no `{"error"}` body, which reads as a tunnel's error page. While your server can't be reached, what the person sends waits in the app's outbox and goes when it's back.

### Connect

**In the starter server** (`server/connect.ts`). The first minute: the phone opens a pairing link, gets its token, and the agent says hello.

`POST connect`, with `Accept: text/event-stream`, answers `200` and a stream of Server-Sent Events, like a send.

With a code from the link, and no `Authorization` header:

```json
{"code": "9f2c4be17a0d4c6e8b35d1f07a62c9e4", "clientId": "0B7E5A52-3C1D-4F7E-9A66-5D2F8E1B4C90",
 "phone": {"name": "iPhone", "model": "iPhone18,2", "system": "iOS 27.2"},
 "timeZone": "America/New_York"}
```

With a token (the phone's own, or the one in an older link), the header `Authorization: Bearer <token>` and `{}`, or `phone` and `timeZone` alone.

| Field | |
|---|---|
| `code` | The one time code from the link. |
| `clientId` | Required with `code`. The retry key: made once for each link opened, and never shown. The same `code` and `clientId` again, inside the code's 10 minutes, answers a new token for the same phone and drops the one before, so a phone that lost the connection before `hello` isn't locked out. |
| `phone` | Optional, and so is each field in it. What `./halfwild phones` calls this phone. |
| `timeZone` | Optional. The zone the hello is said in (see Time zones). |

The events:

| Event | Data | It means |
|---|---|---|
| `hello` | `{"name": "Halfwild", "mac": {"name": "Sam's MacBook Air", "command": "~/halfwild/halfwild"}, "phone": "p_3f9a21c0", "token": "<token>"}` | The phone is paired. Send it first, at once. `token` is there only when a code was traded: at least 32 characters, sent this once. The app saves the pairing now. `phone` is this phone's id in `./halfwild phones`. |
| `agent` | `{"id": "codex", "label": "Codex", "state": "checking", "access": "look", "folder": "garden"}` | The free check has started. The same shape as `agent` in health. |
| `agent` | `{"id": "codex", "label": "Codex", "state": "ready", "access": "look", "folder": "garden"}` | The check passed. A check that fails sends `error` instead. |
| `status` | `{"text": "Looking through files", "tool": "Files"}` | As in a send. `tool` is optional. |
| `delta` | `{"markdown": "Hi Sam. The tomato bed", "replace": true}` | The hello's words, live, as in a send. |
| `done` | `{"id": "m_1a04", "first": true, "durationMs": 2100}` | The hello is stored in the home thread under `id`. Ends the stream. |
| `done` | `{"first": false}` | The home thread already has a conversation, so there's no hello. Practice replies don't count as one, once a real agent answers. Ends the stream. |
| `error` | `{"stage": "agent", "code": "auth", "message": "OpenAI didn't accept the key. On your Mac, run ~/halfwild/halfwild key.", "retryable": true}` | `stage` is `agent` when the check failed and `hello` when the reply did. Ends the stream. The phone stays paired. |

A whole first connection:

```
event: hello
data: {"name":"Halfwild","mac":{"name":"Sam's MacBook Air","command":"~/halfwild/halfwild"},"phone":"p_3f9a21c0","token":"<token>"}

event: agent
data: {"id":"codex","label":"Codex","state":"checking","access":"look","folder":"garden"}

event: agent
data: {"id":"codex","label":"Codex","state":"ready","access":"look","folder":"garden"}

event: status
data: {"text":"Thinking"}

event: delta
data: {"markdown":"Hi Sam. The tomato bed","replace":true}

event: delta
data: {"markdown":"Hi Sam. The tomato bed is due for water today. Want the week's list?","replace":true}

event: done
data: {"id":"m_1a04","first":true,"durationMs":2100}

```

Rules of the stream:
- **The hello is one real reply, once.** It's a turn in the home thread with the fixed `clientId` `hello`, and it stores no message from the person. While it runs, another `POST connect` joins it: the latest `status` and `delta`, then everything after. While it's the only message in the home thread, `POST connect` replays it: one `delta`, then the same `done`. Once the home thread holds anything else, there's no hello. Nobody pays for it twice. One that failed stores nothing, and the next `POST connect` runs it again.
- **After practice, a real agent starts clean.** What was said with the practice replies stays in its threads, and never goes to a real agent as history, unless the person branches from one of those messages or replies to one. While practice is all the home thread holds, a real agent says a hello of its own: at the next `POST connect`, or when `./halfwild agent` switches to it, which makes that call with the Mac's key and says first that it's billed. That one arrives like any reply nobody watched, unread and with the reply push. Going from one real agent to another changes nothing: the new one reads what came before.
- The hello says something only this agent could: it uses the line the person gave about themselves, or the folder's own skills and tools.
- Keep-alives, unknown events and unknown fields are as in a send: ignored. The phone hanging up doesn't stop the hello.
- After `error` the person can try again or open the app anyway, whatever `retryable` says, since the fix may be on the Mac. Trying again is `POST connect` with the phone's own token.
- When the stream breaks before `hello`, the app sends the same `code` and `clientId` again. After `hello`, it calls with its own token. It tries three times, 2 seconds apart, before it says anything.
- Before `hello` is safe in the Keychain, nothing about the new pairing is kept.

Refusals, before the stream opens:

| Status | Body | When |
|---|---|---|
| `404` | `{"error": "not found"}` | A code or a token this server never made, like every other wrong token. |
| `410` | `{"error": "This code has run out. On your Mac, run ~/halfwild/halfwild pair for a new one.", "reason": "expired"}` | A real code, too late. |
| `410` | `{"error": "Another phone already used this code. On your Mac, run ~/halfwild/halfwild pair for a new one.", "reason": "used"}` | A real code, with another `clientId`. |
| `400` | `{"error": "Connecting with a code needs a clientId."}` | `code` without `clientId`. |
| `413` | `{"error": "That's too large to send."}` | A body over 4 KB. Anyone can reach this call, so it reads no more than that. |

**What the phone shows.** Each state begins with something that happened. The app may hold a state a little longer for looks, and never shows one early.

| State | Begins when |
|---|---|
| `looking` | The link opens and the request leaves. |
| `found` | The answer's `200` arrives. |
| `trusted` | `hello`, once the token is saved. |
| `waking` | `agent` with `checking`. |
| `answering` | The first `delta`. |
| `ready` | `done`, with a hello or without one. |

**When it doesn't work, on the phone.** The app's own words, for when the server has none. `./halfwild` becomes `mac.command` once the phone knows it.

| What happened | Words |
|---|---|
| The link isn't one | That isn't a Halfwild link. On your Mac, run ./halfwild pair. |
| No internet on the phone | This iPhone is offline. |
| No answer, from a host ending `.ts.net` | Can't reach your Mac. Open Tailscale on this iPhone and check it's connected. |
| No answer, from any other host | Can't reach your Mac. Check it's awake, then run ./halfwild there. |
| 502, 503, 504 or 520 to 530 with no `{"error"}` body | Your Mac is there, and Halfwild isn't running. On your Mac, run ./halfwild. |
| `404` | Your Mac answered, and it doesn't know this code. On your Mac, run ./halfwild pair. |
| `410`, an `error` event, or any other `{"error"}` | The server's own words. |
| A `200`, and no `hello` within 15 seconds | Your Mac answered, then went quiet. On your Mac, run ./halfwild. |
| iOS wouldn't keep the token | This iPhone couldn't keep the pairing. Unlock it, then try again. |
| No event for 60 seconds after `hello` (keep-alives don't count) | Halfwild is taking a while. It may still answer. The person can keep waiting or open the app anyway. |

Later, when a paired phone can't reach the Mac, the message field says "Can't reach your Mac." and a message that waits says why: "Your Mac is asleep, or Halfwild isn't running there. Your message will send when it's back." When something answers there without the server's certificate, those are "On your Mac, run ~/halfwild/halfwild." and "Something's wrong at your Mac's address. On your Mac, run ~/halfwild/halfwild.", with the `command` health last gave in `mac`, and `./halfwild` when it gave none. One too long for the message field makes that "Something's wrong on your Mac."

**When the agent can't answer.** One list of codes for `error` here, `error` in a send, and `problem` in health. The app shows `message`, and Try again in a send when `retryable`: that's every reason but the ones the same message would meet again, since the rest pass or are mended on the Mac. It never needs to know a code, so you can add one. The words are always the server's own: what the provider said goes in the log, with keys and tokens taken out.

| `code` | `message` (with Codex and OpenAI as the example) | `retryable` |
|---|---|---|
| `auth` | OpenAI didn't accept the key. On your Mac, run ~/halfwild/halfwild key. | `true` |
| `auth`, no key yet | Halfwild has no OpenAI key yet. On your Mac, run ~/halfwild/halfwild key. | `true` |
| `auth`, signed out | Antigravity is signed out on your Mac. Run agy login there. | `true` |
| `auth`, its sign-in ran out | Claude's sign-in on your Mac has run out. Run claude auth login there. | `true` |
| `auth`, not a plan | Claude on your Mac isn't signed in with a plan, so each reply would be billed. Run claude auth login there. | `true` |
| `auth`, an Enterprise plan | Claude on your Mac is signed in with an Enterprise plan, which may bill for each reply, so Halfwild stopped. On your Mac, run ~/halfwild/halfwild. | `true` |
| `auth`, a ChatGPT plan from work or school | Codex on your Mac is signed in with a work or school plan, which may bill for each reply, so Halfwild stopped. On your Mac, run ~/halfwild/halfwild. | `true` |
| `auth`, an account on hold | Your Claude account is on hold. See claude.ai/restricted. | `true` |
| `auth`, an organization that turned it off | Your organization has turned off Claude Code for its plan. Ask its admin, or run ~/halfwild/halfwild agent on your Mac to use a key. | `true` |
| `billing` | Your OpenAI account is out of credit. Add some at platform.openai.com. | `true` |
| `rate_limit` | OpenAI asked for a short break. Try again in a minute. | `true` |
| `rate_limit`, a plan's limit | Your Claude plan's limit is used up. It comes back at 3:45 PM. Try again then. | `true` |
| `rate_limit`, a plan's limit with no time given | Your Claude plan's limit is used up. Try again later. | `true` |
| `rate_limit`, a ChatGPT plan's limit | Your ChatGPT plan's limit is used up. It comes back at 3:45 PM. Try again then. | `true` |
| `busy` | OpenAI is having trouble right now. Try again in a minute. | `true` |
| `model` | OpenAI doesn't have a model called gpt-x. On your Mac, run ~/halfwild/halfwild agent. | `true` |
| `model`, one the plan doesn't have | Your Claude plan doesn't include opus. On your Mac, run ~/halfwild/halfwild setup --model sonnet, then ~/halfwild/halfwild. | `true` |
| `model`, one a ChatGPT plan doesn't have | Your ChatGPT plan doesn't include gpt-x. On your Mac, run ~/halfwild/halfwild agent. | `true` |
| `offline` | Your Mac couldn't reach OpenAI. Check its internet connection. | `true` |
| `offline`, a local model | Ollama isn't running on your Mac. Open it, then try again. | `true` |
| `not_installed` | Codex isn't on your Mac any more. On your Mac, run ~/halfwild/halfwild. | `true` |
| `not_installed`, too old | Codex on your Mac is too old for this. Update it there, then try again. | `true` |
| `no_folder` | Halfwild can't open its folder, garden. On your Mac, run ~/halfwild/halfwild. | `true` |
| `unsafe` | Codex's settings on your Mac would let Halfwild do more than you allowed, so it stopped. On your Mac, run ~/halfwild/halfwild. | `true` |
| `unsafe`, another account | Claude's settings on your Mac point it at another account, so Halfwild stopped. On your Mac, run ~/halfwild/halfwild. | `true` |
| `unsafe`, a settings file that can't be read | One of Claude's settings files on your Mac can't be read, so Halfwild stopped. On your Mac, run ~/halfwild/halfwild. | `true` |
| `daily_limit` | Halfwild has reached today's limit of 200 replies. It starts again at midnight. To change it, run ~/halfwild/halfwild limit on your Mac. | `true` |
| `budget` | That reply reached its 2 dollar limit and stopped. Ask for a smaller piece. | `false` |
| `budget`, from a plan | That reply used as much of your plan as one reply may, and stopped. Ask for a smaller piece. | `false` |
| `too_long` | This thread has grown too long for one reply. Start a new thread. | `false` |
| `too_many_steps` | That took more steps than one reply allows. Ask for a smaller piece. | `true` |
| `cut_off` | The reply ran too long and was cut off. Ask for something shorter. | `true` |
| `refused` | OpenAI declined to answer that. Try saying it another way. | `true` |
| `bad_request` | OpenAI couldn't take that message. Try again, or say it another way. | `true` |
| `empty` | The reply came back empty. Try again. | `true` |
| `unknown` | That one didn't go through. Try again. | `true` |
| `unknown`, no answer from its program | Claude on your Mac didn't answer. Try again in a minute. | `true` |

**The daily limit.** `config.json` holds `dailyReplies`, a whole number, 200 when left out. `"50"` in quotes is 50. Anything else counts as 200, and the starter's log and `./halfwild doctor` say so. The starter reads it fresh and checks it before any agent runs, practice replies included. Every turn that starts an agent counts: a send, the hello, the Mac's proof reply, and one that then fails or is stopped. Joining a turn or replaying a stored answer doesn't. The day is the Mac's own, midnight to midnight, and the count survives a restart. In a send, the person's message is stored and `accepted` first, then:

```
event: error
data: {"code":"daily_limit","message":"Halfwild has reached today's limit of 200 replies. It starts again at midnight. To change it, run ~/halfwild/halfwild limit on your Mac.","retryable":true}

```

**Letting go.** `DELETE connect` (no body) answers `{"ok": true}`. The person unpaired in the app: the server forgets this phone's token and its push and Live Activity tokens. The app calls it on the way out and never waits for it; a `404` from an older server is fine. From a phone on the older shared token it forgets nothing, since other phones may hold the same one.

**The Mac's own calls.** `./halfwild` makes these, with the Mac's key: `macToken` in `config.json`, which never goes in a link or to a phone. The Mac's key works on every other call too. A phone's token gets `404` here, so a phone can't make a code or remove another phone. So does the Mac's key when the call comes through the tunnel: the starter answers these only to a call made on this Mac.

| Call | Answers | What it's for |
|---|---|---|
| `POST connect/code` with `{}` | `{"code": "9f2c...", "expiresAt": "2026-11-10T15:40:00Z"}` | A new one time code, for the link and the QR code. An earlier code no phone has used stops working. |
| `GET connect` | See below | How the phone is getting on, asked once a second while the Mac waits. |
| `POST connect/proof` with `{}` | A stream: `status` and `delta` as in a send, then `done` with `{"durationMs": 2100}`, or `error` with `stage` `hello` | One real reply before any phone is involved, with the options a phone's turn gets. It's stored in no thread, so the hello is still the first message. It counts toward the daily limit. |
| `GET phones` | `{"phones": [phone, ...]}` | `./halfwild phones`. |
| `DELETE phones/:id` | `{"ok": true}`, or `410` with words for an id it doesn't have | Removes one phone, at once: its token, its push and Live Activity tokens, and any stream it has open, which just closes. A call of its own that was still arriving gets `404`. Its next call gets `404`, and the app says "The server doesn't know this phone". |

`GET connect` answers the newest attempt since the last code. While a code is waiting, only the phone that uses it counts, so one that's paired already and calls again changes nothing:

```json
{"stage": "answering", "phone": {"id": "p_3f9a21c0", "name": "iPhone"}}
```

`stage` is `idle` (no code, or it ran out unused), `waiting` (a code is ready, with `expiresAt`), then the phone's own `trusted`, `waking`, `answering` and `ready`, or `left` (the phone went away while the agent was waking, so the hello hasn't begun, and opening the app again starts it), or `problem`, which carries the `error` event's data: `{"stage": "problem", "phone": {...}, "problem": {"stage": "agent", "code": "auth", "message": "...", "retryable": true}}`. A restart starts it over at `idle`.

A phone in the list:

```json
{"id": "p_3f9a21c0", "name": "iPhone", "model": "iPhone18,2", "system": "iOS 27.2",
 "pairedAt": "2026-11-10T15:31:00Z", "lastSeenAt": "2026-11-12T08:04:00Z", "push": true}
```

`id`, `name` and `push` (whether it can get notifications) are always there. Phones paired before codes share one row, `{"id": "old", "name": "Phones paired before", "push": true}`, listed while `config.json` still has `token`. Removing it takes `token` out of `config.json` and lets go of all of them.

How the starter keeps it:
- Codes and tokens are 16 and 32 random bytes, stored in `data.db` only as SHA-256 hashes. A code is claimed in one step, so two phones can't both have it. Neither one is ever logged, and the log shows a call's path without its body.
- `macToken` is made by `./halfwild setup`, or by the server when it starts and finds none.
- The fake model runs all of this for free, with a hello of its own. `HALFWILD_FAKE_CONNECT` in the server's environment makes it go wrong on purpose: `agent:<code>` fails the check with that code, `hello:<code>` fails the reply, and `slow` waits 70 seconds before the first word (`slow:<seconds>` for another wait). Three more: `checking:<seconds>` makes the check take that long, `expired` makes codes that have already run out, and `drop` breaks the first try with each code before `hello`. Put commas between several. The same words in `config.json` as `fakeConnect` are read fresh, so they can change while the server runs.

**Older apps and older servers.**
- An app from before codes, already paired: nothing changes. Its token is `token` in `config.json`, and it works until it's removed. It never calls `connect`, and it ignores what's new in health and in `error`.
- An app from before codes, opening a new link: "That isn't a Halfwild pairing link." Build the app again with `./halfwild phone`.
- This app with an older server: that server's link carries `token`, and `POST connect` answers `404`. The app then asks `GET health` with the same token. An answer means an older server: the app saves the pairing and opens, going from `found` to `ready` with no hello. Another `404` means the token is wrong.

### Threads

**In the starter server.**

A thread:

```json
{
  "id": "t_3f9a21c0",
  "kind": "work",
  "title": "Weekend plans",
  "updatedAt": "2026-11-10T15:30:00Z",
  "preview": "The farmers market opens at 8.",
  "unread": 0
}
```

| Field | |
|---|---|
| `id`, `kind`, `title`, `updatedAt`, `preview`, `unread` | Required. `kind` is `home` for the home thread and `work` for every other. Any other value reads as `work`. |
| `pinned`, `archived` | Optional booleans. Archived threads stay in the list with `archived: true`. The starter always sends both. |

**The home thread.** The app opens on the thread whose id is `messages` (kind `home`). It must exist. The id is only a name the app looks for; the person sees the thread's title, which the starter sets to the agent's name when it creates the thread on first run.

`GET threads` answers `{"threads": [thread, ...]}`, newest first. This is the threads panel.

`POST threads` with `{"title": "Weekend plans"}` answers the new thread. `title` may be left out. The starter then calls it "New thread". Use those exact words for a thread with no name yet: the app knows them, and asks for the list again as soon as the thread's first message is accepted, so the new name shows while the reply is still coming. How the starter's threads name themselves:

- The person's first words name it as their message is stored, before the turn begins: up to six of them, from a memo's transcript too, without a greeting to the agent or an opening like "can you". A photo alone names nothing, so the next message does.
- With its first reply the agent is asked for a better name, in a fenced `card` block of type `name` after its words: `{"type": "name", "name": "Garden beds"}`. A good one (up to six words and 40 characters) is saved before `done`, once. Without one the first words stay. The server takes the block out of every reply, so it never reaches the app and isn't a card, and it costs no reply of its own.
- A name the person typed always stays, even one typed while that reply is being written.

### Messages

**In the starter server.**

`GET threads/:id/messages?limit=50&before=m_2a71` answers:

```json
{"messages": [message, ...], "before": "m_2a71"}
```

Oldest first. `before` is what the app sends to get the page before this one, or `null` when there's nothing older. The starter sends 50 unless `limit` asks for another number, 200 at most, and an empty page for a thread it doesn't have.

A message from the person, and a reply from the agent:

```json
{"id": "m_51c2", "role": "person", "via": "app", "at": "2026-11-10T15:29:52Z",
 "text": "When does the farmers market open on Saturday?"}

{"id": "m_51c3", "role": "agent", "via": "app", "at": "2026-11-10T15:29:57Z",
 "markdown": "It opens at **8** and runs until noon.",
 "cards": [{"type": "checklist", "title": "Before you go", "items": ["Bring bags", "Cash for the bakery"]}],
 "durationMs": 4210}
```

| Field | |
|---|---|
| `id`, `role`, `via`, `at` | Required. `role` is `person` or `agent`. |
| `via` | `app` for anything sent through the app; the starter always sends `app`. Optional, for servers that need them: `system` marks a message your server wrote on its own (the app's practice data has a few), and `messages` marks one copied into a work thread from the home thread (the app labels it "From the main thread"). Any other value reads as `app`. |
| `text` | The person's words. |
| `markdown` | The agent's reply. |
| `images` | Picture refs, each a path starting `/app/v1/attachments/` or `/app/v1/uploads/`. The app fetches them with the token (see Photos, files and voice). |
| `files` | `[{"name", "ref"}]`: the files that came with the person's message, each fetched the same way. The starter also ends the message's `text` with `Attached: ` and their names, as the app's bubble shows it. |
| `cards` | See Cards. |
| `steps` | `[{"text", "tool"?, "at"}]`: the status lines the turn showed, kept with the reply. |
| `durationMs` | How long the turn took. |
| `audio`, `audioSeconds`, `gist` | A voice memo's ref, its length, and its subjects in one line. |
| `reaction` | A tapback: `love`, `like`, `dislike`, `laugh`, `emphasize` or `question`. On a reply it's the person's; on the person's message it's the agent's. |
| `suggestions` | Short replies the person might send next, shown as buttons. |
| `quote` | `{"id", "role", "excerpt", "passage"?}`: the message this one answers, as the send had it. |
| `branches`, `branchedFrom` | `[{"threadId", "title"}]`, the threads branched off it, and on a branch's first message `{"threadId", "title"}`, where it came from. The starter sends the names those threads have now. |
| `moved`, `movedFrom`, `followUp`, `followUpOf` | See Message actions. |

**Links in a reply.** Markdown links using the app's scheme open inside the app:
`halfwild://thread/<id>` opens a thread, and `halfwild://reminder/<id>?thread=<id>` opens the thread a to-do came up in. Web links open in Safari.

### Send a message: the stream

**In the starter server.**

`POST threads/:id/messages`, with `Accept: text/event-stream`. Your server answers `200` and keeps the connection open as a stream of Server-Sent Events while the turn runs.

The body:

```json
{"text": "When does the farmers market open on Saturday?", "clientId": "6F1C2D9E-7A4B-4C55-9E0A-2B1D3C4E5F60", "timeZone": "America/New_York"}
```

| Field | |
|---|---|
| `text`, `clientId` | Required. `clientId` is the retry key: a send whose `clientId` you've already seen never starts a second turn. When its answer is stored, replay it: `accepted` with the same id, the reply as one `delta`, its cards, and `done` with the same id. While its turn is still waiting or running, join it: `accepted`, then the latest `status` and `delta`, then everything after. When its turn failed or was stopped, run it again on the message already stored, without storing a second copy. The starter does all three. |
| `images` | Base64 JPEGs, about 1600 pixels on the long side. The starter also takes PNG, GIF and WebP. |
| `imageText` | What the phone read off each image, in the same order, `""` where it read nothing. Left out when none had words. |
| `files` | `[{"name", "data"}]`: other files, base64. |
| `memo` | `{"ref", "transcript", "seconds"}`: a voice memo. Its audio is uploaded first (see Photos, files and voice). |
| `quote` | `{"id", "role", "excerpt", "passage"?}`: the message being answered. `passage: true` means `excerpt` is a few words the person selected and asked about. An id starting `reminder:` is a to-do (see `reminderId`). The starter keeps a quote when its `id` is a message in the same thread, takes `role` from that message, and holds `excerpt` to 1,000 characters. |
| `reminderId` | Typed into a to-do notification's Reply: which to-do it's about. |
| `fromNotification` | `true` when typed into a notification's Reply. Nobody is watching the stream, so push the answer. |
| `timeZone` | The zone the person wrote it in. Go by it for this turn, so "remind me at 6" is 6 where they are (see Time zones). A send that waited in the phone's outbox carries the zone it was written in, wherever the phone is by then. |
| `phoneZone` | The zone the phone is in as the send goes, only when that's another than `timeZone`: it waited while the person flew. A to-do for a day that comes of it pings at 9 there. Everything else in the turn goes by `timeZone`. |

The events:

| Event | Data | What the app does | Starter |
|---|---|---|---|
| `accepted` | `{"id": "m_51c2"}` | The person's message is stored under this id. Send it first. | Yes |
| `queued` | `{"behind": "..."}` | Shows that the reply is waiting its turn. `behind: "home"` reads "Finishing another reply first"; anything else reads "Waiting in line". | Yes: `home` in the home thread, the thread's id elsewhere |
| `status` | `{"text": "Searching the web", "tool": "Web search"}` | A step line while the agent works. `tool` is optional. | Yes |
| `delta` | `{"markdown": "It opens at", "replace": true}` | Reply text. `replace: true` replaces everything so far; otherwise it's added to the end. | Yes, always `replace` |
| `card` | A card (see Cards) | Added under the reply. Unknown or malformed cards are dropped. | Yes |
| `reaction` | `{"id": "m_51c2", "reaction": "love"}` | The agent's tapback on the person's message; `null` takes it back. | No |
| `gist` | `{"id": "m_51c2", "gist": "Dentist, groceries"}` | A voice memo's subjects in one line, under the memo. | No |
| `done` | `{"id": "m_51c3", "durationMs": 4210}` | The reply is stored under `id`. Ends the turn. May also carry `images` (refs for pictures in the reply) and `suggestions`. | Yes |
| `error` | `{"message": "That one didn't go through. Try again.", "retryable": true}` | Shows the words, with Retry when `retryable`. Ends the turn. Also carries `code`, one of the codes under Connect. A turn ended by Stop carries `"stopped": true` and no `code`. | Yes |

A whole turn, as the starter sends it:

```
event: accepted
data: {"id":"m_51c2"}

event: status
data: {"text":"Thinking"}

event: status
data: {"text":"Searching the web","tool":"Web search"}

: still here

event: delta
data: {"markdown":"It opens at **8**","replace":true}

event: delta
data: {"markdown":"It opens at **8** and runs until noon.","replace":true}

event: card
data: {"type":"checklist","title":"Before you go","items":["Bring bags","Cash for the bakery"]}

event: done
data: {"id":"m_51c3","durationMs":4210}

```

Rules of the stream:
- Until `accepted` arrives, the app treats the message as not delivered. If the stream breaks first, the message goes to the app's outbox and is sent again later with the same `clientId`.
- Lines starting with `:` are keep-alives and are ignored. The starter sends one every 15 seconds. Unknown event names are skipped. So is an event the app can't read (a field missing, or of another type), with a line in its log, category `stream`, naming the event.
- The phone hangs up when the person leaves the app mid-reply. Finish the turn anyway, store it, and send the reply push.
- To refuse a send (too large, say), answer a non-2xx status with `{"error": "..."}`. The app reads the first 4 KB.
- When a reply finishes while the app is in the background, the app calls `POST threads/:id/unseen` (see Threads, more).
- One turn at a time in each thread. A send to a thread that's still answering is stored and accepted at once, gets `queued`, and runs when the reply ahead of it is done. Sends to different threads run side by side.
- When the model fails, say why in `error`, in words the person can act on, and store no reply. The starter's codes and words are the list under Connect, When the agent can't answer. It never stores an empty reply. One ending is kept: a reply that runs out of steps with something said, or a to-do changed, is stored with what it has and a line under it that says so. With neither, it's the error `too_many_steps`. A send past the daily limit is stored and `accepted`, then ends in `error` with `daily_limit`, before any agent runs.
- The starter reads `images`, `imageText`, `files` and `memo` (see Photos, files and voice), tells the model which message or words a `quote` is about, in that turn and wherever the message comes up again as history, and which to-do a `reminderId` reply is about. It ignores a quote of a message that isn't in the thread. It refuses a send with `400` and words when `text` isn't a string, or when there are no words, photos, files or memo to answer. It pushes the reply when nobody watched it land (the phone hung up), and always when it was typed into a notification (`fromNotification`). Such a reply also counts as unread (see Threads, more).
- **The fake model.** With `HALFWILD_MODEL=fake` in the server's environment, or `"agent": {"id": "fake"}` in `config.json` (an older setup says `"model": "fake"`), the starter answers every turn with a scripted reply on this same stream, with no API key and no cost. It says back what the server saved and would send a real agent (the words, the message or words they reply to, how many images and the words read off them, each file's name and how the agent reads it, a memo's transcript or that it had none). Words in the message steer it: `list` adds a checklist card, `pick` a choice card, `search` a search step, `slow` a long slow reply for trying Stop, `earlier` says back the messages the agent was given from before this one, `name this thread ...` names a new thread the way an agent does, `remind me to ...` a to-do through the agent's own to-do tool (with a time from `in 5 minutes`, `in 2 hours`, `tomorrow` or `at 3pm`), `rename the dentist one to Call the vet` and `let go of the dentist one` the same way, and `fail:<code>` (`fail:busy`, `fail:auth`, any code under Connect) that error, with its words.
- A share from the share sheet is an ordinary send into the home thread, `threads/messages/messages`, with a `clientId` starting `share-`: the shared link or words as `text`, and any pictures as `images` with `imageText`. The sheet closes once `accepted` arrives, so finish the turn on your own and let the person know (see Live Activities for turns).

### Time zones

**In the starter server** (`server/zone.ts`). The Mac stays home while its person travels. The app sends the name of the phone's zone, `timeZone`, an IANA name like `America/New_York` or `Asia/Kathmandu`, at the top of these bodies:

- `POST threads/:id/messages`, however it was sent: typed, a voice memo, the share sheet, a card's answer, a notification's Reply, and each of those tried again. It's the zone the words were written in, so one that waited goes by its own.
- `POST connect`.
- `POST devices`: the zone the phone is in now. The app sends it each time it's opened, and when your server is back in reach. A phone iOS wakes by itself leaves it out.
- `POST reminders`, `PATCH reminders/:id`, `POST reminders/:id/later`, `POST reminders/:id/reopen` and `POST reminders/update`. It's the zone the phone is in when the call goes.
- `POST threads/:id/messages/:mid/follow-up`, for a server that has follow-ups: `tomorrow` is tomorrow there. The starter doesn't.

When it's missing (an older app, another client) or it's a name you don't know, use your server's own zone, and never turn the call down for it. An offset like `+05:30` isn't a name: it can't say when the clocks change.

What to do with it:

- **A time without an offset** (`2026-12-25T18:00`) is on a clock in that zone. One with an offset is a moment already, and the offset wins.
- **A day without a time** pings at 9 in the morning, wherever the person is by then. Set those still to ping by the zone in `POST devices`, and one from a send that waited by its `phoneZone`. One that was still to ping when they flew on past its 9 pings at once. One set, or put back by an Undo, after 9 has passed doesn't.
- **The night the clocks change.** An hour that never comes is as much later as the clocks moved: 2:30 AM on March 14, 2027 in New York is 3:30. One that comes twice is the first of the two, or the second once the first has passed.
- **A to-do with a time keeps its moment.** Keep the moment, and no clock time to work out again later: a to-do set for 6 PM at home still pings then, which is 10 the next morning in Tokyo.
- **What the agent is told and says.** Tell it the date and time there with each message, by name, since "today" may be another day than the Mac's. Show it each to-do's time on that clock, and read the times it gives on the same one. That way "tomorrow at 6", the card and the ping are one moment.
- **Later on a ping.** Nobody says where the phone is when a ping goes, and the zone its to-do was set in may be a trip that's over. So work the `later` choices out on your server's clock, and write each `at` with that clock's offset (`-07:00`). When the phone's clock has another offset then, and every label is one of the starter's (`In an hour`, `This evening`, `Tomorrow morning`, `This weekend`, `Next week`, with `In an hour` among them), the app works them out again on the phone's clock, from when the ping went. Labels of your own, and times in UTC (`Z`), keep the moments you sent.
- **Nothing more than the name.** The zone is all the app says about where someone is. Keep it out of your log, and no longer than you need it.

How the starter does it:

- The zone is held in memory for the turn. It isn't in `data.db`, with the message or with a to-do, and it isn't in the log.
- An agent that keeps a history of its own does have it: the words below are part of what it's sent, so Claude in a folder, Codex and Antigravity may keep them, zone and all, in their own files on the Mac.
- Every agent gets it the same way, in the words after the message: `It's now Friday, December 25, 2026 at 10:15 AM (2026-12-25T10:15:00+09:00, Asia/Tokyo).`, and that the Mac's clock says something else, when it does. An agent module finds the name in `turn.timeZone` too (`server/agents/agent.ts`). An agent of your own behind this contract reads `timeZone` in the send's body.
- A plan's limit that comes back at a time says it on the person's clock.

What it leaves on the Mac's clock:

- The daily limit's day, midnight to midnight, and its words, and a time in the `problem` of `GET health`.
- `due` and `moment` go out with the Mac's offset. They're moments, and the app shows them on the phone's own clock.
- A day's to-do, until the app is opened after a flight. The phone says where it is only then, so January 5 set in Tokyo still pings at 5 PM on January 4 in Denver when nobody has opened the app since.
- A typed to-do for a day that waited on the phone without a connection goes by the zone the phone is in once it's sent. One with a time carries its offset, so its moment never changes.
- An agent that runs as its own program (Claude Code, Codex) may see the Mac's date by itself, say with `date`. The words after the message tell it to go by the person's.
- When a country changes its clocks, the starter goes by the rules that came with its Node, which can be older than the phone's. Until that Node is updated, a time there can be an hour off: Node 22.22.1 doesn't have the changes of 2026 for Vancouver, Edmonton, Winnipeg and Morocco. `node -p process.versions.tz` says which rules it has.

### Cards

**In the starter server:** `checklist` and `choice`, and from the agent's to-do tools, `reminder` and `reminder-update` (see To-dos). The starter's prompt asks the model for at most one `checklist` or `choice` card per reply, written as a fenced `card` block that the server takes out of the text (`server/cards.ts`). Later in the thread the agent reads what its card held as a short note, such as `[a checklist, Camp: Tent, Stove]`, and never as the block.

**Only `checklist` and `choice` are taken from the model's words**, with their own fields and nothing else. Any other type there is dropped, with a line in the server's log. A page or a file the agent reads can put words in its mouth, and the app fetches a `link` card's address by itself, so a card like that could carry private words out. Send the other types from your server's own code, the way the to-do tools send theirs.

Every card is a JSON object with a `type`. A card missing a required field, or of a type the app doesn't know, is dropped, and the rest of the reply still draws. Each dropped card leaves one line in the app's log naming its type: look in Xcode's console while the app runs, or in Console.app with the category `cards`. "Web URL" below means `http` or `https`; anything else drops that field.

| `type` | Required | Optional | What the app does |
|---|---|---|---|
| `checklist` | `title`, `items` (strings) | | A list to check off. |
| `choice` | `question`, `options` (2 to 5 strings) | | Buttons. A tap sends that option as the person's next message. |
| `link` | `url` (web), `title` | `summary`, `price`, `image` (web), `site` | A link preview. A reply's links show together as a gallery. |
| `place` | `name`, `address` | `note`, `url` (web; any other url drops the card) | A place. A tap opens Maps. |
| `decision` | `question`, `options` (2 to 4, each `{"label", "detail"?, "url"?}`) | | Options your server looked into, each with the fact that decides it. A tap sends that option as the person's next message. |
| `reminder` | `id`, `title` | `due`, `notes`, `moment`, `why`, `caught`, `acting`, `threadId` | A to-do, stacked with the reply's other to-dos (see To-dos for the fields). |
| `reminder-update` | `action` (`complete`, `move`, `rename` or `letgo`), and `match` (words from the to-do's title) or `id` | `due` (needed to move), `title` (needed to rename), `why` | A change to a to-do. The app asks `POST reminders/update` what came of it and offers Undo. |
| `thread` | `id`, `title` | | A thread your server started. A tap opens it. |
| `thread-update` | `id`, `thread` (its name now), and a change: `title` with `from` (a rename), `pinned` or `archived` | | Says what your server changed on a thread, with Undo. |

### Stop

**In the starter server.**

`POST threads/:id/stop` with `{"clientId": "6F1C2D9E-..."}` answers `{"stopped": true}`.

The Stop button. The app closes the stream itself first, then calls this. Stop the turn running or waiting in line for that `clientId`, store no reply and send no push, however the model ends. A stream still open to that turn gets `error` with `{"message": "Stopped.", "retryable": true, "stopped": true}`. Answer `stopped: false` when nothing was running; the app then looks for the reply in the thread.

### Devices

**In the starter server.**

`POST devices` with `{"apnsToken": "a1b2c3...", "timeZone": "America/New_York"}` answers `{"ok": true}`.

The phone's push token, as hex, sent each time the app opens. `timeZone` is there when someone has the app open, and sets when a to-do for a day pings (see Time zones). Keep every token, with the phone that sent it, so removing a phone removes its pushes too (see Connect). The same push token from a newer pairing moves to that one. Drop one when Apple answers 410 or `BadDeviceToken`, as the starter does.

### The reply push

**In the starter server.**

When a reply lands that nobody watched (the phone hung up mid-reply), or that was typed into a notification's Reply, the starter sends one alert to every device:

```json
{
  "aps": {
    "alert": {"title": "Halfwild", "body": "It opens at 8 and runs until noon."},
    "thread-id": "messages",
    "category": "AGENT_REPLY"
  },
  "threadId": "messages",
  "messageId": "m_51c3"
}
```

`body` is the reply in plain words, a list read out with commas, without its marks or the addresses behind its links, up to 500 characters and with "..." where some are left out. A reply that was only a card says "Sent you a card." A tap opens `threadId`. A long press offers Reply: the words go into that thread with `fromNotification: true`, and when `messageId` is there, quoting that message. The starter always sends `messageId`, the stored reply's id, and `aps.badge`, the unread count across threads that aren't archived. The starter sends no sound. While the turn's Live Activity shows the answer, this alert waits until the app takes the island down (see Live Activities for turns). More pushes are under Pushes.

---

## Every other call

Everything below is **not in the starter server** unless its section says so. Each group starts with what it adds for the person using the app.

### Threads, more

**In the starter server** (feature `threads.manage`). Adds: unread dots and the number on the app icon, and renaming, pinning and archiving threads.

**`PATCH threads/:id`** with any of `{"title": "Garden", "pinned": true, "archived": false}` answers the thread as stored. Only what changes is sent.

**`POST threads/:id/read`** (no body). Any 2xx. The person opened the thread. The app then reloads the threads list and sets the icon number from the `unread` counts.

**`POST threads/:id/unseen`** with `{"message": "m_51c3"}` answers `{"badge": 3}`. A reply finished while the app was in the background. Count it unread, once even if the call comes again, and answer the unread total across threads that aren't archived. The app puts `badge` on its icon.

How the starter does it: a thread's `unread` is the number of its replies counted unread since it was last read. A reply that lands with nobody watching (the reply push) counts on its own, and the app's `unseen` for the same message doesn't count it twice. A rename needs words (`400` otherwise), `pinned` and `archived` are `true` or `false`, and the home thread can't be archived (`400`). An unknown thread answers `410` with words, here and on `POST threads/:id/messages`.

### Message actions

**Branching is in the starter server** (feature `branch`). Tapbacks, moving and follow-ups aren't. Adds: actions in the long-press menu on a message. Each has its own name in `features` (`reactions`, `branch`, `move`, `followUp`), so you can add one at a time and the menu shows only what works.

A server that sends no `features` list shows none of the four, whatever it answers.

**Older apps.** An app built before the four were split knows only `messageActions`, and takes it to mean all four. The starter never lists that name, so such an app keeps those actions hidden, branching with them, and everything else in it works as before. Build the app again to get Branch. A server that answers all four can list `messageActions` beside the four names, and then both apps show them all.

**`PUT threads/:id/messages/:mid/reaction`** with `{"reaction": "love"}` answers the message as stored. `null` takes the tapback back, and is sent rather than left out. Values are the six listed under Messages.

**`POST threads/:id/messages/:mid/branch`** with `{}` answers a new thread, seeded with that message. The starter copies the message with its photos, files, cards and time under a new id, with `branchedFrom` on the copy and the new thread in the original's `branches`. The thread is named by the message's first words, and its first reply may name it better, like any thread. The agent gets the copy as the only thing said there so far. A message that isn't in that thread answers `410` with words. Keep it from being a `404`, which hides the feature.

**`POST threads/:id/messages/:mid/move`** with `{"to": "t_7c11"}` answers:

```json
{"marker": message, "moved": [message, ...], "to": thread}
```

Moves the exchange the message belongs to (the person's message and its answer) to another thread. `marker` is the row left behind: a message with `moved: {"threadId", "title", "count"?, "batch"?}` and no words, which offers Undo. Moved messages carry `movedFrom: {"threadId", "title"}`.

**`POST threads/:id/messages/move`** with `{"ids": ["m_51c2", "m_60a1"], "to": "t_7c11"}` answers the same. Several at once, all or none. Refuse with `409` and `{"error": "That answer is still coming.", "messageId": "m_60a1"}`.

**`POST threads/:id/messages/:markerId/unmove`** with `{}` answers `{"messages": [message, ...]}`: the messages put back, oldest first.

**`POST threads/:id/messages/:mid/follow-up`** with `{"moment": "tomorrow", "timeZone": "America/New_York"}` answers `{"followUp": {"id": "fu_9", "at": "2026-11-11T16:00:00Z"}}`. The agent comes back to this message at that moment, in a new turn. Moments are `tonight`, `tomorrow`, `weekend` and `next-week`; your server picks the time, where the phone is (see Time zones). One per message, so a new one replaces the last. Answer `400` when the moment has passed. The message then carries `followUp`, and the answer carries `followUpOf` (the message's id).

**`DELETE threads/:id/messages/:mid/follow-up`** (no body). Any 2xx. Lets it go.

### Photos, files and voice

**Partly in the starter server:** photos and files in a send, voice memos, and fetching them back (features `images`, `files` and `memos`). Not yet: the agent's own pictures in a reply, and `POST speak`. Adds: pictures, files and voice memos in messages, the agent's pictures in replies, and replies read out loud.

How the starter does it (`server/media.ts`, and each agent's module for what it's handed):
- Everything lands in `workspace/uploads/`, named from the send's `clientId`: `<clientId>-photo-1.jpg`, `<clientId>-file-1-<name>`, `<clientId>-memo.m4a`. Names on disk keep only letters, digits, dots, dashes and underscores, so a sent file name can't reach outside the folder. The same send sent again writes the same files.
- Photos are checked by their first bytes (JPEG, PNG, GIF or WebP), up to 10 a message and 3.75 MB each (5 MB once base64, the most Claude reads in one image). Files go up to 5 a message and 10 MB each, and a file that's a picture is held to a photo's 3.75 MB. Photos and files together go up to 18 MB a message, which keeps the whole body under 25 MB. A send past that, or with a photo that isn't a picture, is refused before the stream opens: `400` or `413` with `{"error"}` in words.
- With Claude, the message's photos go as image blocks, each followed by the words `imageText` read off it; PDFs as document blocks; text files (UTF-8, up to 200 KB) as text document blocks; a picture sent as a file as an image; any other file by its name only. They go as one user message in the Agent SDK's streaming form, on a plan and with a key alike. Another agent gets what it can open (`reads` in health) and the name of anything else. Older messages' photos are mentioned in the conversation, not sent again. The words read off them do go along, up to 1,000 characters for each photo, marked as read by the phone and not typed. So keep `imageText` with the message.
- The person's message is stored with `images` (the refs), `files`, and for a memo `audio` and `audioSeconds`, so they come back on reload.
- A memo's `transcript` goes into the turn as text, and the message's `text` is `Voice memo: <transcript>`. A memo with no transcript still lands, with `text` `Voice memo`, and the agent is told a memo arrived without words, so it asks for them.
- `POST uploads/audio` takes `m4a` or `caf` up to 200 MB, written to disk as it arrives, and refuses a body that isn't that audio. When the Mac can't write it, a full disk say, it answers `500` with words, and nothing is left behind. A `clientId` is 8 to 100 letters, digits, dashes or underscores.
- `GET uploads/<name>` answers only names in that folder, with the file's content type.

**`GET /app/v1/attachments/...` or `GET /app/v1/uploads/...`** answers the file's bytes. These are the full paths a message's `images` and `audio` carry, fetched with the token. The app won't fetch any other path, and keeps the audio it has fetched, so a new recording needs a new name. Waits 120 seconds. To show the person's photos, store the base64 `images` from the send and answer them with refs like these in the stored message.

**`POST uploads/audio?clientId=6F1C2D9E-...&ext=m4a`**, with the audio file as the body (`Content-Type: audio/mp4`, or `audio/x-caf` when `ext` is `caf`), answers:

```json
{"ref": "/app/v1/uploads/6F1C2D9E-...-memo.m4a"}
```

A voice memo's audio, sent before the message that carries it (`memo.ref` in the send). Waits 5 minutes. A ref in this exact form lets the phone play its own copy instead of downloading it.

**Pictures in a reply.** Put each picture in `workspace/uploads/` and send its ref (`/app/v1/uploads/<name>`) in the `images` of the reply's `done` event, and keep the same `images` on the stored reply so they come back on reload. The app draws them above the reply's words as soon as `done` arrives, and fetches them with the token, so nothing in the app changes.

**`POST speak`** with `{"text": "It opens at 8 and runs until noon."}` answers audio bytes: MP3, M4A, WAV or CAF. A reply read out loud in talk mode. Waits 60 seconds.

### Search

**In the starter server** (feature `search`). Adds: search across every conversation, in the threads panel.

**`GET search/messages?q=dentist&limit=20`** answers:

```json
{"hits": [{"threadId": "messages", "threadTitle": "Halfwild", "messageId": "m_44b0", "role": "agent",
           "at": "2026-11-03T17:05:00Z", "snippet": "The dentist moved you to Thursday at 9:45"}]}
```

A tap lands on that message in its thread.

How the starter does it: every message's words go into a SQLite FTS5 index as they're stored, the person's and the agent's, without markdown marks or link addresses. A search finds messages holding every word searched for, each as the start of a word (`dentis` finds "dentist"), best match first, in archived threads too. Chinese, Japanese and Thai put no spaces between words, so a word of theirs is found anywhere in a message, newest first. Quotes and punctuation in the search can't break it. `limit` is 20 when left out and 50 at most. `snippet` is a few words around the match, with `...` where it's cut.

### To-dos

**Partly in the starter server** (feature `todos`): to-dos at a time or on a day, typed to-dos, Done, Later, Let go, edits, Undo, the agent's own tools, and a ping at each one's time. The app in this repo offers time and day moments only. Adds: the agent keeps the person's to-do list. It shows as the To-dos card above the message field, in the threads panel, and in to-do notifications.

A to-do:

```json
{
  "id": "t-3c9e1a7b20f4",
  "title": "Book the dentist cleaning",
  "state": "open",
  "moment": {"kind": "time", "at": "2026-11-12T09:00:00-08:00"},
  "dueLabel": "Thursday 9:00 AM",
  "why": "You said you'd call this week",
  "origin": {"kind": "thread", "label": "Tuesday's chat", "threadId": "messages"},
  "nextStep": "Call the front desk",
  "later": [{"label": "Tomorrow morning", "moment": {"kind": "time", "at": "2026-11-11T09:00:00-08:00"}}]
}
```

Only `id` and `title` are required, and a row your server gets wrong drops alone.

| Field | |
|---|---|
| `state` | `open`, `done` or `letgo`. A `letgo` one is never listed. |
| `moment` | When it comes up: `{"kind": "time", "at"}`. `at` may be ISO with an offset, or local time without one (`2026-11-12T09:00`). |
| `due`, `dueLabel` | `due` is local time, or a bare date for the whole day. `dueLabel` is your words for the moment. |
| `notes`, `why`, `nextStep` | Free words. `nextStep` is the smallest next step. |
| `caught` | Optional, `true` or `false`. Your server added it from something the person said, without being asked; the app marks it "Heard you" and its Undo calls `remove`. The starter never sets it. |
| `acting`, `actingThreadId` | Optional. `acting: true` when the agent is doing it itself, and the thread it's doing it in; the app shows "Halfwild is on it" (with your agent's name), and a tap opens that thread. The starter never sets them. |
| `threadId` | Where it came up. |
| `group` | `now`, `today`, `later` or `done`. The app works it out when left out. |
| `at`, `doneAt`, `firstSeen` | When it was made, done, and first came up. |
| `origin` | `{"kind", "label", "threadId"?, "messageId"?}`: where it came from, in plain words. |
| `tried` | Up to ten `{"at", "kind", "label", "threadId"?, "messageId"?}`: what the agent tried. |
| `raised` | `{"count", "last"}`: how often your server brought it up. |
| `later` | `[{"label", "moment"}]`: the next moments it can move to. Later on a notification takes the first still ahead. |

Calls on one to-do wait 20 seconds and answer `{"reminder": to-do}`; any other 2xx answer is still taken as a yes.

**`GET reminders`** answers `{"reminders": [to-do, ...]}`: open ones, and recently done ones. The To-dos list.

**`POST reminders`** with:

```json
{"clientId": "A1B2C3D4-...", "title": "Pick up the dry cleaning", "due": "2026-11-11T17:00", "notes": "Two shirts",
 "timeZone": "America/New_York"}
```

A to-do the person typed. Only `clientId` and `title` are required. `timeZone` goes with every call here that can set a time (see Time zones). **The id must be `t-` followed by the first 12 hex digits of the SHA-1 of `clientId`**: the phone works it out too, so the row it shows at once is the row you keep, and a resend lands on the same row.

**`POST reminders/:id/done`** with `{}`. Done.

**`POST reminders/:id/later`** with `{"moment": moment}`. Moved to that moment. When it has already passed (a ping keeps the choices it went with), move it to an hour from now, or it would never ping again.

**`POST reminders/:id/reopen`** with `{"moment": moment}` or `{"moment": null}`. Undo of Done or Let go, and Add after a card's Undo: open again, at that moment or its own. It has to work after `remove`, so keep a to-do that was taken back.

**`POST reminders/:id/letgo`** with `{}`. Let go: never listed again.

**`POST reminders/:id/remove`** with `{}`. Undo on a `reminder` card, or on a to-do your server caught: take it back. Never list it or ping it, and answer any other call on it with `404`. The card then offers Add, which is `reopen`.

**`POST reminders/:id/stop`** with `{}`. The agent stops doing it itself; the to-do stays.

**`PATCH reminders/:id`** with any of `{"title", "notes", "nextStep", "due"}`. New words or a new time from the to-do's page. Only what changes is sent.

**`POST reminders/update`** with `{"card": reminder-update card, "op": "state"}` answers `{"state": "applied", "reminder": to-do}`. What came of a `reminder-update` card: `applied`, `notFound` or `undone`. `op` is `state` (just asking), `undo` or `redo`. Waits 20 seconds.

When the list changes on your side, send the `reminders` wake (see Pushes) so the phone catches up.

How the starter does it (`server/todos.ts`):
- To-dos live in a `todos` table in `data.db`. A time without an offset is read in the zone the phone names (see Time zones). `due` goes out as the server computer's local time with its offset and seconds (`2026-11-12T09:00:00-07:00`; the app's ISO 8601 reader needs the seconds), with a matching `moment`, or as a bare date for a day.
- Each open to-do pings once when its time comes: the `AGENT_REMINDER` alert to every phone, with `title`, `why`, `moment` and `later`. A day's to-do pings at 9 in the morning where its person is (see Time zones). A clock reads the table every 15 seconds, so a restart loses nothing. When no phone took a ping and that may pass (Apple can't be reached, or answers `429` or `5xx`), it goes again, waiting longer each time up to a minute, under the same `apns-collapse-id`, so a phone that had it already shows one. A ping more than a day late is skipped. A new time still ahead pings again. Pings need Apple's key; the list works without it.
- `later` is filled on every open to-do: In an hour, This evening (before 4 PM), Tomorrow morning, and This weekend or Next week, on the server computer's clock (see Time zones, Later on a ping).
- `GET reminders` lists open to-dos, soonest first, then those done in the last two days.
- Only time moments are kept. Any other moment answers `400` with words. A due it can't read answers `400`. `later` on a let-go to-do answers `400`. An unknown id answers `404`.
- `remove` marks the to-do `removed` and keeps its row, so `reopen` brings it back as it was. `stop` changes nothing (the starter's agent never does a to-do itself) and answers the to-do.
- The agent gets six tools: `todo_add` (a title, and a due time or day when the person said one), `todo_list`, `todo_complete`, `todo_move`, `todo_rename` and `todo_letgo`. To-dos can't repeat, and it's told to say so. An agent that runs as its own program reaches them over MCP, on a port only this Mac can reach (`server/agents/tool-server.ts`). Each turn tells it the time now, where the person is. When a time it gives has already passed, the tool's answer says the to-do won't ping. A turn that's tried again finds the to-do it already made instead of adding it twice. Each add puts a `reminder` card under the reply; every other change a `reminder-update` card with the to-do's `id`, and as `match` the title it had. A rename's `title` is exactly what was saved, since Undo finds the change by it. `POST reminders/update` answers those cards from what the tool did, and Undo and Redo put back only what that change touched: undoing a rename leaves a to-do that's been done since done, and an Undo never sets off a ping for a time that has passed. A tool's change sends the `reminders` wake a second after the last one.

### Live Activities for turns

**In the starter server when `config.json` has Apple's key** (feature `liveActivity`; without the key these calls answer `404`). Adds: a turn that keeps going in the Dynamic Island and on the Lock Screen after the person leaves the app (a share, say), updated by your server.

**`POST activities`** with `{"token": "<hex>", "clientId": "6F1C2D9E-..."}` answers `{"ok": true}`. The update token for the island of the turn with that `clientId`. Push its status lines and the answer to it.

**`POST activities/start-token`** with `{"token": "<hex>"}`. Any 2xx. The push-to-start token for turn islands, sent at every launch and after pairing. Start an island the moment a share lands, with `clientID` in its attributes; the app then sends that island's update token with `POST activities`.

**`POST activities/:clientId/end`** (no body) answers `{"ok": true}`. The app took that island down. Stop updating it, and send the turn's answer as a regular push instead.

How the starter does it (`server/activities.ts`):
- While the app watches the stream, it runs the island itself and the starter pushes nothing.
- Once nobody watches (the phone hung up), each new status line goes to the island as an `update` at priority 5, one every 2 seconds at most, the latest kept for last, with a `stale-date` 15 minutes out.
- When the reply lands with nobody watching, one `update` carries `status`, `failed`, `reply` (the answer in plain words, up to 500 characters, fewer when they'd take the push past Apple's 4 KB) and `finishedAt`, with an `alert` and a `stale-date` 10 minutes out. The island stays up until the app takes it down; the reply's own alert waits until `POST activities/:clientId/end`, then goes. A failed turn's island has `failed: true`, the error's words as `reply`, and the alert title "Halfwild couldn't finish" (with your agent's name).
- A turn stopped while nobody watches gets `end`, gone at once.
- A send whose `clientId` starts `share-` starts its own island by push to the start token of the phone that sent it, with `question`, `threadID`, `startedAt` and `clientID` in its attributes. If the turn ends before the island's update token comes, the token gets the answer as soon as it does.
- Dates in `attributes` and `content-state` (`startedAt`, `finishedAt`) are sent as seconds since 2001-01-01, how Swift reads a `Date` by default. Check one on a phone (see Live Activities under Pushes).

---

## Pushes

Pushes go through Apple (APNs) with your key; `server/apns.ts` sends all three kinds below. The topic is the app's id (`BRAND_APP_ID`, for example `com.example.agent`). The header rules below are Apple's:

| Kind | `apns-push-type` | Topic | Payload |
|---|---|---|---|
| Alert | `alert` | app id | `aps.alert`, plus the keys below |
| Silent wake | `background`, priority 5 | app id | `{"aps": {"content-available": 1}, "wake": "..."}` |
| Live Activity | `liveactivity` | app id + `.push-type.liveactivity` | `aps.event`, `aps.content-state`, `aps.timestamp` |

### Alerts

**In the starter server:** `AGENT_REPLY` (see The reply push) and `AGENT_REMINDER` (see To-dos). Not `AGENT_VOICE`.

Any alert with a top-level `threadId` opens that thread on a tap, except a to-do's (`reminderId`), which opens the To-dos list with that to-do's own page. An alert that arrives while the app is open still shows as a banner.

| Category | Keys | Buttons and what they call |
|---|---|---|
| `AGENT_REPLY` | `threadId`, `messageId` | Reply: sends the words into `threadId` with `fromNotification: true`, quoting `messageId`. Asks for Face ID. |
| `AGENT_REMINDER` | `reminderId`, `threadId`?, `title`, `why`, `moment`, `dueLabel`, `later` | Done: `POST reminders/:id/done`. Later: `POST reminders/:id/later` with the first `later` moment still ahead, or an hour from now when every one has passed. Reply: sends the words into `threadId` (or the home thread) quoting `reminder:<id>`, with `reminderId`. A long press shows the to-do with every `later` choice still ahead, and `In an hour` is counted from then. On a later day than the push, the others show their own day and time (`Today 9:00 AM`) in place of their labels. Away from the server's clock, the starter's choices are worked out on the phone's (see Time zones). |
| `AGENT_VOICE` | `threadId`, `voice` | A voice note. Set `"mutable-content": 1`. |

A to-do alert:

```json
{
  "aps": {
    "alert": {"title": "Halfwild", "body": "Book the dentist cleaning"},
    "category": "AGENT_REMINDER",
    "thread-id": "messages",
    "interruption-level": "time-sensitive",
    "sound": "default"
  },
  "reminderId": "t-3c9e1a7b20f4",
  "threadId": "messages",
  "title": "Book the dentist cleaning",
  "why": "You said you'd call this week",
  "moment": {"kind": "time", "at": "2026-11-12T09:00:00-08:00"},
  "dueLabel": "Thursday 9:00 AM",
  "later": [
    {"label": "After lunch", "moment": {"kind": "time", "at": "2026-11-12T13:00:00-08:00"}},
    {"label": "This evening", "moment": {"kind": "time", "at": "2026-11-12T18:00:00-08:00"}}
  ]
}
```

A voice note:

```json
{
  "aps": {
    "alert": {"title": "Halfwild", "subtitle": "Voice note, 0:32", "body": "Quick one while you're out. The dentist moved you to Thursday..."},
    "mutable-content": 1,
    "category": "AGENT_VOICE",
    "thread-id": "messages"
  },
  "threadId": "messages",
  "voice": {"ref": "/app/v1/uploads/voice-1794300000.m4a", "duration": 32, "text": "Quick one while you're out. The dentist moved you to Thursday at 9:45..."}
}
```

The phone fetches `voice.ref` with the token, within about 8 seconds, and attaches it so a long press plays it. If it doesn't arrive in time, the alert shows as sent.

### Silent wakes

| `wake` | What the app does |
|---|---|
| `reminders` | Sends what's waiting, then reads `GET reminders`. The starter sends it after its agent changes the list. |
| `threads` | Reloads the threads list, after your server made, renamed or moved a thread. The starter doesn't send it. |

### Live Activities

The app hands your server two kinds of tokens: a push-to-start token (sent at every launch and after pairing), and an update token for each running island. To start one, push `"event": "start"` to the start token with `attributes-type`, `attributes`, `content-state` and an `alert`. Then push `"event": "update"` or `"end"` to its update token, which the app sends you once the island is up.

| Live Activity | `attributes-type` | Start token | Update token | Taken down on the phone |
|---|---|---|---|---|
| A turn | `AgentTurnAttributes` | `POST activities/start-token` | `POST activities` | `POST activities/:clientId/end` |

The turn's attributes and content-state (fields marked ? may be left out; the rest are required):

- **Attributes:** `question`, `threadID`, `startedAt`, `clientID`? (the send's `clientId`, for an island you started by push).
- **Content-state:** `status` (your status line), `failed`, `reply`? (the answer in plain words), `finishedAt`?, `island`? (the answer restated in about 200 characters for the expanded island).

While a turn's island is up, the app draws a small world of mountains in it, from pictures it rendered itself, so there's nothing to send for that.

The app's code doesn't fix how dates inside `attributes` and `content-state` are written: Apple's ActivityKit reads them, not the app's own decoder. Check one push on a phone before relying on a date there.

---

## Add a feature

The starter already has threads, more, branching, search, to-dos at a time, photos, files and voice memos, and the turn's Live Activity. Add the rest one group at a time, starting with one you can see:

1. **Pictures in a reply** (`done` with `images`, see Photos, files and voice). An agent in a folder can show a picture from it with its words. The app already draws them; only the server changes.
2. **More message actions:** tapbacks, moving and follow-ups, one at a time (list `reactions`, `move` or `followUp` in `features`). The app has them built and keeps each one hidden until your server lists it. Branching is there already, as the one to copy.
3. **The agent's voice.** `POST speak`, so talk uses your server's own voice (list `speech` in `features`). Without it the phone reads replies out with its own voice.

After each one, run `./halfwild verify`. A prompt for your coding agent, for the first one:

> Read "Pictures in a reply" under Photos, files and voice in CONTRACT.md. Let an agent that runs in a folder show a picture from it: give it a tool that takes a path inside that folder, copies the picture into workspace/uploads/, and adds its ref to the reply, so the `done` event and the stored reply both carry it in `images`. Follow links first and refuse anything outside the folder, anything in NEVER_READ (server/agents/folder.ts), and anything media.ts doesn't read as a picture by its first bytes. Never let the tool take a web address: a page the agent reads could use one to carry private words out. Also make the fake model attach a small picture when my message has the word `picture`, so I can try it without an API key. Keep everything else as it is, run ./halfwild verify, then tell me how to see it in the app.

## More an agent app can do

The starter leaves these out. Each one needs its own calls, which you design:

- **Memory:** the agent remembers things about the person, who can read, fix and forget each one.
- **Long tasks:** longer work the agent keeps at on its own, in its own thread, asking when it needs a decision.
- **The camera:** point it at a label or a page, and the agent reads what's there.
- **Calendar:** the person's days, read only, so the agent can plan around them.
- **Siri and Shortcuts:** asking the agent through Siri, Shortcuts and the Action Button.
- **Widgets:** the latest word and the next to-do on the Home Screen and the Lock Screen.
- **The Watch:** the agent on the wrist.
