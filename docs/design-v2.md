# `siri` version 2: Siri glow interface, modes, memory and a Siri shortcut

## Context

Version 1 works and is installed: an on-device coding agent with approvals, undo and saved chats, in `~/Projects/siri-cli` (5 local commits). You now want it to feel Apple-designed and to do more:

- a chat box fixed at the bottom, with a Siri-style symbol
- plan, edit and auto modes
- no usage credits (already true: the model runs on your Mac)
- an assistant that learns and adapts to you
- a way for the real Siri to use it (you chose a Shortcut)

Two limits shape the design. Siri can call this tool, but the tool cannot open Siri's own chat. "Learning" means remembering facts and preferences between chats; the model itself is not retrained.

## What you will see

```
  ◉  siri                                          unofficial
     On-device · gpt-tokenizer

  ❯ fix the bug in stats.py
  ◌ Reading stats.py
  ╭ stats.py ──────────────────────────────────────╮
  │ - 2      return sum(xs) / (len(xs) + 1)        │
  │ + 2      return sum(xs) / len(xs)              │
  ╰────────────────────────────────────────────────╯
  Apply this change?  y / N

╭─────────────────────────────────────────────────────╮
│ ❯ Ask anything                                      │
╰─────────────────────────────────────────────────────╯
  ◉ Edit mode · Shift-Tab to switch            12% full
```

- The orb and box border use a blue, purple, pink and orange gradient. The orb shimmers while the model works.
- The orb is an original text drawing. No Apple logo or Siri artwork, and "unofficial" stays visible.

## Behavior

### Modes

Shift-Tab cycles them; `/plan`, `/edit` and `/auto` also work. It always starts in Edit.

| Mode | Files | Commands |
|---|---|---|
| Plan | read only; replies with a short plan | blocked |
| Edit | asks before each change | asks |
| Auto | applies changes at once, shows the diff, `/undo` works | **still asks** |

- `Toolbox` enforces the modes in code, not just in the prompt.
- Commands still ask in Auto because `/undo` cannot reverse them, and the model got 4 of 20 coding tasks wrong in testing.
- Auto is unavailable in your home folder or `/`; start inside a project.

### Learning

- After a reply, a quick on-device check looks for a lasting fact or preference in **your message only**, never in files or command output, so a file cannot plant a memory.
- It shows `Remembered: you prefer tabs`. `/memory` lists everything, `/forget 2` removes one, `/remember <text>` adds one.
- Each memory is for one project or for everywhere. New statements replace ones they contradict.
- Stored in `~/.siri-cli/memory.json`, readable only by your user. Likely passwords and keys are not saved. Limited to about 600 tokens in a chat.
- Memories are added as a conversation turn, because testing showed the model ignores such text in its instructions.

### Siri shortcut

- New `siri --ask`: reads a question from standard input, prints a short plain answer, exits. It has **no file or command tools** and does not include memories, since Siri may answer aloud or while the Mac is locked.
- You create a shortcut called "Ask Terminal": Ask for Input, Run Shell Script (`$HOME/.local/bin/siri --ask`, input to stdin), Speak Text. I will give exact steps, including the "Allow Running Scripts" setting.

## Files (in `~/Projects/siri-cli`)

| File | Change |
|---|---|
| `Sources/SiriCore/UI/Screen.swift` (new) | Raw keyboard mode, redraws only the bottom box so normal scrollback still works, resize, always restores the terminal on exit |
| `Sources/SiriCore/UI/InputEditor.swift` (new) | Typing, arrows, history, paste, wide characters, Shift-Tab |
| `Sources/SiriCore/UI/Theme.swift` (new) | Gradient, orb frames, boxes; 256-color fallback; honors `NO_COLOR` |
| `Sources/SiriCore/Memory.swift` (new) | Store, extraction, `/memory`, `/forget`, `/remember` |
| `Sources/SiriCore/Mode.swift` (new) | The three modes |
| `Tools/Toolbox.swift`, `Tools/CommandRunner.swift` | Check the mode in `save` and `runCommand` |
| `Approver.swift` | Boxed diffs through the existing `UserInterface` protocol and `diff()` |
| `Agent.swift`, `Prompt.swift` | Plan wording per request, memory turn (same pattern as `summaryTurn`) |
| `Sources/siri/main.swift` | New chat loop, `--ask`; keep today's plain output when not in an interactive terminal |
| `Sources/siri-eval/main.swift` | Add plan-mode and memory cases |

Kept from version 1: `sanitize` on all untrusted text, `discardPendingInput` before approvals, path confinement, limits on reply length and tool calls. No third-party dependencies.

## Build order

Tests first where possible; one commit per step, each updating `docs/HANDOFF.md` so Codex can take over.

1. Modes, enforced in `Toolbox`
2. Bottom chat box and input editor
3. Siri glow theme, animated orb, boxed diffs
4. Memory
5. `--ask` and shortcut steps in the README
6. Evaluation, README, reinstall over `~/.local/bin/siri`

Commits stay local.

## Verification

- `swift test`: Plan blocks every write and command; Auto still asks for commands and is refused in the home folder; key handling, paste, wrapping and wide characters; memory limits, replacement and secret filtering; text in files never becomes a memory.
- Pseudo-terminal runs of the real app: type while a reply streams, resize, switch modes, approve and refuse, Ctrl-C during a reply, approval and command. Confirm the terminal is normal after exit, Ctrl-C and `kill`.
- An early key press must not approve a later question.
- `siri-eval` twice. Coding must stay near version 1 (16/20), and memory cases must include plain chat that should save nothing.
- New chat remembers a preference from an earlier one; `/forget` removes it.
- `echo "What is JSON?" | siri --ask` prints only the answer.
- You check: the look in your Terminal window, "Hey Siri, Ask Terminal", and a question with Wi-Fi off.
