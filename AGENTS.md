# Halfwild, for the coding agent

You're helping someone with Halfwild: an iPhone app (`app/`) and the small server it talks to (`server/`), which runs their own AI agent on their own Mac. MIT licensed (`LICENSE`); third-party terms are in `NOTICE`.

## Your job

Help this person get Halfwild onto their iPhone, talking to their own agent. Then help them make it theirs: its name, voice, symbol, colors and icon are in SETUP.md, under Make it yours, a new kind of card is under Add a card type below, another agent to answer is under Add an agent, and another animal is under Add an animal. When they want the whole thing to be theirs, Make it all yours is the list, in order.

They may never have used Terminal. Run the commands yourself, and keep going until something needs them.

## Setting it up

Run `./halfwild` in this folder, or `./halfwild <path>` with the folder of an agent they already have. It never waits for typing when you run it. It does what it can, then prints one line of JSON and ends, always inside 90 seconds:

```json
{"at":"hello","needs":"answer","say":"Next, Robin says one short hello to this Mac...","then":"./halfwild --iphone yes --hello"}
```

- **`say`** is for the person. Repeat it as it's written: it names the exact things to tap.
- **`needs`** says who has to move, and the exit code says the same.

  | `needs` | Exit code | What to do |
  |---|---|---|
  | `null` | 0 | It's all done. |
  | `answer` | 11 | Ask them. Put the answer into `then` where the blank is, and run it. `choices` lists what it can be. With `usual`, they can skip it: pass `""`. |
  | `person` | 10 | They have something to do. Tell them, wait `wait` seconds, and run `then`. |
  | `time` | 12 | A download or a build is going on by itself. Wait `wait` seconds, and run `then`. |
  | `fix` | 1 | Something is broken. `say` has what it is and what to do. |

- **`then`** is the next command, whole. Run that one, and don't build your own.

Three things need their yes in this chat, each time, after they've read `say`:

- **`--hello`** makes a real reply. It uses their Claude or ChatGPT plan's limits or Antigravity's quota, or bills their key: `say` has which.
- **`--trust-folder`** lets a folder's tool servers and hooks start by themselves. `starts` lists them, with `yours` on the ones from their own settings. Show them that list. The value stands for exactly what it shows, so when something changes you're asked again.
- **`--pass-<name>`** gives one of their keys to a folder's tools.

Some things only they can do. Halfwild opens a window for pasting a key (never ask for one in the chat), and for choosing full access when a folder's agent already runs on a key or Antigravity. On a Claude or ChatGPT plan no window opens: they run `./halfwild agent` in Terminal themselves, pick the folder again, and choose Full. Signing in to Claude, Codex, Antigravity, Xcode and Tailscale, and everything on the iPhone, is theirs too.

Halfwild doesn't favor one agent. Ask which they use, and set up that one. Only Claude on a plan and practice replies have answered on a real account so far (`TRIED` in `server/agents/index.ts`). The menu marks the rest "(untested)", so tell them that before they pick one. `--agent` takes `claude`, `codex`, `gemini`, `practice`, `folder`, `key` (Claude with an API key) and `openai` (OpenAI with one), and `local` when an app with a model is open.

Once it's set up, `./halfwild` says how things are, and `./halfwild agent`, `key`, `access look`, `limit 50`, `phones` and `phone` each change one thing, with the same JSON. `SETUP.md` is the same path for a person. Keep the two in step when you change either.

## How Claude is connected

Claude answers in one of two ways, both on the Claude Agent SDK. `agent.auth` in `server/config.json` says which.

- **`plan`**, the usual one. Every message starts the person's own `claude` program, as `claude -p` with JSON in and out, and it ends with the reply. It's the program they installed, run unchanged, with the sign-in they made in it. Before each message `claude auth status` says whose account would answer, which is free, and anything but a plan stops there. No key or token is passed to it.
- **`key`**. The SDK's TypeScript package, installed the first time, with the person's Anthropic API key from `server/.env`. Each reply is billed.

**Signing in is theirs alone.** Halfwild names the command and stops. Never run `claude auth login`, `claude auth logout` or `claude setup-token` for them, never ask for a sign-in or a token, never set `CLAUDE_CODE_OAUTH_TOKEN`, and never read the Keychain or Claude's own credentials. Don't build a sign-in into the app or the guide. One person's plan answers one person, so don't open this server to others on it.

When Claude can't answer, `./halfwild`, `./halfwild doctor` and the phone each say which of these it is:

| State | How you can tell | What they do |
|---|---|---|
| Missing | `claude` isn't in PATH, or where its installers put it | Get it from code.claude.com/docs/en/setup and sign in to it |
| Too old | `claude --version` is under `OLDEST` in `plan.ts` | `claude update`, or `brew upgrade claude-code` when it came from Homebrew |
| No answer | `claude --version` says nothing, or takes over 15 seconds | Wait a minute. It may be updating itself |
| Signed out | `claude auth status` says `"loggedIn": false` | `claude auth login` |
| Signed out, and they say it isn't | Their shell sets `CLAUDE_CONFIG_DIR`, which keeps the sign-in in another folder. Halfwild uses the usual one | `env -u CLAUDE_CONFIG_DIR claude auth login` |
| Run out | `loginExpiresAt` there is in the past. It happens now and then, and using Claude doesn't put it off | `claude auth login` |
| Billed | `authMethod` there isn't `claude.ai`, as with a Console account or a key helper | `claude auth login`, with their plan |
| Enterprise | `subscriptionType` there is `enterprise`. Many of those bill the organization for each reply | A Pro, Max, Ultra or Team plan, or `./halfwild agent` and a key |
| On hold | The reply says so | See claude.ai/restricted. Signing in again doesn't help |
| Turned off | The reply says the organization disabled it | Ask its admin, or `./halfwild agent` and a key |
| Pointed elsewhere | `apiKeyHelper`, or an `ANTHROPIC_` name under `env`, in a `.claude/settings.json` of theirs or the folder's. In the folder's, a proxy or a certificate setting too | Take that line out |
| Settings that can't be read | A `.claude/settings.json` of theirs or the folder's isn't JSON | Fix that file |
| Model not in the plan | The reply says so | `./halfwild setup --model sonnet`, then `./halfwild` |
| Limit used up | The reply says so, with the time it comes back | Wait, or `./halfwild agent` and a key |

