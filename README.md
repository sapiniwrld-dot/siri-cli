# siri-cli

A private coding assistant for the terminal, written in Swift. It runs on the Apple Intelligence model built into your Mac.

**Unofficial.** This is not Siri and is not made or endorsed by Apple. It uses Apple's public FoundationModels framework and has no access to Siri, your Siri chats or your personal data.

```
  ❯ average() in stats.py returns the wrong result. Fix the bug.
  ◌ Reading stats.py

  ╭ edit stats.py ───────────────────────────────────╮
  │   1  def average(xs):                            │
  │ - 2      return sum(xs) / (len(xs) + 1)          │
  │ + 2      return sum(xs) / len(xs)                │
  ╰──────────────────────────────────────────────────╯
  Apply this change?  y / N
╭──────────────────────────────────────────────────────╮
│ ❯ Ask anything                                       │
╰──────────────────────────────────────────────────────╯
  ◉ Manual mode · Shift-Tab to switch
```

## Install

You need macOS 27 on a Mac with Apple Intelligence turned on, and Xcode 27.

```sh
swift build -c release
cp .build/release/siri ~/.local/bin/siri
```

## Use

`siri` starts a chat in the current folder. `siri "question"` answers once.

**Modes.** Shift-Tab switches between them. It starts in Manual.

| Mode | File changes | Commands |
|---|---|---|
| Plan | blocked; replies with a plan | blocked |
| Manual | asks each time | asks each time |
| Edit | applied at once, `/undo` reverts them | asks each time |
| Auto | applied at once and committed to git | asks, except for `git status` and the like, and a test command you have agreed to |

Edit and Auto are not available in your home folder. Commands that run without asking cannot use the network, write outside the project, or read common secret folders. `swift` commands always ask, because they cannot run inside that limit.

| Command | |
|---|---|
| `/look` | change the colors; the first start asks for them |
| `/background` | change the background: White, or the iMac G3 colors Bondi Blue, Blueberry, Strawberry, Tangerine, Lime, Grape and Graphite, or any color as `#rrggbb`; `off` gives the terminal its own back |
| `/voice` | read replies aloud, or stop |
| `/test`, `/test <command>`, `/test off` | run the tests, or choose the command |
| `/review` | look for bugs in the uncommitted changes, without changing anything; it misses many, so it does not replace your own check |
| `/commit`, `/push` | save this chat's changes to git; send them after asking |
| `/show` | open the last picture of a web page |
| `/plugins`, `/plugin add <folder>`, `/plugin remove <name>` | manage plugins |
| `/memory`, `/remember <text>`, `/forget <number>` | see and change what it remembers |
| `/new`, `/resume` | start a new chat, or continue the last one in this folder |
| `/undo` | revert the last file change |
| `/context` | show how much the model holds in memory now |
| `/exit` | quit |

Ctrl-C stops the current reply and the voice.

**After a change** it shows a picture if a web page changed, runs the project's tests and tries up to twice to fix failures, then explains the change and suggests a next step. In Auto it also commits, and asks before it pushes. It never commits a file that already held uncommitted work of yours.

**Long chats.** The model holds 8,192 tokens, and Apple sets that limit. Old tool results are dropped and older messages are summarized, so a chat can go on, but details from long ago can get lost.

**Plugins** are folders with a `SKILL.md`: a header with `name`, `description` and `keywords`, then up to 4,000 characters of know-how. When a message contains a keyword, the text is added to it. Plugins cannot run code. Architecture, cloud, networking, remote access, GIS and ArcPy are built in. A file that imports `arcpy` also picks the ArcPy notes.

**Small web apps.** Describe a tracker, calculator, or page in chat and Siri can create a single HTML file inside the current project. File changes follow the selected mode. After saving, it opens the page in your default browser; say "run it now", or later "open my job tracker", to open it again. `/apps` lists what was built. You can rename fields without losing entries. Pages run locally; tracker data is kept in the browser. The automatic check is limited, so try the page yourself. Games and complex requests may fail.

**Apps.** "Open index.html in Safari" works, and always asks first.

**Memory.** When you state a lasting fact or preference ("I prefer tabs", "we deploy with make"), it is saved and used in later chats. The model itself is not retrained. Only your own messages are used, never file contents.

## Use it from Siri

```sh
python3 shortcuts/make.py
open "shortcuts/build/Open Siri AI in Terminal.shortcut" "shortcuts/build/Ask Terminal.shortcut"
```

