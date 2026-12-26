# Halfwild

Halfwild is open source, and it lets you connect the agent of your choice to a beautiful iOS app.

<p align="center">
  <img src="docs/images/animals.webp" width="540" alt="The Dynamic Island opens onto seven of the eight pixel art animals in turn: a wren, a whale, a crow, a lion, a dolphin, a bat and a wolf">
</p>

It’s free, and it comes as is. I’ll push updates here and there, but I don’t offer support for it. Your coding agent can help you make your own version.

<p>
  <img src="docs/images/new-thread.png" width="23%" alt="A new thread: a wren on its twig in a wood, lit by the hour, with three starters below it">
  <img src="docs/images/reply.png" width="23%" alt="A reply in a thread with a choice card: three buttons, and a tap sends one as the next message">
  <img src="docs/images/checklist.png" width="23%" alt="A checklist card in a thread">
  <img src="docs/images/threads.png" width="23%" alt="The threads panel with pinned and recent threads">
</p>

You talk to your agent in threads, one for each thing you’re working on. Tell it your reminders, your to-dos, anything in your head, and it keeps the list. It can plan your day and look at photos, and you can talk to it hands-free once you turn that on in Settings. There are eight pixel art animals to pick from, and yours moves around the Dynamic Island while you’re in the app waiting on an answer.

More at [krispuckett.com/halfwild](https://www.krispuckett.com/halfwild).

## Start

To use your Claude or ChatGPT plan, get [Claude Code](https://code.claude.com/docs/en/setup) or [Codex](https://learn.chatgpt.com/docs/cli) on your Mac and sign in first. Then open Terminal and paste this:

```
[ -d ~/halfwild ] || { curl -fsSL https://github.com/krispuckett/halfwild/archive/refs/heads/main.tar.gz -o /tmp/halfwild.tgz && tar xzf /tmp/halfwild.tgz -C /tmp && mv /tmp/halfwild-main ~/halfwild; } && ~/halfwild/halfwild
```

It asks you one thing at a time and ends with your agent on your phone. If you close the window, run `~/halfwild/halfwild` to pick up where you left off.

You can also clone this repo to `~/halfwild`, open it in your coding agent, and say “help me get Halfwild on my phone.”

## What you need

- **A Mac.** macOS 26.6 or newer with about 20 GB free. Your agent runs on it, so it has to stay awake, and a laptop has to be plugged in with the lid open.
- **Xcode.** Free in the App Store. It’s about a 12 GB download with everything else from Apple.
- **An iPhone.** iOS 27 or newer and a cable. You can try it in the simulator first.
- **An agent.** Claude Code with a Claude plan, Codex with a ChatGPT plan, a Gemini key, a model on your Mac, or an agent you already have in a folder, which can run on Antigravity too. I’ve only tested Claude on a plan, so setup marks the others “untested.” You can also start with free practice replies. [Who can answer](SETUP.md#who-can-answer) has what each one needs and who pays.
- **A Tailscale account.** Free. It’s how your phone gets to your Mac from anywhere.
- **An Apple Account.** You can use a free one, but you won’t get notifications, and you’ll have to plug in your phone and run `~/halfwild/halfwild phone` every week to keep the app working. Apple’s developer program is $99 a year, and [notifications](SETUP.md#notifications) take a few more steps.

The rest is in [SETUP.md](SETUP.md), like how to connect an agent you already have in a folder.

## License

[MIT](LICENSE). Other people’s work is credited in [NOTICE](NOTICE).

Built by Kris Puckett. A free resource from NEUMA.
