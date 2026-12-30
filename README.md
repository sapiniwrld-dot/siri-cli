# siri-cli

A private coding assistant for the terminal, written in Swift. It runs on the Apple Intelligence model built into your Mac.

**Unofficial.** This is not Siri and is not made or endorsed by Apple. It uses Apple's public FoundationModels framework and has no access to Siri, your Siri chats or your personal data.

```
$ cd my-project && siri
> average() in stats.py returns the wrong result. Fix the bug.
  read stats.py

  edit stats.py
    1  def average(xs):
  - 2      return sum(xs) / (len(xs) + 1)
  + 2      return sum(xs) / len(xs)
  Apply? [y/N]
```

## Install

You need macOS 27 on a Mac with Apple Intelligence turned on, and Xcode 27.

```sh
swift build -c release
cp .build/release/siri ~/.local/bin/siri
```

## Use

`siri` starts a chat in the current folder. `siri "question"` answers once.

| Command | |
|---|---|
| `/new` | start a new chat |
| `/resume` | continue the last saved chat in this folder |
| `/undo` | revert the last file change |
| `/context` | show how full the chat is |
| `/exit` | quit |

Ctrl-C stops the current reply.

## Privacy and safety

- The model runs on your Mac. There is no account, usage charge or daily limit.
- File tools work only inside the folder you start in, and skip likely secrets such as `.env` and private keys.
- Every file change and command needs your `y`.
- An approved command runs with your full user permissions. It is not limited to the folder, it can use the network, and `/undo` cannot reverse it.
- Chats, including file text the model read, are saved unencrypted in `~/.siri-cli/sessions`. Only your user can read them. Delete that folder to remove them.

## How good is it?

It is a small model with room for 8,192 tokens, so it suits small edits and questions about a file, not large projects. **Read every diff before you approve it.** Some proposed edits are wrong even when the reply says they worked.

Results of `swift run -c release siri-eval` on an M2 with 8 GB, macOS 27.3, two runs of the same 16 small tasks:

| | Run 1 | Run 2 |
|---|---|---|
| Coding tasks done correctly | 7/10 | 9/10 |
| Chat and questions answered without changing files | 4/6 | 5/6 |

The instructions were adjusted using these same tasks, so expect lower results on other work.

## Development

`swift test` runs the tests without the model. `siri-eval` uses the real model and approves file changes automatically, in temporary folders only.
