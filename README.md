<img src="brand/icon/app-icon-1024.png" width="128" alt="">

# Meldryn

A fast, native Mac app for working with Claude, GPT and Grok in one chat.

Meldryn runs on your Mac and uses your existing subscriptions through Claude Code, Codex and Grok Build.

![Three models working through a plan in one chat](docs/meldryn.png)

## Features

- Chat with one model, or invite several into the same chat with roles: Lead, Builder and Reviewer
- Ask for something bigger and the Lead proposes a plan; each step goes to the model that owns it, and you get one report at the end
- Tag a model with `@` to ask it directly
- Have another model review a change, then send back the findings you pick
- A checkpoint before each agent turn, so you can put your files back; or try another approach in its own git worktree
- A browser and terminal beside each chat, shared by you and the models
- Scheduled tasks, and check-ins that speak up only when something is new
- Shared memory across models
- [Share a read-only snapshot of a chat](share/README.md) with anyone who has the link
- Math, diagrams and clickable file paths in replies
- See what's left on each plan, as each tool reports it
- Tells you when an update is out, and installs it from inside the app
- Light and dark mode

## Install

You need a Mac on macOS 14 (Sonoma) or later, and at least one of [Claude Code](https://docs.anthropic.com/claude-code), [Codex](https://github.com/openai/codex) or Grok Build, signed in once in Terminal.

1. Download `Meldryn-….zip` from the [latest release](https://github.com/pyrodinger/meldryn/releases/latest) and open it to unzip.
2. Move Meldryn to Applications.
3. Open it. The app isn't notarized by Apple, so macOS stops it the first time. Go to System Settings › Privacy & Security, scroll down and click **Open Anyway**. You only do this once.

## Updates

Meldryn checks for a new version about once an hour while it’s open. When a notice appears at the bottom of the sidebar, click **Update**, then **Restart**. Your chats are kept.

Every update is signed, and the app refuses one that doesn't match. To check yourself, choose Meldryn › Check for Updates. To turn automatic checks off, go to Settings › Updates.

## Your data

Meldryn saves chats locally in `~/Library/Application Support/Harness`. Messages and relevant context go to the models through their own tools, under the accounts you signed in with. Update checks contact GitHub.

**Share chat** lets you review the text before you create a link. Anyone with the link can read that snapshot in a browser. Later messages stay private. You can stop sharing from the same chat.

Crash reporting starts **on** and usage sharing starts **off**. You can change either in **Settings › Privacy**. Feedback goes to Meldryn only when you click **Send**. These optional reports use PostHog EU. [See what each report includes](docs/privacy.md).

## Build it yourself

The Swift toolchain from the Command Line Tools is enough; Xcode isn't needed.

```bash
git clone https://github.com/pyrodinger/meldryn.git
cd meldryn/app
./scripts/build-app.sh
open build/Meldryn.app
```

Run the checks with `./scripts/parity.sh`. They send no messages. Adding `--spend` also runs the ones that message the real models, which uses your plans.

`./scripts/bench.sh` compares Meldryn with each model's own command-line tool on the same tasks. It sends nothing without `--spend`, and stops once a plan has used `--cap` more points.

## Status

Early version. Expect rough edges.

## License

MIT. See [LICENSE](LICENSE).

Meldryn includes [Geist and Geist Mono](https://github.com/vercel/geist-font) (OFL), [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT), [KaTeX](https://katex.org) (MIT), [Mermaid](https://mermaid.js.org) (MIT), and logos from [Simple Icons](https://simpleicons.org) (CC0) and [LobeHub Icons](https://github.com/lobehub/lobe-icons) (MIT). Their licenses are in `app/Resources`.

Meldryn is an independent project. It isn't affiliated with or endorsed by Anthropic, OpenAI or xAI. All logos and names are trademarks of their owners.
