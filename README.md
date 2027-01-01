<div align="center">

<img src="assets/AppIcon.png" width="112" height="112" alt="Claudock icon">

# Claudock

**Every Claude account, side by side.**<br>
A native Mac app for running several Claude accounts on one Mac: each gets its own app and stays signed in,<br>
you see how close each one is to its limits, and one shortcut reaches every Claude Code session.

[![Release](https://img.shields.io/github/v/release/Zawalid/Claudock?style=flat-square&color=B5471F&label=release)](https://github.com/Zawalid/Claudock/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/Zawalid/Claudock/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/Zawalid/Claudock/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/github/license/Zawalid/Claudock?style=flat-square)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-555555?style=flat-square)
![Swift 6](https://img.shields.io/badge/Swift-6-555555?style=flat-square)

[**Download**](https://github.com/Zawalid/Claudock/releases/latest/download/Claudock.dmg) &nbsp;·&nbsp; [Website](https://claudock.zawalid.com) &nbsp;·&nbsp; [Guide](GUIDE.md) &nbsp;·&nbsp; [Privacy](#privacy) &nbsp;·&nbsp; [Changelog](CHANGELOG.md)

<br>

<img src="assets/readme/panel.png" width="860" alt="The Claudock session panel: running Claude Code sessions from two accounts grouped by project, one of them asking a question, with the chosen session's plan and progress beside them">

<sub>Made-up projects and accounts. Claudock is not made by, endorsed by or affiliated with Anthropic.</sub>

</div>

## Why

With a work and a personal Claude account on one Mac, you sign out and back in, lose your place, and only learn about a limit when Claude tells you to stop. Claudock gives each account its own app that stays signed in, and lets you pick a Claude Code conversation up in whichever account has room.

## Install

Requires macOS 26 or later and the Claude desktop app in `/Applications`. The build is universal (Apple silicon and Intel), signed with a Developer ID and notarized by Apple.

Download [Claudock.dmg](https://github.com/Zawalid/Claudock/releases/latest/download/Claudock.dmg) and drag Claudock to Applications. Or with Homebrew:

```bash
brew trust zawalid/claudock
```

```bash
brew install --cask zawalid/claudock/claudock
```

## One shortcut for every session

Press <kbd>⌥⌘K</kbd> over any app to see what Claude Code is doing in all your accounts.

| Keys | What happens |
| --- | --- |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>K</kbd> | Every running session, the ones that need you first. Type to search older ones |
| <kbd>Tab</kbd> then a number | Answer the question a session is asking |
| <kbd>Tab</kbd>, write, <kbd>Return</kbd> | Reply without leaving the app you were in |
| <kbd>⌘</kbd> <kbd>N</kbd> | Start a session, in the account with the most room unless you pick another |
| <kbd>⌘</kbd> <kbd>K</kbd> | Open it in Terminal, read the transcript, continue it in another account, pin it |

Replies and answers go to sessions open in the Claude app and need the Accessibility permission. Permissions are still allowed or denied in Claude. [How the panel works](GUIDE.md#session-panel).

## Both accounts in your menu bar

Each account gets its own desktop app, data folder, Claude Code folder and Terminal command. Skills, agents, commands and instructions can be shared between them or kept apart. The menu bar shows their limits, which one has room and your last conversations.

<img src="assets/readme/accounts.png" width="860" alt="The Claudock window comparing two accounts, with the menu bar panel open beside it showing each account's 5 hour and weekly limits">

## See who has room

The 5 hour and weekly percentages of every account, an optional notification when one is nearly full or free again, and an estimate of which conversations used them.

<img src="assets/readme/limits.png" width="860" alt="The Limits page: one account out of usage with the time it comes back, another with room, and the conversations that used each">

## Find the conversation you meant

One list for all your accounts. The search reads what you and Claude actually wrote, not only the titles, and opens the conversation at that spot, to resume in the Claude app or Terminal. You also choose how long Claude Code keeps Terminal conversations, which it deletes after 30 days unless told otherwise.

<img src="assets/readme/search.png" width="860" alt="The Sessions page searching for a word, with the matching sentences shown under each conversation">

## Rename a project, keep what Claude knows

Claude files conversations, memory and settings under a folder's path, so a renamed folder leaves them behind. Rename it from Claudock and they come along. You can undo it, and Claudock can also find a folder you already renamed yourself.

<img src="assets/readme/rename.png" width="860" alt="The Rename folder dialog listing the conversations, memory notes and settings that come along">

## Reorganize all your folders at once

Press Reorganize folders first. Claudock notes where every folder is and copies Claude's history. Then move and rename
what you like, press Check to see where everything went, and Reconnect all. One undo takes Claude's records back. Move
the folders, do not copy them, and keep them on the same disk.

## And the rest of your setup

- **Library:** skills, agents, plugins, MCP servers and instructions in one place, which of them your conversations never use, and [Add from GitHub](GUIDE.md#add-from-github).
- **Sidebar:** your main account's sidebar folders and pins on your other accounts. For folders an account does not have yet, its Setup tab gives you a prompt that has Claude create them.
- **Safety:** a backup before every change, undo, optional daily backups and a health page.

## What it changes on your Mac

Claudock works on the files Claude keeps, so it is worth knowing which:

- the data folders of your accounts under `~/Library/Application Support`, and the Claude Code folders (`~/.claude` and one per extra account)
- a small launcher app per extra account in `~/Applications`
- `~/.zshrc`, only the block of account commands, when you ask for it
- each account's Claude Code `settings.json`, only when you switch a skill or plugin, add a plugin from GitHub or change how long conversations are kept
- a project's folder and the places Claude wrote down its path, only when you rename, reconnect or reorganize it from Claudock
- its own folder, `~/Library/Application Support/ClaudeAccounts`, with the account list, settings, backups of what it changed, and under `cache/` what it last read from your conversations (their first line, counts and token numbers, readable only by you; delete it at any time); Reorganize folders keeps its copy of Claude's history under `reorganize/`

It refuses to write into an account that is open, backs up what it replaces, and moves what it removes to the Trash. Still, this is young software: use Back up now before your first changes.

## Privacy

Claudock signs in to nothing and sends none of your files or conversations anywhere. It reads what the Claude apps and Claude Code already saved on your Mac. To keep the limit numbers current it also runs your own Claude Code with `/usage`, for each account whose Terminal command you have signed in to: when you press Refresh, when you open the menu bar panel or the Limits page, and every 15 minutes while the menu bar icon is shown or limit alerts are on (every 5 minutes when a limit is close to the level you asked to be warned at). Claude Code asks Anthropic with its own sign-in, which Claudock does not read; no model is called and no session is saved. Otherwise Claudock goes on the network only when you ask: to look for a newer version on GitHub (Check now, or the daily check in Settings), and to download a public repository when you use Add from GitHub.

## Feedback

Claudock is new and I would like to hear how it goes. If something breaks, is unclear or is missing, [open an issue](https://github.com/Zawalid/Claudock/issues/new) with what you did, what you expected, and your macOS and Claude app versions. Please do not paste conversation text or anything from your accounts.

## Build from source

Needs Xcode 26.

```bash
scripts/bundle.sh
```

This makes `build/Claudock.app`, signed ad hoc for the Mac that built it. Tests: `swift test --no-parallel`. To try the app on made-up data instead of your own, see `scripts/make-fixture.sh`. The only dependency is [Sparkle](https://github.com/sparkle-project/Sparkle), for updates.

## License

MIT, see [LICENSE](LICENSE). Made by [Walid Zakan](https://www.zawalid.com).
