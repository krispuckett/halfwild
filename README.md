# Halfwild

Your own AI agent, in an iPhone app you build yourself, running on a Mac you own. It answers with the Claude you already have: it runs on the Claude Agent SDK, through the Claude Code on your Mac, and uses your own Claude plan. You can also connect an API key, a model on your Mac, or the agent you already keep in a folder.

<p align="center">
  <img src="docs/images/animals.webp" width="540" alt="The Dynamic Island opens onto seven of the eight pixel art animals in turn: a wren, a whale, a crow, a lion, a dolphin, a bat and a wolf">
</p>

This is a starting point. It's free, it comes as it is, and I don't offer support for it. Your own Claude can read [AGENTS.md](AGENTS.md) and help you change anything.

<p>
  <img src="docs/images/new-thread.png" width="200" alt="A new thread: a wren on its twig in a wood, lit by the hour, with three starters below it">
  <img src="docs/images/reply.png" width="200" alt="A reply in a thread with a choice card: three buttons, and a tap sends one as the next message">
  <img src="docs/images/checklist.png" width="200" alt="A checklist card in a thread">
  <img src="docs/images/threads.png" width="200" alt="The threads panel with pinned and recent threads">
</p>

You write or talk to it in threads. Replies stream in word by word, with checklists and choices you can tap. There are to-dos, hands-free talk, voice memos, photos and files, search and the share sheet. While your agent thinks, an animal keeps you company in the Dynamic Island, and it's at home in every new thread. There are eight, and you pick yours in Settings. With the Apple Developer Program, to-dos ping at their time and a reply can reach you after you've left the app.

## Start

You'll want [Claude Code](https://code.claude.com/docs/en/setup) on the Mac first, signed in with your Claude plan. Then press Command-Space, type `Terminal` and press Return. Paste this and press Return:

```
[ -d ~/halfwild ] || { curl -fsSL https://github.com/krispuckett/halfwild/archive/refs/heads/main.tar.gz -o /tmp/halfwild.tgz && tar xzf /tmp/halfwild.tgz -C /tmp && mv /tmp/halfwild-main ~/halfwild; } && ~/halfwild/halfwild
```

It asks one thing at a time, gets what's missing, and ends when your agent has said hello on your iPhone. Close the window whenever you like: `~/halfwild/halfwild` goes on from there. Someone with git can clone the repo and run `./halfwild` in it.

- **You already have an agent in a folder:** `~/halfwild/halfwild ~/its-folder`
- **You use Claude Code or Codex:** open the `halfwild` folder in it and say "help me get Halfwild on my phone". It runs the same steps and stops where only you can tap.

> **Where this stands.** I've tested it on my own Claude plan, with an agent in a folder and without one. API keys, Codex, Antigravity and a model on your Mac are built, and nobody has tried them on a real account yet. To use one anyway: `HALFWILD_ALL_AGENTS=1 ~/halfwild/halfwild`

## What you need

- **A Mac** on macOS 26.6 or newer, with about 20 GB free. About 12 GB of that is Apple's free tools, and most of the wait is that download.
- **An iPhone** on iOS 27 or newer, and its cable. No iPhone handy? There's a pretend one on the Mac.
- **A free Tailscale account**, which lets your iPhone reach your Mac from anywhere. Setup walks you through it.
- **Claude Code, signed in with a paid Claude plan** like Pro or Max. Replies use your plan's limits, the same ones Claude itself uses. You sign in there, in Claude's own program, and Halfwild never asks for it.
- **Or a key.** Anthropic, OpenAI and Gemini keys bill each reply, usually a few cents, and a ChatGPT or Gemini subscription doesn't cover that. Practice replies and a model on your Mac are free.
- **An Apple Account.** With a free one, the app stops opening after 7 days until you plug the iPhone in and run `~/halfwild/halfwild phone`, and it can't send notifications. The Apple Developer Program ($99 a year) lifts both.

[SETUP.md](SETUP.md) has the rest: who can answer and what each one may do, notifications, making it yours, and what to do when something breaks. [CONTRACT.md](CONTRACT.md) lists every call between the app and the server.

## License

MIT, in [LICENSE](LICENSE). Other people's work in this repo, and the terms of what it talks to, are in [NOTICE](NOTICE).

Made by Kris Puckett. A free resource from NEUMA.
