# Claudock

<img src="assets/AppIcon.png" width="140" alt="Claudock icon">

A native Mac app for running several Claude desktop accounts side by side. It keeps their Claude Code conversations and sidebar layout in step, gives each extra account its own app and Terminal command, shows how close each one is to its limits, and lets you pick a conversation up in whichever account has room.

Claudock is not made by, endorsed by or affiliated with Anthropic. Claude is Anthropic's product and name.

Requires macOS 26 and the Claude desktop app in `/Applications`.

## Install

Download `Claudock.dmg` from the [latest release](https://github.com/Zawalid/Claudock/releases/latest) and drag Claudock to Applications. It is signed with a Developer ID and notarized by Apple.

With Homebrew:

```bash
brew trust zawalid/claudock
```

```bash
brew install --cask zawalid/claudock/claudock
```

## What it does

- **Accounts:** adds, renames and removes accounts, each with its own desktop app, data folder, Claude Code folder and command. Skills, agents, commands and instructions can be shared between them or kept apart.
- **Conversations and projects:** one list across accounts, with the transcript, and Resume in the desktop app or Terminal. The search also looks through what you and Claude wrote, shows the sentences, and opens the conversation at that spot. Rename a project's folder and its conversations, memory and settings follow the new name.
- **Limits:** the 5 hour and weekly percentages of every account, in the window, in the menu bar and as optional notifications, with an estimate of which conversations used them.
- **Running sessions:** a panel on ⌥⌘K, from any app, with what each session is doing and which one is waiting for you.
- **Library:** skills, agents, plugins, MCP servers and instructions in one place, and which of them your conversations never use.
- **Safety:** backups before every change, undo, optional daily backups, and a health page. You choose how long Claude Code keeps Terminal conversations, which it deletes after 30 days unless told otherwise.

## What it changes on your Mac

Claudock works on the files Claude keeps, so it is worth knowing which:

- the data folders of your accounts under `~/Library/Application Support`, and the Claude Code folders (`~/.claude` and one per extra account)
- a small launcher app per extra account in `~/Applications`
- `~/.zshrc`, only the block of account commands, when you ask for it
- each account's Claude Code `settings.json`, only when you switch a skill or plugin, add a plugin from GitHub or change how long conversations are kept
- a project's folder and the places Claude wrote down its path, only when you rename it from Claudock
- its own folder, `~/Library/Application Support/ClaudeAccounts`, with the account list, settings, backups of what it changed, and under `cache/` what it last read from your conversations (their first line, counts and token numbers, readable only by you; delete it at any time)

It refuses to write into an account that is open, backs up what it replaces, and moves what it removes to the Trash. Still, this is young software: use Back up now before your first changes.

## Privacy

Claudock signs in to nothing and sends none of your files or conversations anywhere. It reads what the Claude apps and Claude Code already saved on your Mac. To keep the limit numbers current it also runs your own Claude Code with `/usage`, for each account whose Terminal command you have signed in to: when you press Refresh, when you open the menu bar panel or the Limits page, and every 15 minutes while the menu bar icon is shown or limit alerts are on. Claude Code asks Anthropic with its own sign-in, which Claudock does not read; no model is called and no session is saved. Otherwise Claudock goes on the network only when you ask: to look for a newer version on GitHub (Check now, or the daily check in Settings), and to download a public repository when you use Add from GitHub.

## When an account runs out

With limit alerts turned on in Settings, Claudock sends a notification when an account is nearly full, when it runs out and when it has room again. The one for running out names the conversation that was running there and, when another account has room, has a button that continues it in that account, in the Claude app or Terminal as your settings say (macOS shows the button when you point at the notification). Clicking the notification itself opens the session panel on the conversation. Nothing is continued unless you press the button, and a conversation that is working again is left alone.

Session alerts are separate and off until you choose them: a notification when a session asks for permission or an answer, and optionally when one finishes. Clicking it opens the session panel on that session.

## What used a limit

The Limits page breaks each account's 5 hours or week down by conversation. When the account's percentage rises, the rise is split between the conversations that were writing at that time, by their token counts, so every share is an estimate: Anthropic does not publish how tokens count against a limit. A rise while no conversation on this Mac was writing is listed as not from Claude Code here (chat, another device, or a gap in the readings). With too few readings, you get shares of tokens instead, and the page says so. Accounts that share their conversations cannot be told apart in them, so one account's list can include work done on the other.

## Menu bar

The menu bar item is the Claudock spark, with one ray red while an account is at a limit. It opens a panel you swipe through: first every account with its limits and which has the most room, then a page per account with each limit against an even pace, tokens today, over 7 days and per day over two weeks, the three conversations that used most of the 5 hours, the projects the week went to, and your last conversations. Each account can start a new session, show or open its Claude app, and quit it (a second press confirms). Beside the icon are the 5-hour and weekly percentages of the account in use (the gear in the panel picks the account, the limits, how they are drawn, and what the panel shows). Right-click a session to resume it in either account or in Terminal. When the week is heading for full, the panel says on which day at the current pace, an estimate from the last days of readings. The footer switches to a Skills view, where your own skills (`skillOverrides`) and your plugins (`enabledPlugins`) are turned on or off in the account's `settings.json`: backed up first, refused while a Claude Code session is using that folder, and picked up by new sessions. Skills that come with a plugin are switched by their plugin. The percentages and reset times come from each account's own Claude Code, which Claudock asks for `/usage` (see Privacy); Refresh asks again. For an account that cannot be asked, they are the ones its Claude app saves in its data folder (`plan-usage-history.json`), so they are as new as the last time that app saved, and reset times are worked out from that history and are approximate.

Settings, General chooses where Claudock shows: the menu bar, the Dock, or both (the default). With the menu bar only, it opens with no window and no Dock icon, and the icon shows while a window is open. Together with Start at login it is simply there.

Limit alerts (Settings, Notifications, off by default) send a macOS notification when an account's 5 hour or weekly window reaches 90% and when a full one has room again. They come from the same readings, so they arrive only while Claudock is running and as late as those readings are. Starting the app announces nothing about what was already so, and a full window is only called back when a number shows it or its known end has passed.

## Session panel

Press ⌥⌘K in any app to see the Claude Code sessions that are running, in every account: which one wants your permission or asks a question, what the others are doing and how far along their steps are, and which have finished. They are listed under their projects, with what needs you kept on top; ⌘G switches to listing them by status, and the panel remembers which. The chosen one shows what you last asked, what Claude said since, its plan and how full its context is (a percentage where the model's window is certain, else the number of tokens). Under what runs are the ten conversations you used most recently, so after a restart the panel is not empty and Return takes you back to one. Type to search them and your older conversations, press Return to jump to one, or ⌘K for the rest (open it in Terminal, read the transcript, continue it in another account, pin it with ⌘⇧P, start a new session, copy the resume command). A finished session also lists the files it edited since you last asked it something. The menu bar shows how many are waiting for you. In Settings, under Keyboard, you can press any keys you like for it or turn it off, and Appearance can hide the waiting count; with a shortcut set, Claudock keeps running when its window is closed. It reads the small status file Claude Code keeps for each running session and the end of that conversation, and reading changes nothing. claude.ai chats are not on the Mac, so they are not listed.

⌘N starts a session: write what Claude should do, choose one of your recent folders with the arrows and, with ⌘P, an account (the one with the most room is chosen for you). The Claude app opens with the words written in and waits for you to press Return there, and may ask you to confirm the folder; if your settings open sessions in Terminal, it starts on them straight away.

When a session in the Claude app asks you to pick one thing, Tab moves to its choices and a number (or ↑↓ and Return) answers; clicking a choice does the same. Claudock presses that choice on Claude's own card, and only when the card on screen has the same choices in the same order with nothing marked or written on it, so it needs the same Accessibility permission as replying. Permissions are never allowed or denied from the panel, and questions with several answers to tick, or several parts, are answered in Claude.

For a session open in the Claude app, Tab moves to a reply box under it and Return sends (Shift-Return starts a new line, Esc goes back to the list). While the box is empty, ⌘1 sends "Continue" and ⌘2 sends "Commit and push". Claudock puts your words in that session's own message box and presses its Send button, so there are no fake keystrokes and the clipboard is left alone; it needs the Accessibility permission, which macOS asks for the first time, and once used Claude exposes its window to such apps until it quits. It sends no message to a session that is asking for permission or an answer, to a box that already has words in it, or when the window does not show that session alone. It says a message was not sent when it was not, and never sends twice on its own. Sessions running in Terminal take no replies. An update of the Claude app can break this, and then nothing is sent.

## Add from GitHub

Paste a link to a public repository, a folder in it, or the `/plugin marketplace add` line from its README, on the Skills or Plugins page or from ⌘K. Claudock downloads a copy, runs nothing in it, and lists the marketplace plugins, the plugin or the skills it holds, with what each one runs written out: hooks, MCP and language servers, monitors, programs, `!` commands and pre-allowed tools. It shows this and does not judge it, so read it before you add something from someone you do not know.

Marketplace plugins are installed by Claude Code itself (`claude plugin marketplace add` and `claude plugin install`, once per account), and each command and its answer is shown. Claude Code fetches the repository for itself, so before installing, Claudock reads that copy too and installs nothing if what it would run is not what you were shown. Skills, and a plugin that comes without a marketplace, are copied into the account's `skills` folder, can be undone, and remember the page they came from. A name that is already there is never replaced, and read only mode blocks all of it. Private repositories, and repositories that hold only agents or commands, are not handled.

## Opening conversations and projects

With the Claude desktop app installed, Resume and Open use it, and Terminal stays one click away. Claudock opens the account's copy when it is closed, then hands it the same links the desktop app registers (`claude://resume?session=<id>` and `claude://code/new?folder=<path>`, with `q=<words>` for a session started with a task). With more than one copy open the link is sent to the chosen copy's process, so macOS asks once to let Claudock control Claude (System Settings, Privacy & Security, Automation). The desktop app reads command line conversations from Main's history, so a conversation that is only in another account's own history opens in Terminal.

## Backups and undo

- Every command that writes records what it did under `~/Library/Application Support/ClaudeAccounts/backups/<stamp>/` (a copy of each replaced file plus `manifest.json`) and prints `Undo with: claude-accounts undo <stamp>`.
- `undo` restores replaced files and moves the files the run created to the Trash. Each run can be undone once. It refuses to touch a running copy's data folder. It also works without the account list, guarding every running copy.
- Snapshots (`claude-accounts backup --to <dir>`, or Back up now in the app) hold every account's conversation list, sidebar layout, skills, agents, commands, instructions and settings. With `--transcripts <dir>` the conversation text of every account is copied too: Main's to `<dir>/projects`, an account with its own history to `<dir>/accounts/<id>/projects`. Accounts that share a history are copied once.
- In the app, the Backups page chooses which accounts and which of those kinds are backed up. The terminal command always takes everything.
- In the app, Automatic backups (off by default, on the Backups page) take a backup once a day while the app is open, with the same choices, and when the newest snapshot is a day old or more. Afterwards only the newest 7, 14, 30 or 60 snapshots stay (never fewer than 3, and a snapshot that holds no file does not count toward them); the older ones move to the Trash, and nothing but snapshot folders in the backup folder is ever touched. A failed backup is reported and tried again after an hour; an unplugged drive waits. With it on, closing the window does not quit the app.
- Bring back conversations (Backups page, once a conversation text folder is chosen) copies the conversation files that the text backup has and the account's folder lacks. A file that is still there is never replaced, links and half copied files in the backup are skipped, it is refused while a Claude Code session uses the folder, and the plan is made again right before writing.
- In the app, renaming, removing and adding an account, and each share switch, show an Undo button for a few seconds. Undoing a rename puts the name, badge and colour back and rebuilds the old launcher. Undoing a removal puts the entry back in its old place in the account list, its command back in the shell file and rebuilds its launcher; it is only offered when the account's folders were not moved to the Trash, and it refuses when the account list has changed since. Undoing an add removes the new account again with what was made for it (launcher, new folder of links, entry, command), and refuses once the account has been used. Undoing a share switch puts the account's own copy back from the Trash, or the link back in place of the copy, and refuses when that item has changed since or the account is open.
- The app keeps its own copies too: `config-backups/` before it rewrites `config.json`, `zshrc-backups/` before it changes `~/.zshrc`.

## Install the command-line link

The `claude-accounts` command is inside the app. To call it from anywhere, with the app in Applications:

```bash
"/Applications/Claudock.app/Contents/Helpers/claude-accounts" install-cli
```

This creates `~/.local/bin/claude-accounts`, a link to the tool inside the app. Shell aliases and launchers call this link, so after moving the app only the link needs updating (run `install-cli` again from the new place). If something is already there: a link to this tool is left alone; a link to the `Contents/Helpers/claude-accounts` of another app bundle (the app moved) is replaced; anything else (a file, or a link to anything else) is refused unless `--force`. Whatever is replaced is backed up first; a folder is never replaced. `--bin-dir <dir>` picks another folder; `--dry-run` only prints.

## Names

Claudock was called "Claude Accounts" while it was built. The command line tool and the data folder keep the old name, so nothing already set up has to move.

## Build from source

Needs Xcode 26.

```bash
scripts/bundle.sh
```

This makes `build/Claudock.app`, signed ad hoc for the Mac that built it. Tests: `swift test --no-parallel`. To try the app on made-up data instead of your own, see `scripts/make-fixture.sh`. The only dependency is [Sparkle](https://github.com/sparkle-project/Sparkle), for updates.

## Licence

MIT, see [LICENSE](LICENSE).
