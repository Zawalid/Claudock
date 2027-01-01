# Changelog

## [Unreleased]

## [0.8.0] - 2027-01-01

- Set up the sidebar on a new account. When an account lacks some of Main's sidebar folders, its Setup tab has Copy
  prompt: paste it into a Claude Code session in that account and Claude creates the folders, files the conversations
  and pins.
- Reorganize your folders. Press Reorganize folders on the Projects page before you move anything: Claudock notes where
  every folder is and copies Claude's history. Move and rename them as you like, press Check, then Reconnect all. One
  step, one undo. Copy instructions for Claude gives you the rules to paste into the session that does the moving.
  Folders have to be moved, not copied, and stay on the same disk.

## [0.7.0] - 2026-12-29

- Choose when a limit warning comes: at 75, 80, 90 or 95 percent, in Settings, Notifications. 90 stays the default.
- While an account is close to that level and limit alerts are on, its numbers are read every 5 minutes instead of 15.
- Notifications have their own section in Settings. They were under Appearance.

## [0.6.0] - 2026-12-28

- Current limit numbers. Press Refresh in the menu bar and Claudock asks each account's own Claude Code how full its 5
  hour and weekly limits are and when they start over. It also asks when you open the panel or the Limits page, and
  every 15 minutes while the menu bar icon is shown or limit alerts are on. No model is called and no session is saved.
  An account has to be signed in to its Terminal command once; without that, Claudock reads what the Claude app saved,
  as before.
- A Bring in button that was off did not say why. The reason is now under it.
- Rename a project folder without losing what Claude keeps for it: on a project's page, choose Rename folder. Its
  conversations, memory, settings and place in Claude's apps follow the new name. You see what comes along and what
  has to be closed first, and you can undo it from Activity. For a folder you already renamed or moved yourself,
  choose Find the folder on one of its conversations.
- The menu could show a 5-hour number from a window that had already ended as if it were current. When an account's
  Claude is open but has stopped saving its numbers, Claudock now says what it last read and claims no room for it.
- Claude's app can stop saving its numbers until you right-click its menu bar icon. For an account Claudock cannot
  ask, it now tells you to do that, in place of asking you to open an app that is already open.
- Claude saves its numbers every fifteen minutes, often some seconds late, and Claudock then missed when a window had
  begun. It no longer does.
- A window seen to begin days earlier could make Claudock drop a fresh 5-hour number.
- The panel takes typing as soon as it opens. Its search field could be left without the keyboard until you clicked
  it, and so could the task box of a new session.

## [0.5.0] - 2026-12-25

- Reply from the session panel: with a session that is open in the Claude app chosen, press Tab, write, and press
  Return. Claudock puts your words in that session's own message box and presses its Send button, and you stay in the
  app you were in. A session that is working takes it as queued. No message is sent to a session that is asking you
  something, to a box that already has words in it, or when two sessions sit side by side; if a message cannot go, the
  panel comes back with it and says why. macOS asks you to allow Accessibility for this the first time.
- Answer a question from the panel: on a session in the Claude app that asks you to pick one thing, press Tab and then
  the choice's number, or click it. Claudock presses that choice on Claude's own card, only when the card shows the
  same choices, and says why if it could not. Questions only: permissions are still allowed or denied in Claude, and
  so are questions with several answers to tick or several parts.
- Start a session from the panel: ⌘N asks what Claude should do, in which folder and in which account, starting with
  the account that has the most room. The Claude app opens with your words written in, for you to press Return;
  Terminal starts on them straight away. Leave the words out for an empty session.
- Session alerts, off until you turn them on in Settings, under Notifications: a notification when a session needs
  you, and if you like when one finishes. Clicking it opens the panel on that session.
- The session panel is no longer empty when nothing is running: under what runs, it lists the ten conversations you
  used most recently, so after a restart you can go straight back to one with Return.
- Pin a session to the top of the panel with ⌘⇧P, and unpin it the same way.
- Two replies ready made: with an empty reply box, ⌘1 sends "Continue" and ⌘2 sends "Commit and push".
- A finished session lists the files it edited since you last asked it something.

## [0.4.0] - 2026-12-24

- A session panel on ⌥⌘K, from any app: every running Claude Code session across accounts, listed under its project
  with the ones waiting for you on top (⌘G lists them by status instead). Each has a ring for how far its plan is, and
  the chosen one shows what you last asked, what Claude said since and how full its context is. Press Return to jump
  to a session, ⌘K for more, or type to search, older conversations too. The menu bar shows how many are waiting and
  has a button for the panel. Settings has a recorder for any keys you like (under Keyboard) and a switch for the
  waiting count (under Appearance); with a shortcut set, Claudock keeps running when its window is closed.