After any of them, `./halfwild` goes on from where it was. `claude --version` and `claude auth status` are free to run. The second prints their email, so don't paste its answer anywhere.

What Claude may do on a plan is less than with a key. With no folder it has the web and Halfwild's own tools. In a folder it's read only, because a command could ask the Keychain for the sign-in. A tool server starts only when the person's own `~/.claude/settings.json` allows it by name (`mcp__name`), and one from a plugin doesn't start at all. Their claude.ai connectors stay off.

Where to change it, all under `server/`:

- **The model:** `./halfwild setup --model opus`, then `./halfwild`. Without one, a folder's own choice counts, then `PLAN_MODEL` in `agents/claude/plan.ts`. A Fable or `[1m]` model counts only when it's picked this way: some plans bill those to usage credits.
- **What it's started with, and how a state is told from another:** `started` and `signedIn` in `agents/claude/plan.ts`. `gate.ts` and `rules.ts` beside it hold web pages and tool servers to the person's rules, and `agents/keeper.ts` ends the program and what it started. A hook of the person's own that puts something in the background and lets go of it at once can leave that running.
- **The words:** `guide/plan.ts` for `./halfwild` and the doctor, `agents/words.ts` for the phone.
- **With a key:** `agents/claude/claude.ts`, and `folder.ts` for what Claude may do in a folder either way.

The tests use a stand-in for the program (`test/agents/claude-stand-in.ts`), so they need no plan. After Claude Code has moved on a lot, `cd server && HALFWILD_REAL_CLAUDE=1 node --no-warnings --test test/agents/claude-plan-program.test.ts` asks the real one whether it still keeps to its limits, on a made-up sign-in and with no network.

## How Codex is connected

Codex answers in one of two ways, both through `codex app-server`, the way in that OpenAI publishes for other apps. `agent.auth` in `server/config.json` says which. Nobody has tried either on a real account yet.

- **`chatgpt`**. The person's own `codex` program, run unchanged, with the ChatGPT sign-in they made in it. Halfwild asks it whose account would answer before each message, which is free, and anything but a plan with limits of its own stops there. No key or token is passed to it, even when the shell has one. It works with no folder, and in a folder it's read only, because a command could reach the sign-in.
- **`key`**. The same program with the person's OpenAI API key from `server/.env`, in a folder only. Each reply is billed, and their Codex sign-in isn't touched. This is the way to full access.

**Signing in is theirs alone here too.** Never run `codex login` or `codex logout` for them, and never read `~/.codex`. OpenAI's page on app-server says who may use it this way and can change: learn.chatgpt.com/docs/app-server.

| State | How you can tell | What they do |
|---|---|---|
| Missing | `codex` isn't in PATH, `~/.local/bin` or Homebrew's folders | Get it from learn.chatgpt.com/docs/cli and sign in to it with ChatGPT |
| Too old | `codex --version` is under `OLDEST` in `codex.ts` | Update it the way it came: `./halfwild` says which command |
| Signed out, or run out | `./halfwild` says which. `codex login status` only looks for a saved sign-in, so it can say "Logged in" for one that has run out | `codex login` |
| Signed out, and they say it isn't | Their shell sets `CODEX_HOME`. Halfwild uses `~/.codex` | `env -u CODEX_HOME codex login` |
| Billed | It's signed in with an API key | `codex login`, with ChatGPT |
| A work or school plan | Usage-based Business, Edu, Enterprise, or a plan Halfwild doesn't know. Many of those bill for each reply | `codex login`, with a plan of their own |
| Pointed elsewhere | Settings that someone else manages on this Mac send Codex to another address | Ask whoever manages it |
| Limit used up | The reply says so, with the time it comes back when Codex gives one | Wait, or `./halfwild agent` |

Worth telling them: their own `~/.codex/AGENTS.md` is always read, even with no folder, and their conversations are kept in `~/.codex/sessions`, like any others in Codex. Credits on their ChatGPT account can be spent once a limit is passed.

All of it is in `server/agents/codex.ts`: `planArgs` and `bareSettings` for what it's started with, `signedIn` for the plans it takes. The words are in `guide/plan.ts` and `agents/words.ts`. The tests play its messages, so they need no account. Give any new one a stand-in as its `command`, or it finds the real Codex on this Mac.

## One entry point

`./halfwild` is the only way in. Use its commands rather than calling `xcodebuild`, `xcodegen`, `npm` or `simctl` yourself; reach past it only to debug something it reported. `./halfwild help all` lists every one. These are for building, and print words rather than JSON:

