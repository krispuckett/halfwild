# Setup

The line in the README walks you through all of this. Come here if you get stuck or want to change something.

You can also open this folder in your coding agent, like Claude Code, Codex, or Antigravity, and say “help me get Halfwild on my phone.” It does what it can and tells you when it needs you.

## Start

Open Terminal (press Command-Space and type `Terminal`), paste the line under Start in the [README](README.md), and answer what it asks. If you close the window or restart your Mac, this picks up where you left off:

```
~/halfwild/halfwild
```

For every other command on this page, type `cd ~/halfwild` and press Return first. Then `./halfwild` works. If you put the folder somewhere else, use that path.

You’ll have to do a few things yourself:

1. **Xcode.** Get it from the App Store, agree to the license, and sign in with your Apple Account. It’s the longest download, so it starts first.
2. **Your agent.** Pick who answers. For Claude or Codex on your plan, get the program on your Mac and sign in to it first. For a key, setup opens the page where you make one. For a model on your Mac, have its app open.
3. **Tailscale.** Sign in with the same account on your Mac and your phone. It lets your phone reach your Mac from anywhere, and nobody else can.
4. **Your iPhone.** Plug it in, trust the Mac, and turn on Developer Mode. Your phone restarts once.

## Who can answer

You pick one during setup, and `./halfwild agent` changes it later. I’ve only tested Claude on a paid plan and the practice replies. The rest is built, but nobody has tried it on a real account yet, so setup marks it “untested.”

