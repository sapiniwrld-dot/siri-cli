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
  ◉ Edit mode · Shift-Tab to switch            12% full
```

## Install

You need macOS 27 on a Mac with Apple Intelligence turned on, and Xcode 27.

```sh
swift build -c release
cp .build/release/siri ~/.local/bin/siri
```

## Use

`siri` starts a chat in the current folder. `siri "question"` answers once.

**Modes.** Shift-Tab switches between them.

| Mode | File changes | Commands |
|---|---|---|
| Plan | blocked; replies with a plan | blocked |
| Edit | asks each time | asks each time |
| Auto | applied at once, `/undo` reverts them | asks each time |

Auto is not available in your home folder.

| Command | |
|---|---|
| `/memory`, `/remember <text>`, `/forget <number>` | see and change what it remembers |
| `/look color`, `/look mono` | colorful, or black and white |
| `/new`, `/resume` | start a new chat, or continue the last one in this folder |
| `/undo` | revert the last file change |
| `/context` | show how full the chat is |
| `/exit` | quit |

Ctrl-C stops the current reply.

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

## Privacy and safety

- The model runs on your Mac. There is no account, usage charge or daily limit.
- File tools work only inside the folder you start in, and skip likely secrets such as `.env` and private keys.
- Commands always need your `y`. File changes do too, except in Auto mode.
- An approved command runs with your full user permissions. It is not limited to the folder, it can use the network, and `/undo` cannot reverse it.
- Chats, including file text the model read, are saved unencrypted in `~/.siri-cli/sessions`. Only your user can read them. Delete that folder to remove them. Memories are in `~/.siri-cli/memory.json`. Messages that look like they hold a password or key are not remembered.

## How good is it?

It is a small model with room for 8,192 tokens, so it suits small edits and questions about a file, not large projects. **Read every diff before you approve it.** Some proposed edits are wrong even when the reply says they worked.

Results of `swift run -c release siri-eval` on an M2 with 8 GB, macOS 27.3, two runs of the same small tasks:

| | Run 1 | Run 2 |
|---|---|---|
| Coding tasks done correctly | 8/10 | 10/10 |
| Chat and questions answered without changing files | 5/6 | 5/6 |
| Messages correctly remembered or ignored | 25/26 | 25/26 |

The instructions were adjusted using these same tasks, so expect lower results on other work.

## Development

`swift test` runs the tests without the model. `siri-eval` uses the real model and approves file changes automatically, in temporary folders only.