Click **Add Shortcut** for each. In Shortcuts, open Settings, then Advanced, and turn on **Allow Running Scripts**. The first run asks for permission to control Terminal.

- "Hey Siri, **Open Siri AI in Terminal**" opens a chat in the last project you used.
- "Hey Siri, **Ask Terminal**" asks for a question and reads the answer aloud. It uses `siri --ask`, which cannot see files, run commands or use memories.

These run on the Mac only. An iPhone would need a shortcut that connects to the Mac with Remote Login.

## Use it in an editor

`siri --acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com). For JetBrains editors with AI Assistant, add this to `~/.jetbrains/acp.json`, with the full path from `which siri`:

```json
{ "agent_servers": { "siri-cli": { "command": "/full/path/to/siri", "args": ["--acp"], "env": {} } } }
```

For VS Code and Cursor, install the third-party "ACP Client" extension and put the same entry in the setting `acp.agents`:

```json
"acp.agents": { "siri-cli": { "command": "/full/path/to/siri", "args": ["--acp"], "env": {} } }
```

Xcode 27 has Settings > Intelligence > Add an Agent; use the full path and the argument `--acp`.

Changes and commands ask for approval in the editor, following the same modes. The test loop, git and explanations are only in the terminal. Tested with a script, not yet inside an editor.

## Privacy and safety

- The model runs on your Mac. There is no account, usage charge or daily limit.
- Questions about CSV, JSON and SQLite files in the project are answered with SQL, so the database does the arithmetic. One question can join several CSV files. This can only read, never change, the data. When the reply does not contain the result of the query, the app shows that result below it.
- File tools work only inside the folder you start in, and skip likely secrets such as `.env` and private keys.
- In Manual mode every command and file change needs your `y`. The table above shows what the other modes allow. Pushing, opening apps and adding plugins always ask.
- An approved command runs with your full user permissions. It is not limited to the folder, it can use the network, and `/undo` cannot reverse it.
- Chats, including file text the model read, and memories are encrypted (AES-GCM) in `~/.siri-cli`. The key comes from your Mac's Secure Enclave, so copied files can not be read on another Mac, and a damaged or changed file is noticed. This also means that saved chats do not move to a new Mac. It does not protect against a program that already runs under your account. Settings and plugins are not encrypted. Delete `~/.siri-cli` to remove everything. Messages that look like they hold a password or key are not remembered.

## How good is it?

It is a small model with room for 8,192 tokens, so it suits small edits and questions about a file, not large projects. **Read every diff before you approve it.** Some proposed edits are wrong even when the reply says they worked.

Results of `swift run -c release siri-eval` on an M2 with 8 GB, macOS 27.3, one run of version 3:

| | Correct |
|---|---|
| Coding tasks in Python and JSON | 8/10 |
| Small fixes in JavaScript, Swift, C, C++, Ruby, Bash and SQL (one each) | 6/7 |
| Chat, questions and opening apps, without changing files | 7/8 |
| Messages correctly remembered or ignored | 25/26 |
| Facts on the built-in plugin topics, with and without the plugin | 9/10 and 3/10 |
| Questions in a chat several times longer than the model's memory (three later runs) | 8/8 |
| Finding a bug from failing tests, at most two tries (two later runs) | 7/10 |

New groups in version 3.1, three runs each:

| | Before | Version 3.1 |
|---|---|---|
| Questions about data: filters, groups, sums, averages, dates, joins (14) | 6, 6, 6 | 11, 10, 9 |
| GIS facts that are in the built-in notes (12) | 0, 2, 2 | 10, 11, 9 |
| GIS facts that are not (2) | 0, 1, 1 | 1, 0, 0 |
| GIS and ArcPy scripts (10) | 3, 2, 4 | 7, 7, 7 |
| New code in 10 languages (12) | 5, 5, 5 | 7, 6, 6 |
| More such tasks, also in Go, Java, Kotlin and C# (20) | not measured | 8, 9, 7 |

In the data questions, 2, 2 and 4 of the right answers came only from the result that the app shows below a wrong reply. So it gets many tasks wrong, above all new code in languages other than Python. ArcGIS itself was not available: the 4 ArcPy scripts were only checked for the right calls and never run in ArcGIS.

The explanation after a change is written by the same small model and is sometimes wrong. Trust the diff and the tests.

The instructions were adjusted using these same tasks, so expect lower results on other work.

## Development

`swift test` runs the tests without the model. `siri-eval` uses the real model and approves file changes automatically, in temporary folders only.

## License

MIT. See [LICENSE](LICENSE).