| | What you need | Who pays |
|---|---|---|
| Claude with your plan | [Claude Code](https://code.claude.com/docs/en/setup) on your Mac, signed in with a paid plan | Your plan, within its limits |
| Codex with your ChatGPT plan (untested) | [Codex](https://learn.chatgpt.com/docs/cli) on your Mac, signed in with ChatGPT | Your plan, within its limits |
| Gemini (untested) | A key from [aistudio.google.com](https://aistudio.google.com/api-keys) | Your Google account, for each reply once billing is on |
| Your own agent in a folder | The folder, and Claude Code, Codex, or Antigravity (the last two are untested) | Your plan or key. Antigravity has its own quota |
| A model on your Mac (untested) | Ollama, LM Studio, or llama.cpp, open with a model in it | Free |
| Claude with a key (untested) | A key from [platform.claude.com](https://platform.claude.com/settings/keys) | Your Anthropic account, for each reply |
| OpenAI with a key (untested) | A key from [platform.openai.com](https://platform.openai.com/api-keys) | Your OpenAI account, for each reply |
| Practice replies | Nothing | Free |

Claude, and OpenAI with a key, can read photos and PDFs, keep your to-dos, and use the web. Codex does all of that but PDFs, and Gemini does all of it but the web. With a local model, it depends on the model.

**Using a plan.** Halfwild runs the Claude Code or Codex already on your Mac. You sign in there, and Halfwild never sees that sign-in or asks for it. Only pair your own phones, since the plan is yours. If you have credits, going past a limit can spend them.

- **Claude** needs a Pro, Max, Ultra, or Team plan. Some plans, like Pro, charge credits for every reply from a Fable model, so Halfwild won’t use Fable unless you pick it with `./halfwild setup --model`. You can see your credits at [claude.ai/settings/usage](https://claude.ai/settings/usage). Halfwild uses the Claude Agent SDK, and Anthropic’s rules for that are on [their page](https://code.claude.com/docs/en/legal-and-compliance).
- **Codex** needs a ChatGPT plan with its own limits, like Plus, Pro, or Business, and you sign in with `codex login`. It reads your own `~/.codex/AGENTS.md` and keeps these conversations in `~/.codex/sessions`, like any others. OpenAI’s rules for apps that run Codex are on [their page](https://learn.chatgpt.com/docs/app-server).

Enterprise and school plans don’t work here, since many of them bill for each reply. Both companies can change their rules.

**Gemini CLI.** Halfwild doesn’t run it. Google stopped covering it with personal plans in June 2026 and moved people to Antigravity. For Gemini, use an API key, or Antigravity in a folder.

**API keys.** You paste the key during setup, and it’s saved in `server/.env` on your Mac. A reply usually costs a few cents, or more in a long thread. Your plan doesn’t cover that, but some plans include API credit you can claim. With Claude Max or Ultra, claim it at [claude.ai/settings/billing](https://claude.ai/settings/billing) once the plan is a week old. On Team, an owner claims it at [claude.ai/admin-settings/billing](https://claude.ai/admin-settings/billing). With a paid Google AI plan, claim it in AI Studio.

**Daily limit.** Halfwild stops at 200 replies a day, and `./halfwild limit 50` changes that. When Claude works in a folder, one reply also stops after about $2 of work. Nothing else has a dollar limit on a single reply, though a very long one can get cut off.

**Google and your messages.** With a free Gemini key or Antigravity, people at Google may read what you say. Turning on billing changes that for a key. In Antigravity, open `agy`, type `/config`, and turn off Enable Telemetry.

### An agent in a folder

```
./halfwild ~/its-folder
```

It reads the folder to see whose agent it is, then asks what it can do from your phone:

- **Read only.** It can read the folder and use its tools, but it can’t change files or run commands, so skills that run scripts won’t work. Tools you’ve already allowed can still change things outside the folder, like a calendar.
- **Full.** It can also change and delete files there and run commands. Treat that as full access to your Mac account.

On a Claude or ChatGPT plan it’s always read only, because a command could read your sign-in. For full access, run `./halfwild agent`, pick the folder again, and use an API key. With Claude on a plan, tool servers stay off until you allow each one by name in `~/.claude/settings.json`, like `mcp__linear`, and the ones from plugins don’t start at all.

**Before you use Antigravity.** Google’s terms allow running it from another app, but some people have reported losing their Antigravity access after they did. If you can’t risk that, use Gemini with a key.

You’ll see every tool server and hook that starts on its own, and you’ll be asked before a tool gets one of your keys. A Claude skill or subagent with its own hooks won’t open. With a key or Antigravity, `./halfwild access` changes your choice later, and it only works on your Mac.

## Change something later

```
./halfwild              how things are, and it fixes what it can
./halfwild key          a new key for the agent that answers
./halfwild agent        another agent; your threads stay
./halfwild access       what an agent in a folder can do there
./halfwild limit 50     the most replies in a day
./halfwild phones       the phones that can talk to your agent, and removing one
./halfwild phone        the app on your iPhone again
./halfwild help         this list
```

Your phone switches once the new agent has answered on your Mac. To use Claude or OpenAI with a key, run `./halfwild agent` and type `key` or `openai`. Practice replies stay in your threads, and your agent only reads one if you reply to it or branch from it.

**Every week, with a free Apple Account.** The app stops opening after 7 days. Plug in your phone and run `./halfwild phone`. It stays paired.

**Updating.** If you cloned the repo, run `git pull`, then `./halfwild` for the server and `./halfwild phone` for the app. If you pasted the line from the README, open the folder in your coding agent and say “update Halfwild.” Your threads, settings, and names stay.

**Keeping your Mac awake.** In System Settings, open Battery, then Options (or Energy, on a Mac with no battery). Turn on “Prevent automatic sleeping” for when the display is off. A laptop also has to be plugged in with the lid open.

**Stopping it.** `./halfwild server --stop` stops the server, and it won’t start when you log in anymore. `./halfwild` starts it again for now, and `./halfwild server --background` starts it every time you log in.

## Notifications

You’ll need the Apple Developer Program, which is $99 a year. Then you’ll get a notification when a reply lands after you’ve left the app, or when a to-do is due.

If you already put the app on your phone with a free account, do this first:

- Delete the app from your phone, since the paid version can’t replace it. Your threads are safe on your Mac.
- In `app/Brand.xcconfig`, change `BRAND_PUSH = NO` to `BRAND_PUSH = YES`, and delete the team id after `BRAND_TEAM =`.
- Run `./halfwild phone`. If your Mac has both teams, it asks which one to use.

Then set up the key:

1. Go to [Keys on developer.apple.com](https://developer.apple.com/account/resources/authkeys/list). Add a key with Apple Push Notifications service and download it. Apple only lets you download it once, so keep it.
2. Type `./halfwild setup --apns` and a space, drag the file from Finder into Terminal, and press Return. It looks like this:

   ```
   ./halfwild setup --apns ~/Downloads/AuthKey_ABC123DEFG.p8
   ```

   If you renamed the file, add `--key-id` with the id from the Keys page. For TestFlight and App Store builds, add `--production`.
3. Run `./halfwild server --stop`, then `./halfwild`. You can skip this if your server starts when you log in.
4. Open the app, allow notifications, and send a test:

   ```
   ./halfwild push "Hello"
   ```

## An address of your own

If you already have a tunnel or a domain, you can use it instead of Tailscale. Point it at `http://127.0.0.1:8787` (the port is in `server/config.json`), then run:

```
./halfwild setup --host agent.example.com
./halfwild
```

If your phone was already paired, `./halfwild pair` makes a code for the new address.

It has to be HTTPS, and it has to send replies along as they’re written. Cloudflare’s quick tunnels (`trycloudflare.com`) don’t do that, so use a named one. Anyone can find the address, but the server only answers phones you’ve paired.

## Change the app

You don’t need a phone or a key for these:

```
./halfwild sim          the app on the simulator with practice data, no server
./halfwild server       starts your server in this window (Control-C stops it)
./halfwild sim --live   the app on the simulator, talking to that server
./halfwild verify       the check to run after every change
./halfwild help all     the rest
```

To get free practice replies from your own server, run `./halfwild setup --model fake`, then `./halfwild`. `./halfwild agent` switches back to a real one. The simulator can’t hear you, so `./halfwild sim --live -demoTalk` and `./halfwild sim --live -demoMemo` try out talk and voice memos with practice words.

If you want to add something, [CONTRACT.md](CONTRACT.md) lists every call between the app and the server, and which ones this server answers. Ask your coding agent to build one of those sections into `server/`. The steps for a new kind of card or another agent are in [AGENTS.md](AGENTS.md).

## Practice data or your server

`./halfwild sim` runs on made-up threads and scripted replies, so you can see everything the app can draw. Try `plan my day`, `saturday`, `pack`, `find me`, `chart my week`, or `tidy up my threads`.

Your own server does less to start with, so a few things go away once you pair your phone. You or your coding agent can add them.

| | Practice data | Your server today |
|---|---|---|
| Checklists, choices, and to-dos | Yes | Yes |
| Photos, files, voice memos, and search | Yes | Yes |
| Renaming, pinning, archiving, and branching a thread | Yes | Yes |
| Link, place, and decision cards | Yes | Not yet. `AGENTS.md`, Add a card type |
| Thread cards, when the agent starts or tidies a thread | Yes | Not yet |
| Pictures in a reply | Yes | Not yet. `CONTRACT.md`, Add a feature |
| “Heard you” and “is on it” on to-dos, “From the main thread” on messages | Yes | Not yet. Optional fields in `CONTRACT.md` |
| Tapbacks, moving messages, and follow-ups | No | Not yet. `CONTRACT.md`, Message actions |
| Spoken replies in talk | A stand-in tone | Your phone’s own voice |
| A reply’s progress on the Lock Screen | Yes | Once notifications are set up |

Practice replies on your own server know different words: `list`, `choice`, `slow`, `name this thread ...`, `remind me to ...`, `rename the ... one to ...`, and `let go of the ... one`.

## Make it yours

Your coding agent can do any of these for you. Run `./halfwild sim` afterward and look at it in light and dark.

**Name.** `./halfwild setup --name Robin` renames your agent everywhere, including the app on your Home Screen. Then `./halfwild phone` puts the renamed app on your iPhone. `--you Sam` changes your first name, and `--about "I teach fourth grade"` changes what it knows about you.

**Voice.** `server/persona.md` is how your agent talks. Edit it, and your next message uses it. Practice replies ignore it, so try it with a real agent. An agent in a folder uses its own instructions.

**Animal.** Pick one on your phone, in Settings, Animal. It’s in the Dynamic Island while your agent thinks and the app is open, and in every new thread. New phones start with the wren, and `AGENTS.md` has how to change that or draw your own.

**Colors.** `Palette` is at the bottom of `app/Agent/Theme/Theme.swift`. It has eight colors, each with a light and a dark version in red, green, and blue from 0 to 255. `paper` is the background, `ink` is the text, `accent` is the send button and checkmarks, and `bubble` is your own messages. `quiet`, `panelLine`, `panelWash`, and `quoteRule` are the softer text, lines, and washes. Keep `ink` and `quiet` readable on `paper`, `panelWash`, and `bubble`, with a contrast of at least 4.5 to 1. The sky and the light on your animal follow the real sun and moon, so they don’t change with your palette.

**Icon.** Open `app/Agent/AppIcon.icon` in Icon Composer (in Xcode: Xcode, Open Developer Tool, Icon Composer), replace the World picture, and save. You can also save a square 1024 by 1024 PNG over `app/Agent/AppIcon.icon/Assets/World.png`. Fill it to the edges, since iOS rounds the corners.

**Symbol.** `agentSymbol` in `app/Agent/Theme/Theme.swift` is the little mark beside a to-do your agent is doing itself. The starter server doesn’t send those yet, so you’ll only see it in practice data. It can be any name from Apple’s free [SF Symbols app](https://developer.apple.com/sf-symbols/).

## On Windows or Linux

You need a Mac with Xcode to build the app, but the server runs on Linux. Setup there uses Claude with an Anthropic API key, and you pay for each reply. For free practice replies, type `npm run setup -- --model fake` as the third line instead. Install Node 22.18 or newer from [nodejs.org](https://nodejs.org), then:

```
cd server
npm install
npm run setup
npm start
```

To check a change to the server, run `npm test` inside `server/`, or `./halfwild verify --server` from the repo’s folder if you have zsh.

When the app says “your Mac,” it means whatever computer runs the server. On Windows, run the server inside WSL. Nobody has tried that yet.

## When something breaks

Run `./halfwild` first. It fixes what it can and tells you what to do about the rest. `./halfwild doctor` checks everything in order. If you’re still stuck, open this folder in your coding agent and tell it what you see.

| You see | Do this |
|---|---|
| “Your Mac is asleep, or Halfwild isn’t running there” | Wake your Mac. If it’s awake, run `./halfwild`. Anything you sent goes through once it’s back |
| “Something’s wrong at your Mac’s address” | Run `./halfwild` |
| “Can’t reach your Mac” | Wake your Mac, check that Tailscale is connected on your phone, then run `./halfwild` |
| The app won’t open on your phone | In Settings, General, VPN & Device Management, tap your Apple Account, then Trust. If it’s been 7 days, run `./halfwild phone` |
| “The server doesn’t know this phone” | Run `./halfwild pair` and scan the code with your phone’s Camera |
| “Claude Code isn’t on this Mac” | [Get it](https://code.claude.com/docs/en/setup), sign in with your plan, then run `./halfwild` |
| Claude Code is “too old” | Run `claude update` (or `brew upgrade claude-code` if you got it from Homebrew), then `./halfwild` |
| Claude is signed out, its sign-in “has run out,” or it “isn’t signed in with a plan” | Run `claude auth login` and use your Claude plan, then `./halfwild` |
| “Codex isn’t on this Mac” | [Get it](https://learn.chatgpt.com/docs/cli), sign in with ChatGPT, then run `./halfwild` |
| Codex is “too old” | Run the update command `./halfwild` shows you, then `./halfwild` |
| Codex is signed out, its sign-in “has run out,” or it “isn’t signed in with a ChatGPT plan” | Run `codex login` and pick ChatGPT, then `./halfwild` |
| Codex is signed in with “a work or school plan” | Run `codex login` and use a plan of your own, like Plus or Pro, then `./halfwild` |
| “Your Claude plan doesn’t include” a model | Run `./halfwild setup --model sonnet`, then `./halfwild` |
| “Your Claude plan’s limit is used up,” or your ChatGPT plan’s | Wait until the time it gives you, or run `./halfwild agent` to pick another way to answer |
| A company “didn’t accept the key” | Run `./halfwild key` and paste a new one |
| Your account “is out of credit” | Add credit on the page it names, then send your message again |
| “The build failed” | Run `./halfwild` once more. If it fails again, open this folder in your coding agent and say “the build failed” |
| “No Accounts,” or a signing error | Sign in under Xcode, Settings, Apple Accounts. If it comes back, open `app/Agent.xcodeproj`, pick your iPhone at the top, and press Command-R once |
| “Another copy of the server is already running” | Use that one, or stop it with `./halfwild server --stop` |
| The simulator can’t reach the server | Run `./halfwild server` in another Terminal tab, then `./halfwild sim --live` |
| The simulator’s app is paired with an old address | Run `./halfwild sim --live`, then tap Connect when the app asks about another Mac |

The server’s log is in `server/logs/server.log`, with your keys taken out. If you started it with `./halfwild server`, it prints in that Terminal window instead.