- With limit alerts on, a notification when an account runs out. When another account has room, it has a button to
  continue the conversation that was running there; clicking the notification opens the session panel on it.
- Add from GitHub (Skills, Plugins and ⌘K): paste a link to a public repository, see the skills and plugins in it and
  what each one runs, then add the ones you tick to the accounts you tick. Plugins of a marketplace are installed by
  Claude Code, with each command and its answer shown. Skills are copied, can be undone, and remember where they came
  from. A name that is already there is never replaced.
- Fixed: a name with unusual characters in it could get out of its quotes in a command run in Terminal.

## [0.3.0] - 2026-12-23

- Search inside conversations: the Sessions search and ⌘K also look through what you and Claude wrote, show the
  sentences with the words marked, and open the conversation at that spot. Nothing is indexed or kept, and what tools
  read or ran is not searched. claude.ai chats are not on the Mac, so they are not included.
- Backups, Terminal conversations: choose how long Claude Code keeps the conversations started in Terminal (30 days
  unless changed, after which it deletes them), for every account at once, with Undo. Conversations from the Claude
  app are kept whatever this says.
- Limits, What used it: which conversations filled each account's 5 hours or week, as estimates. The menu bar shows
  the three that used most of the 5 hours, and Settings can hide them. With too few readings it lists shares of
  tokens, and says so.
- Unused (under Library): the plugins, skills and MCP servers that are switched on and that Claude Code has not used
  in 30 days (going by its own counts and by your conversations), with a switch beside each one and "Turn off all" with one Undo. What works
  without being called, or was added recently, is listed apart and never called unused.
- Match the main account (All accounts): add the plugins and MCP servers it has to another account in one step, after
  a list of what will be added.
- All accounts shows each account's own limit percentages, writes a shared token total once instead of under every
  account, and draws one line per row.
- Settings has "Open conversations in": the Claude app (the default) or Terminal. A conversation no longer opens in
  Terminal by itself when the app cannot take it; the app says why.
- A new menu bar panel on glass: swipe between a page across all accounts and one page per account, each with its
  limits and how they stand against an even pace, tokens today, over 7 days and per day, the projects the week went
  to and your last conversations.
- From that panel you can start a new session in an account, show or open its Claude app, and quit it (a second press
  confirms).
- A Skills view in the panel: switch your own skills and your plugins on or off for each account, without deleting
  anything. The change is backed up first, is refused while a Claude Code session is using that account's folder, and
  applies to new sessions.
- The 5-hour and weekly percentages of the account in use beside the menu bar icon. Settings, under Appearance, picks
  another account or none.
- Right-click a session in the panel to resume it in either account or in Terminal, or to show its folder. When the
  account at hand is nearly full and another has room, the panel says so and offers it.
- Show Claudock in the menu bar, the Dock or both (Settings, General). Menu bar only starts with no window and shows
  a Dock icon only while a window is open.
- Send a test notification (Settings), to see that they reach you.
- The gear in the panel opens the menu bar's own settings: what is written beside the icon (both limits or one; two
  small lines, one line or bars; used or left), which sections the panel has, how many sessions, and which buttons an
  account has.
- "Full on Thursday at this pace": an estimate of when the week fills, from the last days of readings.
- The menu bar icon is the Claudock spark, with one ray red while an account is at a limit.
- Limit numbers show as soon as the app starts, and counting the transcripts is several times faster.
- A welcome on first launch that sets up your second account: its name, what its command shares, sign-in, bringing
  conversations over and the settings worth choosing once. Open it again from the Help menu.

### Fixed

- Reading a long history could take minutes and gigabytes of memory on every launch. Transcripts are now read in pieces,
  several at a time, kept between launches, and read only from where they grew. The list of conversations shows at
  once, and its numbers follow.
- Conversations could show as none for minutes after opening the app: an early read, made before the accounts were
  known, counted as done.
- Small windows: the agents page no longer runs off the side, and the account, project, sessions, plugins, MCP server,
  limits, usage and settings pages stack or narrow instead of cutting words short or overlapping.
- Counts are worded properly ("1 marketplace", "1 session"), and a conversation that ran for days says so in days.
- A reload asked for just as the one before it was ending could be dropped, leaving a page on old numbers.

## [0.1.1] - 2026-12-22

First release.

- Several Claude desktop accounts side by side, each with its own app and Terminal command.
- Conversations and projects across accounts, resumed in the Claude desktop app or Terminal.
- 5 hour and weekly limits of every account, in the window and the menu bar, with optional alerts.
- Skills, agents, plugins, MCP servers and instructions in one place.
- Backups before every change, undo and optional daily backups.
- Updates from inside the app, off until you turn them on.
