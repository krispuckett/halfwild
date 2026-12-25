# Setup

One command gets you from a fresh Mac to your own agent answering on your iPhone. It asks what it needs as it goes, so you can skip this page and come back when you want to change something.

If you use Claude Code or Codex, open this folder in it and say "help me get Halfwild on my phone". It runs the same steps and stops where only you can tap.

## Start

Open Terminal, the Mac's text window for running programs: press Command-Space, type `Terminal` and press Return. Paste the line under Start in [README.md](README.md), press Return, and answer what it asks.

You don't have to finish in one go. Close the window or restart the Mac, then type this in any Terminal window:

```
~/halfwild/halfwild
```

It looks at what's done and goes on from there, and once everything works it says how things are instead. If you put the folder somewhere else, use its path there. The rest of this page writes `./halfwild`, which is the same command typed from inside the folder (`cd ~/halfwild` takes you there).

These are the parts that need you:

1. **Xcode**, Apple's free app for making apps. You click Get in the App Store, agree to its license, and sign in with your Apple Account. It's the longest download, so it starts first.
2. **Your agent.** You pick who answers. With Claude Code on this Mac and signed in with your plan, that's one Return. With an API key, you paste it: it stays hidden, and it's kept in `server/.env` on this Mac.
3. **Tailscale**, a free app that lets your iPhone reach this Mac from anywhere, and nobody else. You sign in with the same account on both.
4. **Your iPhone.** You plug it in, trust the Mac, and turn on Developer Mode, a switch Apple wants on for apps you make yourself. The iPhone restarts once.

## Who can answer