- `./halfwild sim` runs the app on the simulator with practice data, with no server.
- `./halfwild server` starts the server. Run it as a background job of your own, and wait for the line `is listening`. Its first line names the model and who pays. If it says `Another copy of the server is already running`, use that one, or ask before stopping it. Never pass `--background` without asking: it adds a login item to their Mac.
- `./halfwild sim --live` runs the app on the simulator, paired with that server. The simulator has no speech, so add `-demoTalk` or `-demoMemo` to try talk or a voice memo on practice words. To see the welcome with no server, `./halfwild sim -demoWelcome happy` (or `key`, `offline`, `expired` and the rest in `FixtureConnectClient.swift`), with `-demoWelcomeAuto YES` to go through it without a tap, or `-demoStage waking` to hold one stage.
- `./halfwild sim` takes the app's launch arguments, to go straight to one thing and hold it for a picture:

  | Argument | What it does |
  |---|---|
  | `-demoSend "plan my day"` | Sends that message, so the island opens and a reply comes |
  | `-fixtureSpeed 4` | Practice replies take four times as long, to watch or record the island |
  | `-worldSky night` | Holds the sky at `dawn`, `noon`, `dusk` or `night`. A number is the sun's height in degrees, and can't be below 0: iOS reads a minus as a new argument |
  | `-islandAnimal wolf` | That animal in the island and in a new thread, for this launch |
  | `-demoNewThread YES` | A new thread, before its first message: the animal at home |
  | `-demoThread t_saturday` | Opens one thread, by its id in `app/Agent/Fixtures/threads.json` |
  | `-demoThreads YES` | The threads panel. With `-demoSettings YES` or `-demoAnimal YES`, that page of Settings |
  | `-demoNotifications YES` | Asks for notifications, which sample pushes need |

  The rest are in the code, each with a line on what it does: `grep -rnE '// -(demo|fixture)' app/Agent`. Light and dark is the simulator's own: `xcrun simctl ui <simulator> appearance dark`. Start practice data with `./halfwild sim` every time: once the app has paired, one opened by hand goes to the server.
- `./halfwild setup --name Robin`, `--host <address>`, `--model fake` and `--apns <file.p8>` each change one thing without the guide. `server/config.json` holds the key `./halfwild` uses with their server, so use these rather than editing it.
- `./halfwild doctor` checks everything in order, and its last line is the next step.

It reads these from the environment:

- `HALFWILD_MODEL=fake`: the server's free practice replies, for one `./halfwild server`. No key, no cost. It wins over `config.json`, except in the background server.
- `HALFWILD_SIM`: which simulator, by name or UDID. Without it, an iPhone that's already running on iOS 27 or later, else the newest one.
- `HALFWILD_PHONE`: which iPhone, when more than one is connected.
- `HALFWILD_DERIVED_DATA`: where Xcode builds (`app/build/DerivedData` by default).

Every failure prints its errors and one next step. Read them; never retry blind.

## After every change

```
./halfwild verify
```

It checks the repo holds no keys or private settings, parses and tests the server on the fake model, builds the app, and runs the app's tests, including its client against a throwaway fake-model server when the simulator trusts the local certificate (`./halfwild sim --live` has it do that once). It ends with `PASS` or a `FAIL` line and the errors. A change isn't done until it passes. For anything that shows on screen, also run it with `./halfwild sim` and look.

For a change only under `server/`, `./halfwild verify --server` runs the same hygiene check, parse and server tests, skips the app build, and ends with `PASS` too. It's also what plain `./halfwild verify` runs off a Mac. The server's tests take under a minute and the guide's about a minute: wait for them.

The guide's words are kept whole in `server/test/guide/journeys/`, so changing one fails a test. Read the difference aloud, then write them again: `cd server && HALFWILD_WRITE_JOURNEYS=1 node --no-warnings --test test/guide/journey.test.ts`.

## Updating to a newer Halfwild

Some files are the person's, and an update leaves them as they are: everything git ignores (`server/config.json`, `.env`, `data.db`, `persona.md`, `tls/`, `workspace/`, `.tools/` and the rest), `app/Brand.xcconfig` and `app/scripts/*.apns`, which setup writes their names into, and whatever they've changed to make it theirs.

- **A git clone:** `git pull`. If it stops at a file of theirs, commit theirs first, then merge the two and keep their names.
- **A copy from the start line in README.md** has no git. Unpack the newer one in an empty folder of its own and compare the two with `diff -rq`. Show them which files differ that they may have changed, then copy the rest over, and take out the ones the newer one no longer has. Two copies of a Swift file, an old and a moved one, stop the build.

Then `./halfwild`, which gets new packages and starts the server again on the new code, and `./halfwild phone` with their iPhone plugged in.

## Never

- Edit `app/Agent.xcodeproj` by hand. It's made from `app/project.yml`; change that, and `./halfwild` makes the project again.
- Commit, print or paste secrets: `server/.env`, `server/config.json` (it holds the key to their agent), `*.p8`, `server/data.db`, `server/tls/`. Git already ignores them; keep it that way.
- Run a real model turn to test something. Real turns use up the person's plan or bill their key. Tests and checks use the fake model (`HALFWILD_MODEL=fake`), which runs the real stream, cards, photos, files, memos and to-dos.
- Make the app call a model or any service other than its own server. Everything the agent knows or does goes through `server/`.
- Hard-code the app's name, bundle id or link scheme. Swift uses `Brand.name`, `Brand.appID` and `Brand.scheme`; Info.plist uses `$(BRAND_NAME)`; the values live in `app/Brand.xcconfig`.
- Push, publish or share their repo, or spend their money, without their word.
- Sign in to Claude, Codex or Antigravity for them, or read, ask for or store a sign-in or token of theirs (How Claude is connected, How Codex is connected).

## Words the code uses

The comments and names use a few house words. Each means one thing:

- **paper**: the calm background replies and cards sit on (`Theme.paper`, the `.cardSurface()` look).
- **ink**: the main text color on paper (`Theme.ink`).
- **glass**: Liquid Glass, only on controls that float over content: the composer, header buttons, the send button, menus.
- **thinking island**: while a reply is being written, the Dynamic Island grows down over the header and opens onto the person's animal, which takes off as the agent starts, answers each of its steps and settles when the reply lands. Outside the app, the turn's Live Activity takes its place (`Chat/ThinkingIsland.swift`).
- **animal**: one of the eight pixel art animals the island can open onto, and the one at home in a new thread, named once each in `World/IslandAnimal.swift`. The person picks theirs in Settings, Animal (`Threads/AnimalPage.swift`). The app's own, which a new phone starts with, is `IslandAnimal.own` there, and the welcome's is `WelcomeSim`. Both are the wren.
- **the welcome**: the first screens, from the wren on its twig to the agent's first words in the thread (`App/Welcome.swift`).
- **talk scene**: the message bar while the person talks, for a message or a voice memo: their animal crosses it and their voice is part of its world (`Talk/TalkBar.swift`). All eight have one.
- **home**, for an animal: the place it lives, a window in a new thread before its first message (`World/AnimalHome.swift`): the wren's wood, the wolf's snow. It rests there, in the hour's light. (A **home thread** is something else, below.)
- **the world**: the small Metal-drawn mountains under the sky, in the turn's Live Activity (`app/Agent/World/`).
- **the sky**: follows the real sun and moon where the phone has a place, the clock alone without one (`Chat/Almanac.swift` does the math).
- **home thread**: the main conversation, thread id `messages`, kind `home`; the app opens on it.
- **work thread**: any other thread (kind `work`).
- **practice data**: the built-in pretend threads and to-dos the app shows with no server (`./halfwild sim`), in `app/Agent/Fixtures/` and the `Fixture*.swift` files.
- **brain**: the app's name for the person's server; `BrainClient.swift` lists every call the app makes to it.
- **outbox**: messages and to-do changes the app holds while the server can't be reached, sent once it can (`App/Offline.swift`).
- **status trail**: the quiet line under a reply saying what the agent did and how long it took, which opens to show each step (`StatusTrail` in `Chat/MessageList.swift`).
- **card**: a small piece of interface the server sends with a reply: checklist, choice, link, place, decision, reminder and the rest (CONTRACT.md, Cards).

## Map

- `halfwild`: the one command. `SETUP.md`: the steps for a person. `CONTRACT.md`: every call between the app and the server, and what the starter answers.
- `app/Brand.xcconfig`: the app's name, bundle prefix, team, link scheme and push switch.
- `app/project.yml`: the Xcode project, as text.
- `app/Agent/Brain/`: how the app reaches the server. `BrainClient.swift` lists every call, `LiveBrainClient.swift` makes them, `Features.swift` reads which features the server has, and the `Fixture*` files are practice data.
- `app/Agent/Theme/Theme.swift`: every color, font, size, radius and motion value.
- `app/Agent/Chat/`, `Threads/`, `Cards/`, `Talk/`, `Attach/`, `Markdown/`: the screens. A thread and its composer, the threads panel and to-dos, the cards in a reply, talk and voice memos, photos and files, and how replies are set.
- `app/Agent/World/`: what's drawn by Metal shaders. The mountains under the sky (`World.swift`, `WorldPeaks.metal`), and the thinking island's animals: `IslandAnimal.swift` lists them, each has a simulation (`IslandPixel<Name>Sim.swift`) and a shader that holds its drawings (`IslandPixel<Name>.metal`), `IslandSimulation.swift` steps whichever is picked, and `IslandScene.swift` puts it in the island. `AnimalHome.swift` puts the same animal in a new thread, and `AnimalHome.metal` paints the place behind it. `TalkRenderer.swift` draws it in the message bar while the person talks, for `Talk/TalkStage.swift`, which has the clock, and `TalkTrail.swift` keeps the voice where it was said. Credits are in `CREDITS.md` there.
- `app/Agent/App/`: the app's model, the welcome and pairing, pushes, notification actions, the turn's Live Activity and the offline outbox.
- `app/AgentWidgets/`, `AgentShare/`, `AgentNotificationService/`, `AgentVoiceNotification/`: the Live Activities, the share sheet and the two notification extensions. `app/AgentTests/`: the app's tests. `app/scripts/`: sample pushes to try on the simulator. Run `./halfwild sim -demoNotifications YES` once and tap Allow, or iOS refuses them, then `xcrun simctl push <simulator> <app id> app/scripts/reply-push.apns`. The app id is `BRAND_BUNDLE_PREFIX` with `.agent` after it.
- `server/server.ts`: the routes, with `http.ts` for what they share. `connect.ts` a phone's first minute and `./halfwild`'s own calls, `phones.ts` one time codes and a token for each phone, `store.ts` the SQLite store and search, `turn.ts` one message in and one reply out, `cards.ts` the cards a model may write, `names.ts` how a new thread names itself, `media.ts` photos, files and audio, `todos.ts` to-dos and their pings, `zone.ts` the clock where the person is, `activities.ts` and `apns.ts` Live Activities and pushes, `log.ts` the log with keys taken out, `temp.ts` temporary folders that go away again, `code.ts` the marks that tell `./halfwild` a running server, or an app it built, is from before an update, `setup.ts` and `pair.ts` what `./halfwild setup` and `./halfwild pair` call, `push.ts` the test push (`./halfwild push`, SETUP.md, Notifications), and `doctor.ts` the server's own check for a computer without `./halfwild` (`npm run doctor`; `./halfwild doctor` is written in the `halfwild` script itself). `server/persona.md` is the agent's voice, written by `./halfwild setup` and read fresh on every message; git ignores it, and `persona.example.md` shows its shape. `server/test/`: the server's tests.
- `server/guide/`: `./halfwild` itself, once there's a Node to run it. `main.ts` says what order things go in and has the small commands, `agent-steps.ts` is who answers, their key and one real reply, `phone-steps.ts` Apple's tools, the address and the app. `front.ts` is how it talks: to a person (`screen.ts`, with the animal in `animals/`) or to you, as JSON. `a-folder.ts` reads what a folder starts without running anything, `plan.ts` says what's wrong with Claude Code or Codex and what to type, `switching.ts` holds a new agent until it has answered, `our-server.ts` starts and asks the server, `jobs.ts` keeps downloads and builds going, `this-mac.ts` asks what's true, `files.ts` writes the settings, and `words.ts` has the product's name and how lines are set. `server/test/guide/` runs all of it on a pretend Mac.
- `server/agents/`: who answers. `agent.ts` says what an agent is, `index.ts` picks the one in `config.json`, `fake.ts` is the free practice one, and `claude/` is Claude: `plan.ts` on the person's plan, `claude.ts` with a key and the only packages of its own (How Claude is connected). `codex.ts` is the person's own Codex, on their ChatGPT plan or a key (How Codex is connected), and `codex-read.ts` what it reads its folder with when it may only look. `antigravity.ts` is Antigravity and `api.ts` a model called with a key. The rest is shared: `words.ts` every error sentence and status line, `prompt.ts`, `tool-server.ts` Halfwild's tools over MCP, `rpc.ts` and `sse.ts` for talking to a program or an API, `env.ts` and `folder.ts` what a program is given and where it may run, `state.ts` the free check in health. Every agent passes `server/test/agents/suite.ts`.