| | What you need | Who pays | What it can do |
|---|---|---|---|
| Claude, with your plan | [Claude Code](https://code.claude.com/docs/en/setup) on this Mac, signed in with a paid Claude plan | Your plan, within its limits | Photos, PDFs, to-dos, the web |
| Claude, with a key | A key from [platform.claude.com](https://platform.claude.com/settings/keys) | Your Anthropic account, for each reply | Photos, PDFs, to-dos, the web |
| OpenAI | A key from [platform.openai.com](https://platform.openai.com/api-keys) | Your OpenAI account, for each reply | Photos, PDFs, to-dos, the web |
| Gemini | A key from [aistudio.google.com](https://aistudio.google.com/api-keys) | Your Google account, for each reply once billing is on | Photos, PDFs, to-dos |
| A model on this Mac | Ollama, LM Studio or llama.cpp, open with a model in it | Nobody | What the model can do |
| Your own agent, in a folder | The folder, and Claude, Codex or Antigravity | Claude uses your plan or a key, and Codex a key, as above. Antigravity uses your Google sign-in and its own quota | Its instructions, skills and tools, as at your desk |
| Practice replies | Nothing | Nobody | Scripted answers, to see the app work |

**On your Claude plan.** Halfwild runs on the Claude Agent SDK, through the Claude Code already on your Mac. You sign in there, and Halfwild never sees that sign-in, asks for it or renews it. Anthropic's own rules for using a plan are on [their page](https://code.claude.com/docs/en/legal-and-compliance), and they can change. Replies use your plan's limits, the same ones Claude itself uses. If you've turned on usage credits, going past a limit costs money, which you can see and change at [claude.ai/settings/usage](https://claude.ai/settings/usage). Some plans, Pro for one, bill Fable models to those credits from the first reply, so Halfwild uses one only when you pick it with `./halfwild setup --model`. It's your plan, for you, so pair only your own phones. An Enterprise plan doesn't work here, since many of those bill for each reply.

**With a key.** Each reply is billed, usually a few cents, more in a long thread or for a long task. A ChatGPT or Gemini subscription doesn't cover it. Claude Max, Ultra and Team plans include some API credit: claim it at [claude.ai/settings/billing](https://claude.ai/settings/billing) once the plan is a week old. On Team, an owner claims it.

**What's been tried.** Claude with a plan has answered on a real account, with a folder and without one. Nobody has tried the others for real yet, so plain `./halfwild` offers only Claude with your plan, Claude in a folder and practice replies. `HALFWILD_ALL_AGENTS=1 ./halfwild` offers all of them, and remembers that you asked.

**What stops a surprise.** 200 replies a day at most, plan or key, which `./halfwild limit 50` changes. When Claude runs in a folder, one reply also stops after about 2 dollars of work. The others have no limit on a single reply.

**On Google's side.** With a free Gemini key, or through Antigravity, people at Google may read what you say. Turning on billing changes that for a key. For Antigravity, open `agy`, type `/config` and switch off Enable Telemetry.

### An agent in a folder

```
./halfwild ~/its-folder
```

It reads the folder's files to see whose it is, then asks what it may do there from your phone:

- **Read only.** It reads the folder and uses its tools. It can't change files or run commands, so skills that run scripts won't work. Tools you've already allowed can still change things outside the folder, like a calendar.
- **Full.** It can also change and delete files there and run commands. Treat that as full access to your Mac account.

On your Claude plan it's always read only, since a command could read your Claude sign-in. Full access needs an Anthropic API key, which `HALFWILD_ALL_AGENTS=1` offers. Tool servers also stay off on a plan until you allow each by name in your own Claude settings (`~/.claude/settings.json`, like `mcp__linear`), and a plugin's don't start at all.

That page also names every tool server and hook that starts by itself when it answers, from the folder and from your own settings. A Claude skill or subagent that carries hooks of its own doesn't open. If one of its tools needs a key, you're asked before it gets it. `./halfwild access` changes the choice later, and only on this Mac.

## Change something later

```
./halfwild              how things are, and it mends what it can
./halfwild key          a new key for the agent that answers
./halfwild agent        another agent; your threads stay
./halfwild access       what an agent in a folder may do there
./halfwild limit 50     the most replies in a day
./halfwild phones       the phones that can talk to your agent, and removing one
./halfwild phone        the app on your iPhone again
./halfwild help         this list
```

With `./halfwild agent`, the new one has to answer once on this Mac first. Your phone stays on the old one until it does. If you began with practice replies, they stay in your threads, but your agent never reads them, unless you branch from one or reply to one. It starts fresh, with a hello of its own on your phone.

`./halfwild agent` also moves Claude between your plan and a key: pick 1 for the plan, or type `key`.

**Every 7 days, with a free Apple Account.** The app stops opening after a week. Plug in your iPhone and run `./halfwild phone`. It stays connected, and there's nothing to scan.

**A newer Halfwild.** If you cloned the repo with git, run `git pull`, then `./halfwild`, which starts the server again on the new code, and `./halfwild phone` for the app. If you used the line in README.md, open this folder in Claude Code or Codex and say "update Halfwild". Your threads, settings and names stay.

**Keeping the Mac awake.** Your agent answers while the Mac is on and awake. In System Settings, Battery, Options (Energy on a Mac with no battery), turn on "Prevent automatic sleeping" for when the display is off. Leave a laptop plugged in, with its lid open.

**Stopping it.** `./halfwild server --stop` ends the server. `./halfwild` starts it for now, and `./halfwild server --background` keeps it running again, from every login.

## Notifications

With the Apple Developer Program, your agent can tell you when a reply lands after you've left the app, or when a to-do's time comes. With a free Apple Account there are no notifications: the reply waits in its thread, and the to-do in To-dos.

If you put the app on your iPhone with a free account first, delete it from the iPhone, since the paid account's can't take its place. Your threads are safe on this Mac. Then open `app/Brand.xcconfig` in a text editor, change `BRAND_PUSH = NO` to `BRAND_PUSH = YES`, delete the team id after `BRAND_TEAM =`, save, and run `./halfwild phone`. It finds your paid team, asks which one if this Mac has both, and connects the new app.

1. At [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list), under Certificates, Identifiers & Profiles, then Keys, add a key with Apple Push Notifications service and download it. Its name looks like `AuthKey_ABC123DEFG.p8`. Apple lets you download it only once, so keep it.
2. Type `./halfwild setup --apns` and a space, drag the file from Finder onto the Terminal window, and press Return:

   ```
   ./halfwild setup --apns ~/Downloads/AuthKey_ABC123DEFG.p8
   ```

   It checks the key, copies it into `server/`, and says which key, team and app id it saved. If you renamed the file, add `--key-id` with the id from the Keys page. For TestFlight and App Store builds, add `--production`.
3. If your agent starts by itself when you log in, it has the key already. If not, run `./halfwild server --stop`, then `./halfwild`.
4. Open the app on your phone, allow notifications, and send a test:

   ```
   ./halfwild push "Hello"
   ```

## An address of your own

Tailscale is the road this takes by itself. If you already have a tunnel or a domain that leads to this Mac, point it at `http://127.0.0.1:8787` (the port is in `server/config.json`), then:

```
./halfwild setup --host agent.example.com
./halfwild
```

`./halfwild` goes on once that address answers. If your iPhone was paired before, `./halfwild pair` makes a code for the new address.

It has to be HTTPS, and it has to pass on replies as they're written. Cloudflare's quick tunnels (`trycloudflare.com`) don't do that, so use a named one there. Anyone who has the address can knock. The server answers only phones you've paired.

## Change the app

These need no iPhone and no key:

```
./halfwild sim          the app on the simulator with practice data, no server
./halfwild server       starts your server in this window (Control-C stops it)
./halfwild sim --live   the app on the simulator, talking to that server
./halfwild verify       the check to run after every change
./halfwild help all     the rest
```

`./halfwild setup --model fake`, then `./halfwild`, turns on the practice replies, and `./halfwild agent` picks a real agent again. The simulator can't hear you, so talk and voice memos run there on practice words: `./halfwild sim --live -demoTalk` opens talk, and `./halfwild sim --live -demoMemo` records a memo.

## Practice data or your server

`./halfwild sim` runs on practice data: pretend threads and scripted replies built into the app, so you can see everything it knows how to draw. Your own server starts smaller. Once the app is paired, it shows only what your server sends, and a few things go quiet until you, or your coding agent, add them.

| | Practice data | Your server today |
|---|---|---|
| Replies | Scripted. Try `plan my day`, `saturday`, `pack`, `find me`, `chart my week` or `tidy up my threads` | Your agent's own. Practice replies know `list`, `choice`, `slow`, `name this thread ...`, `remind me to ...`, `rename the ... one to ...` and `let go of the ... one` |
| Checklist and choice cards | Yes | Yes |
| To-dos and their cards | Yes | Yes |
| Photos, files, voice memos, search, rename, pin and archive | Yes | Yes |
| Branching a thread from a message (hold it, then Branch) | Yes | Yes |
| Tapbacks, moving messages and follow-ups | Not shown | Not yet. `CONTRACT.md`, Message actions |
| Link, place and decision cards | Yes | Not yet. The starter asks the model only for checklists and choices (`AGENTS.md`, Add a card type) |
| Thread cards, when the agent starts or tidies a thread | Yes | Not yet |
| Pictures in a reply | Yes | Not yet. It's the first idea under Add a feature in `CONTRACT.md` |
| "Heard you" and "is on it" on to-dos, "From the main thread" on messages | Yes | Not yet. Optional fields in `CONTRACT.md` |
| Spoken replies in talk | A stand-in tone | Your phone reads replies in its own voice |
| A reply's progress on the Lock Screen while it finishes | Yes | Once notifications are set up |

## Make it yours

These are the parts made to change, and each is a small ask for your coding agent. After a change to the app, `./halfwild sim` shows the result. Look at it in light and dark.

**Name.** `./halfwild setup --name Robin` renames your agent everywhere at once: the app on your home screen, its pairing links, the server, and the name inside `persona.md`. The rest of what it knows stays. `--you Sam` changes your own first name there, and `--about "I teach fourth grade"` your line about yourself. After a new name, `./halfwild phone` puts the app on your iPhone under its new name.

**Voice.** `server/persona.md` is how your agent talks. (An agent in a folder has its own instructions there, and this file is left out.) Edit it by hand; the next message reads it. Practice data and practice replies have scripted words of their own and never read it, so you hear a new voice only from a real agent: with your server running, `./halfwild sim --live`, or your iPhone. Those replies use your plan or bill your key.

**Symbol.** `agentSymbol` in `app/Agent/Theme/Theme.swift` is your agent's mark, the name of an SF Symbol, one of Apple's built-in icons (`bird` to start). It sits beside a to-do the agent is doing itself, which practice data shows and the starter server doesn't send yet. Apple's free SF Symbols app, from [developer.apple.com/sf-symbols](https://developer.apple.com/sf-symbols/), lists every name.

**Animal.** The one in the Dynamic Island while your agent thinks and the app is open, and at home in every new thread, is yours to pick, on the phone: Settings, Animal. There are eight, and the wren is the one it starts with, and the one in the welcome. `AGENTS.md` says how to change that, and how to add another. With the app closed, the mountains take its place in the island. On an iPhone without a Dynamic Island, it lives in new threads only.

**Colors.** At the foot of the same file, `Palette` holds eight colors. Each is a pair of red, green and blue values from 0 to 255, the first for light mode and the second for dark. `paper` is the background, `ink` the text, `accent` the send button and checkmarks, `bubble` your own messages, and `quiet`, `panelLine`, `panelWash` and `quoteRule` the softer text, lines and washes. Change the numbers and look at both modes. Keep `ink` and `quiet` easy to read on `paper`, `panelWash` and `bubble`: a contrast of at least 4.5 to 1, which is what they have now.

**The sky.** The sky in a new thread, and the light on your animal, keep their own colors, whatever the palette says. There's one sky, and it follows the real sun and moon, so pick colors that sit well under it.

**Icon.** `app/Agent/AppIcon.icon` is the app's icon. Open it in Icon Composer, which comes with Xcode (in Xcode: Xcode, Open Developer Tool, Icon Composer). Replace the World picture with your own, save, then `./halfwild sim` or `./halfwild phone`. Without Icon Composer, save a square PNG, 1024 by 1024 and painted to its edges, over `app/Agent/AppIcon.icon/Assets/World.png`. iOS rounds the corners.

## On Windows or Linux

The app builds only on a Mac with Xcode, so you'll need one for that part. The server runs on Linux. Install Node 22.18 or newer: the LTS installer from [nodejs.org](https://nodejs.org). Then:

```
cd server
npm install
npm run setup
npm start
```

To check a change to the server there, run `./halfwild verify --server` from the repo's folder (it needs zsh, which most Linux systems install with their package manager), or `npm test` inside `server/`. Plain `./halfwild verify` checks only the server off a Mac anyway.

On the phone, "your Mac" means whatever computer runs the server, so "Your Mac is asleep, or Halfwild isn't running there" is about that one.

On Windows, the server should run inside WSL (Linux on Windows), though nobody has tried it yet.

## When something breaks

Run `./halfwild` first. It mends what it can, and says the one thing to do about the rest. `./halfwild doctor` checks everything in order, down to Xcode's parts. For anything else, open this folder in Claude Code or Codex and say what you see. It reads [AGENTS.md](AGENTS.md), which has how all of this works and what usually goes wrong.

| You see | Do this |
|---|---|
| "Your Mac is asleep, or Halfwild isn't running there" on the phone | Wake the Mac. If it's awake, run `./halfwild`: its window was closed. What you sent goes when it's back |
| "Something's wrong at your Mac's address" on the phone | Run `./halfwild` on the Mac |
| "Can't reach your Mac" on the phone | Wake the Mac, and open Tailscale on the iPhone to check it's connected. Then run `./halfwild` on the Mac |
| The app won't open on the iPhone | On the iPhone: Settings, General, VPN & Device Management, tap your Apple Account, then Trust. If it's been 7 days, `./halfwild phone` |
| "The server doesn't know this phone" | `./halfwild pair`, then scan the code with your iPhone's Camera |
| "Claude Code isn't on this Mac" | Get it from [Claude's own page](https://code.claude.com/docs/en/setup), sign in to it with your plan, then `./halfwild` |
| Claude Code is "too old" | In Terminal: `claude update`, or `brew upgrade claude-code` when it came from Homebrew. Then `./halfwild` |
| Claude is signed out, its sign-in "has run out", or it "isn't signed in with a plan" | In Terminal: `claude auth login`, with your Claude plan, then `./halfwild` |
| "Your Claude plan doesn't include" a model | `./halfwild setup --model sonnet`, then `./halfwild` |
| "Your Claude plan's limit is used up" | Wait for the time it gives, or `./halfwild agent` to use a key |
| "The build failed" | Run `./halfwild` to try once more. If it fails again, open this folder in Claude Code or Codex and say: the build failed |
| "No Accounts", or a signing error | Sign in under Xcode, Settings, Apple Accounts. If it stays, open `app/Agent.xcodeproj`, pick your iPhone at the top and press Command-R once |
| "Another copy of the server is already running" | One is up already. Use it, or end it with `./halfwild server --stop` |
| The simulator can't reach the server | `./halfwild server` in another Terminal tab, then `./halfwild sim --live` |
| The simulator's app is paired with an old address | `./halfwild sim --live`, then tap Connect when the app asks about another Mac |

When `./halfwild` or `./halfwild server --background` started the server, its log is `server/logs/server.log`. With `./halfwild server` it prints in that Terminal tab instead, and no file is written. Keys and tokens are taken out either way.

## What next

[CONTRACT.md](CONTRACT.md) lists every call between the app and the server, and marks what this server answers. To add something, ask your coding agent to build that section into `server/`, then run `./halfwild verify`. For a kind of card only your agent would send, or another agent to answer, [AGENTS.md](AGENTS.md) has the steps.