## What the starter server does

It answers the core (health, threads, messages, the send stream, cards, Stop, devices, the reply push), plus threads that name themselves, rename, pin, archive and unread, branching a thread from a message, search, to-dos, photos, files and voice memos, and with Apple's push key, to-do pings and the turn's Live Activity. `GET health` lists these as `features`, and the app shows a feature only when it's listed. Not in the starter: pictures in a reply, the other message actions (tapbacks, moving, follow-ups), or the server's own voice for talk (`speech`; the phone reads replies aloud instead). `CONTRACT.md` marks each section, and its "Add a feature" part suggests that order. To add one, build that section into `server/`, add its name to `features`, then `./halfwild verify`.

Practice data shows more than the starter sends (link, place and decision cards, pictures in a reply, thread cards). SETUP.md's "Practice data or your server" table lists the difference, so the person isn't surprised when pairing makes something disappear.

## Add a card type

A card is a small piece of interface the server sends under a reply. A new kind touches these, in this order. Name the files to the person before you edit.

1. `server/cards.ts`, in two places: `CARD_RULES`, the prompt that teaches the model its cards (add the new type's JSON and one line on when to send it, written like the `checklist` and `choice` examples there), and `MODEL_CARDS`, which reads the type's fields and keeps nothing else. A type that isn't in `MODEL_CARDS`, or a block that isn't valid JSON, is dropped with a line in the server's log. Never let a type with a web address in from the model's words: the app fetches some of them by itself, and a page the agent read could use that to send private words out. A card like that comes from a tool instead, the way `todos.ts` sends its own.
2. `server/agents/fake.ts`, `fakeReply`: a trigger word that appends the card as a fenced `card` block, beside the `list` and `choice` ones, so it can be tried for free. Add the word to the list at the top of the file. Then add the type to the test in `server/test/turns.test.ts` that says only a checklist and a choice are taken, and run `./halfwild verify --server`.
3. `app/Agent/Brain/Card.swift`, in four places:
   - a `struct` for its fields, and a `case` for it in `enum Card`;
   - any new field name in the `Key` enum;
   - a `case "<type>":` in the `switch` in `Card.parse`, which reads the fields and returns `nil` when a required one is missing or not valid;
   - a `case` in the `switch` in `encode(to:)`, which writes the fields back (the app stores cards and reads them again).
4. `app/Agent/Cards/CardViews.swift`: a `case` in `CardView`'s `switch`, and the view. Copy `ChecklistCard` (things to tap inside the card) or `PlaceCard` (the whole card is one button) and change only what it needs.
5. `app/Agent/Brain/FixtureScripts.swift`: a script that sends the card, and the words that call for it in the list at the top, so plain `./halfwild sim` shows it too. The `packing` script sends a checklist.
6. The documents that name the cards: in `CONTRACT.md`, Cards, a row in the table and the type in the two paragraphs above it ("In the starter server" and "Only `checklist` and `choice`"), and in `SETUP.md` the table under Practice data or your server.

Then `./halfwild verify`, restart the server on the fake model (`HALFWILD_MODEL=fake ./halfwild server`, since only the fake model knows the trigger word and a real turn costs them), `./halfwild sim --live`, and send the trigger word. The compiler catches a missing case in `encode(to:)` and `CardView`, since those switches cover every case. It can't catch one missing from `Card.parse`, which ends in `default: return nil`.

The app already draws `link`, `place` and `decision`. They can carry web addresses, so send them from a tool in `server/`, never from the model's words.

**A card that never shows.** The app drops a card whose type `Card.parse` doesn't know, or whose required field is missing, and logs one line for it in the category `cards`: `Dropped a card of type "<type>": Card.parse has no case for that type, or a required field is missing or not valid`. On the simulator, watch for it with `xcrun simctl spawn booted log stream --predicate 'category == "cards"'`, or in Xcode's console, or in Console.app filtered to the category `cards`. A stored message's dropped card logs again each time the app loads it. No line at all means the card never reached the app: look for `Dropped a card` in the server's log, then check the trigger word in `agents/fake.ts`.

## Add an agent

An agent is whoever answers: Claude, Codex, a model called with a key, or one of the person's own. Each is one module in `server/agents/` that turns one message into words. The app needs no change, since it shows whatever name the agent has. Name the files to the person before you edit.

1. `server/config.ts`: the new id in `AGENTS`, and any setting it needs in `AgentSettings`.
2. `server/agents/<id>.ts`: a function that takes those settings and returns an `Agent`. Read `agent.ts` first: it says what each part answers. `check` is always free, never a model turn. `run` yields the words as they come. Say what went wrong with `AgentError` and a code from its list, and listen for Stop with `onStop`. Two shapes, and what's there to build them from:
   - **A program on this Mac**: `Program` in `rpc.ts` starts it and talks to it, with only the environment `childEnv` in `env.ts` gives it. It gets Halfwild's to-do tools from the address in `turn.toolServer`. If it doesn't let go after Stop, end it with `endUnless`. `server/test/agents/example.ts` is a whole one, and the shortest there is: copy it.
   - **A model's API**: `fetch`, `sse` in `sse.ts` for the stream, and `inputSchema` and `runTool` in `tool-server.ts` for the to-do tools.

   Both take the message as text from `prompt.ts` and the status lines from `steps` in `words.ts`.
3. An agent that runs in a folder also runs in `turn.folder`, where links are already followed, and tells its program never to open `NEVER_READ` or `halfwildFolders()` (`folder.ts`). With `look` it can't change files or run commands, and the provider's key never reaches a command it runs.
4. `server/agents/index.ts`: the module in `MAKERS`, and the id in `TRIED`, `false` until it has answered on a real account.
5. `server/test/agents/<id>.test.ts` and its fixtures in `server/test/fixtures/agents/<id>/`. `example.test.ts` is the shortest one, the top of `suite.ts` lists what every agent has to pass, and the top of `play.ts` says how a fixture is written. No key, no account and no cost: `cd server && node --no-warnings --test test/agents/<id>.test.ts`.
6. The guide: whose key it takes and its line on the menu in `server/guide/choices.ts`, and the same key in `key_facts` in `halfwild`, which `./halfwild doctor` reads. A program that runs in a folder also goes in `PROGRAMS` in `guide/agent-steps.ts`, and what it starts by itself in `starts` in `guide/a-folder.ts`, since the person's yes covers only what's listed there.
7. `CONTRACT.md`, Health: the id in the `agent` table.

Then pick it in `server/config.json`, `"agent": {"id": "<id>"}`, run `./halfwild verify --server`, and restart the server. A key it needs goes in `server/.env`, which the person fills in themselves. The first real reply bills their account, so ask before you send one. A program that signs itself in, like Claude Code or Codex, is the person's to sign in to: say the command and stop (`guide/plan.ts`).

## Add an animal

Two files and one line in `app/Agent/World/` put an animal on the list: the page in Settings, the island and VoiceOver read the line. A new phone still starts with the wren, and the welcome is still the wren's, until you do Make it the app's own below. Most of the work is the drawing, so say so, and name the files to the person before you edit.

1. `IslandPixel<Name>Sim.swift`: a class that is an `IslandSimulation` (`IslandSimulation.swift` says what each part does). `step` moves it, `field` is the list of numbers it hands the shader, and `settled` is its one still picture.
2. `IslandPixel<Name>.metal`: its drawings and its shader, which takes the same arguments as the others.
3. `IslandAnimal.swift`: a line in `all` with its id, name, what it shows in a few words, simulation, shader and `home`. The id is what's stored, so it never changes. `home` is its place in a new thread, and how it sits there. An `AnimalPlace` that's already painted will do to start.
4. `app/AgentTests/IslandTests.swift`: the id in `aStoredIDFindsItsAnimal`. The other tests run every animal by themselves, and check that its shader is there.

Keep to these:

- The frame is about 153 by 69 art pixels (`init` gets its size), one flat color each. The real island covers the top 29 rows and the black eases off over the next 8, so the animal lives in the lower half.
- It comes in when the turn opens, does one act for each step, and the answer can come at any moment. The island folds 3 seconds after it, so the ending is done by then.
- `field` always has the same length and only finite numbers. Nothing is random: the same turn always looks the same.
- `settled` is lit and at rest, like the ending. It stands for the animal with Reduce Motion, and on the page while another one has its turn.
- The colors come from the hour's sky (`wk_look` in `WorldKit.h`).
- One clear pixel stays round the animal, so nothing behind it joins its outline.
- In a new thread the shader draws the animal alone. When `place.w` is over 1.5, give back clear where it would be black, and leave out what only belongs in the island, like the dark round it.
- `field` holds 16,384 numbers at most, which is room for one a pixel. That's the cheap way to paint a scene: the simulation writes a code for each pixel, and the shader looks up its color.

How they're drawn is written in the files themselves. Start with the wolf, and skip its numbers: the comment at the top of `IslandPixelWolfSim.swift`, then `IslandPixelWolf.metal` from `END WOLF WORLD ART` down. The top of each shader says what its drawings' codes mean: a pixel holds what it asks of the light (an edge facing up, the coat, a far leg), and the shader gives it the hour's color. The top of each simulation says how it moves: a run of drawn frames with how long each is held, and a world that slides by whole pixels, so no paw slips. The scripts that made the drawings aren't in this repo. Write a small one of your own that turns drawings into those codes, and look at every frame at its real size. `wk_drawn` in `WorldKit.h` reads a drawing packed as runs, and `IslandPixelCrow.metal` uses it. Keep your script in `app/scripts/`, so the next change doesn't start from nothing.

**A place of its own.** A case in `AnimalPlace` (`AnimalHome.swift`), and a function for it in `AnimalHome.metal` with its line in `hm_place`. It paints back to front, and measures everything from the animal, so it holds in a tall window and in the low one over the keyboard. In `everyAnimalFitsItsHome` in the tests, each animal has a place of its own: change that line if two share one. Look at it with `./halfwild sim -islandAnimal <id> -demoNewThread YES`, by day and at night.

**In the message bar.** While someone talks, the bar turns into their animal's scene with their voice in it (`Talk/TalkBar.swift`). An animal that hasn't been given one has its voice in lines instead, so this part can wait. It's the same simulation and the same shader, in a frame as tall as the island's and as wide as the bar:

- The simulation is a `TalkSimulation` (`IslandSimulation.swift`). `init(talkingIn:)` starts it off the left edge. `talk` has how loud the person is, 0 to 1, and `leaving` once they've stopped: it's off the right edge within `TalkCrossing.gone`. While `talk` is nil nothing changes, so the island stays as it was.
- The voice is something of the animal's own world that it leaves behind it, drawn in the hour's colors: the wren's is the ribbon it flies on. Each moment keeps its place in the world and goes off to the left with it: `TalkTrail` does that part, `lay` as the animal passes a column and `soft` to read it back. Silence leaves it calm, and scenery never grows or appears with the voice.
- For the one most like yours, read the dolphin (it swims or flies) or the lion (it has paws on the ground). One on the ground asks for a few rows with `lift`, so the bar's edge doesn't cut its paws, and runs in and out on quicker steps, so they never slip.
- The world goes past at one speed, so a word is as long whenever it's said.
- The words are over the top of the scene, so the animal and its voice stay in the lower half here too. The loudest voice leaves the bottom 3 rows clear, or the bar's edge cuts it off.
- `still(talkingIn:voice:)` is the picture with Reduce Motion.
- `TALK_SCENE(<shader>Talk, <shader>)` is the last line of its `.metal`, with `#include "TalkKit.h"` at the top. It draws the field without SwiftUI, so there's no limit of 16,384 numbers here.

`AgentTests/TalkSceneTests.swift` runs every animal that has one by itself. Look at it with `./halfwild sim -islandAnimal <id> -demoTalkLong`, and `-demoMemo` for a voice memo. Add `-demoTalkFor 5` and it stops by itself after 5 seconds, to watch the bar change back.

To see the animal at work: `./halfwild sim -islandAnimal <id> -fixtureSpeed 4 -demoSend "plan my day"`, then again with `-worldSky night`. For the page, `./halfwild sim -demoThreads YES -demoAnimal YES`. Each look is a build of the app, about half a minute. For drawing, a small Mac program of your own is faster: the simulations need no SwiftUI, and a compute kernel can call the shader once `[[ stitchable ]]` is taken off a copy of it. Compile that with `TOOLCHAINS=Metal xcrun metal`, since plain `xcrun metal` says the Metal toolchain is missing when it isn't. Then `./halfwild verify`.

**Make it the app's own.** Three places, and each works without the others:

- `IslandAnimal.own`, in `IslandAnimal.swift`: the one a new phone starts with. Any animal on the list will do.
- `WelcomeSim`, at the top of the same file: the one in the welcome. Its simulation has to be a `WelcomeSimulation`, and the app won't build until it is. `IslandSimulation.swift` lists what that takes and what each part is for, and the wren is the example. See it with `./halfwild sim -demoWelcome happy -demoWelcomeAuto YES`, and once more with Reduce Motion on.
- `CHOSEN`, in `server/guide/animals/animal.ts`: the one at the top of `./halfwild` in the terminal, a picture of its own. The top of that file says how to draw another.

## Make it all yours

For someone who wants the whole thing under their agent's name. Ask for the name, what it's like and its colors first, then go in this order. SETUP.md, Make it yours, has the detail on each.

1. **Name.** `./halfwild setup --name Robin --you Sam`, with the person's own first name. It sets the app, the links, the server, `persona.md` and the sample pushes.
2. **Voice.** `server/persona.md`. Nothing free can read it back to you: practice replies never look at it, and a real reply uses their plan or bills their key, so ask first.
3. **Colors and symbol.** `Palette` and `agentSymbol` in `app/Agent/Theme/Theme.swift`.
4. **Icon.** Their picture over `app/Agent/AppIcon.icon/Assets/World.png`.
5. **Animal.** One of the eight is one word, `IslandAnimal.own`. The welcome and the terminal keep the wren until you draw them another (Add an animal).
6. **The guide's own name.** `./halfwild` calls itself Halfwild until the agent has a name. To change that, set `PRODUCT` in `server/guide/words.ts` and write the journeys again (After every change).
7. **README.md.** Its title and its pictures in `docs/images/`. The four screens are taken with `./halfwild sim` and `xcrun simctl io <simulator> screenshot`. `animals.webp` shows seven of the eight animals as they are (the corgi came later), so it can stay until you draw another.

Then look for the old name where people would read it:

```
git grep -nw Halfwild -- app server halfwild ':!server/test' ':!app/AgentTests' ':!*.md' | grep -vE ':[0-9]+: *(//|/?\*|#)'
```

What's left after that is a few of the server's sentences about itself and its limits. The command stays `./halfwild`, and so do the code's comments. Look at the app in light and dark, go through the welcome once, and run `./halfwild verify`.

## Design rules

These keep the app looking like one app.

- Icons are SF Symbols: `Image(systemName:)` and `Label(_, systemImage:)`. Never the "sparkles" symbol. Mark decorative ones hidden from VoiceOver.
- Every color, size, radius and duration comes from `Theme`. Views never hard-code a color or a hex. If a value is missing, ask before adding one.
- One sky. The world and the animals are lit by the real sun and moon where the phone has a place (the clock alone without one). Their colors live in `app/Agent/World/` and stay as they are: the sky doesn't take the palette, and the app has no theme switcher or second look to pick from. Recoloring the palette in `Theme.swift` is welcome; it's one of the ways a person makes the app theirs (SETUP.md, Make it yours).
- Glass is for controls that float: the composer, header buttons, the send button, menus. Content sits on paper with `.cardSurface()`. Never glass on glass, never a card inside a sheet, never `.background()` before `.glassEffect()`.
- The agent speaks in prose on the paper; the person speaks in bubbles on the right.
- One primary action per card. Anything else is a quiet footer word.
- Plain labels: buttons are verbs (Add, Done, Undo), sections are nouns, sentence case, no em dashes.
- Motion settles: `Theme.spring` for state changes, `Theme.content` for fades, nothing that loops for attention. With Reduce Motion on, everything snaps.
- Tap targets are at least 44 by 44 points.
- A new screen copies the existing screen it's most like and changes only what it needs.
- Before a screen is done, look at it in light and dark, at the largest text size, and with VoiceOver.

## Known errors

| Error | Fix |
|---|---|
| Claude Code or Codex is missing, too old, signed out, run out or billed | How Claude is connected and How Codex is connected have each one and its fix |
| Claude works in their Terminal, and the phone says it isn't on the Mac | The server starts at login with a short PATH. It looks in PATH, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and `~/.claude/local`. For anywhere else, put the full path in `server/config.json`, as `"command"` under `"agent"`, then `./halfwild server --stop` and `./halfwild` |
| Missing Metal Toolchain | `xcodebuild -downloadComponent MetalToolchain` |
| `xcodebuild` or `xcrun` says it "requires Xcode, but active developer directory" is the Command Line Tools | `./halfwild` finds Xcode by itself. For a command of your own, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front |
| `xcrun metal` says the Metal toolchain is missing, and `./halfwild doctor` says it's here | `TOOLCHAINS=Metal xcrun metal` |
| The simulator shows another copy's animal, pairing or settings | Every copy of this repo is `com.example.agent` until it's given a prefix, so one replaces another and keeps what was there. `xcrun simctl uninstall <simulator> com.example.agent`, then `./halfwild sim`. To keep both, set `BRAND_BUNDLE_PREFIX` in this copy's `app/Brand.xcconfig` |
| No iOS 27 simulator | `xcodebuild -downloadPlatform iOS` |
| "No Accounts" from `./halfwild phone` | They sign in under Xcode, Settings, Apple Accounts; if it persists, they open `app/Agent.xcodeproj`, pick the iPhone and press Command-R once |
| Push capability with a free team | `./halfwild phone --free` |
| Bundle id taken | `./halfwild phone --prefix com.theirname.something` |
| "That isn't a Halfwild link" | `./halfwild pair` makes a new one |
| "This code has run out", or `./halfwild pair` says the server isn't running | A code lasts 10 minutes, works once, and the running server makes it: `./halfwild`, then `./halfwild pair` |
| Doctor or the server's log: `"dailyReplies"` isn't a whole number | Set it to one in `server/config.json`, like `"dailyReplies": 50`. Until then the limit is 200 replies a day |
| The app crashed on their iPhone | The app sends no crash reports. Plug the phone in and read its logs in Xcode: Window, Devices and Simulators, the iPhone, then its device logs |
| Certificate expired or not trusted | `./halfwild setup`, then `./halfwild sim --live` |
| The simulator stays on practice data | `./halfwild sim --live` resets the app's choice and pairs |
| "The server doesn't know this phone" on the simulator | The app's token was let go. `./halfwild pair --sim` pairs it again |
| "Another copy of the server is already running on port 8787" | One is up already, in another tab or in the background. Use it, or ask before stopping it: Control-C in its tab, or `./halfwild server --stop` |
| Doctor: "The app on the simulator is paired with" an old address | `./halfwild sim --live`, then they tap Connect when the app asks about another Mac |
| Doctor: "Something is running on port 8787, but it doesn't answer the way config.json says", or "The server that's running uses" another model | The server started before setup changed something. `./halfwild` starts it again |
| Doctor: "The server that's running is from before the code here changed" | An update, or a change of yours under `server/`. `./halfwild` starts it again on the new code |
| `./halfwild pair`: "This code works only on the simulator on this Mac" | The address is still `localhost`. `./halfwild --iphone yes` makes an address the phone can reach |
| `./halfwild server --background` stops on HALFWILD_MODEL | The background server reads `config.json` only: unset `HALFWILD_MODEL`, or `./halfwild setup --model <the one they want>` |
| `./halfwild push` says "Push isn't set up yet" | `./halfwild setup --apns <path to the .p8 file>` (SETUP.md, Notifications), then restart the server |
