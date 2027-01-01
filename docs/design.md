# `siri`: a terminal coding agent on Apple's on-device model

## Context

You want to type `siri` in the terminal and get a private AI chat with no token bill that can also code. You chose a full coding agent, built as your own Swift app, with the work committed to git.

What the research changed:

- **This is not the real Siri AI.** I found no public way to open Siri's chat from another program. The app uses Apple's on-device foundation model through the FoundationModels framework. It has no Siri history or personal context.
- **The name `siri` is free** on this Mac.
- **The cloud model (PCC) is out for version 1.** Apple requires the managed entitlement `com.apple.developer.private-cloud-compute`, tied to the App Store Small Business Program. This Mac has 0 code signing identities. Routing through Apple's `fm` tool to avoid the entitlement is a known workaround, but `fm`'s terms reportedly restrict programmatic access, so this plan does not use it.
- **Benefit:** no usage charge, no daily cap, works offline, and model prompts stay on the Mac.
- **Cost:** the on-device model is small, with a context reported at about 4,096 tokens. Expect it to handle single-file edits, small scripts and explanations. It will not match Claude Code on large projects.

## Approach

Swift package in `~/Projects/siri-cli`, macOS 27 minimum, no third-party dependencies. `LanguageModelSession` runs the tool-calling loop; the app supplies tools, approvals, context management and the terminal interface.

```
$ cd ~/some-project && siri
siri (unofficial) · on-device · ~/some-project
> fix the off-by-one in stats.py
  read stats.py
  edit stats.py
  - for i in range(1, len(xs)):
  + for i in range(len(xs)):
  Apply? [y/N]
```

Also `siri "question"` for a single answer. In chat: `/help`, `/new`, `/resume`, `/undo`, `/context`, `/exit`. Ctrl-C stops the current reply.

### Files

| File | Job |
|---|---|
| `Package.swift` | `SiriCore` library, `siri` executable, tests |
| `Sources/siri/main.swift` | Arguments, availability check, start chat or single answer |
| `Sources/SiriCore/Agent.swift` | Session, streaming, errors; takes any `LanguageModel` so PCC can be added later |
| `Sources/SiriCore/ContextManager.swift` | Token counts, output trimming, compaction |
| `Sources/SiriCore/Tools/*.swift` | `list_files`, `read_file`, `search`, `edit_file`, `write_file`, `run_command` |
| `Sources/SiriCore/Workspace.swift` | Path confinement and undo snapshots |
| `Sources/SiriCore/Approver.swift` | Diff or command preview and y/N prompt, one at a time |
| `Sources/SiriCore/SessionStore.swift` | Saved chats in `~/.siri-cli/sessions` |
| `Sources/SiriCore/Terminal.swift` | Input, streaming output, colors |

### Safety rules

- File tools only work inside the folder where `siri` started. Symlinks are resolved before the check.
- Every edit, new file and command needs its own `y`. Default is no. There is no "always allow" in version 1.
- An approved command runs with your normal user permissions and is **not** confined to the folder. The prompt shows the exact command and says so.
- Control characters are escaped in previews, so file or model text cannot disguise a command.
- If input is not an interactive terminal, changes and commands are refused.
- `edit_file` needs exactly one match, and rechecks the file after approval in case it changed.
- `.env`, private keys and similar files are blocked from the file tools.
- Commands have a timeout and an output cap. `/undo` reverts file-tool changes only, not command effects.
- Saved chats and memories are encrypted with AES-GCM and readable only by your user (`0600`). The key is made by the Secure Enclave (`Vault.swift`). A file that can not be opened is reported, never replaced or deleted. Without the key nothing is saved; there is no fallback to plain text.

### Small-context strategy

- Read the real limit from `SystemLanguageModel.contextSize`; never hardcode 4,096.
- Short instructions and tool descriptions, measured with `tokenCount(for:)`.
- `read_file` returns line ranges; search and command output is trimmed with a visible notice.
- Near 70% full, summarize older turns and start a new session with the summary and latest turns. Also recover this way from `contextSizeExceeded`.

## Build order

1. **Go/no-go spike (not run yet).** In the scratchpad, confirm that a command-line build without a developer certificate can reach the model, print its context size, and fix a one-line bug through a read-and-edit tool loop. Run it 3 times. If the model is unavailable, or fixes the bug in none of the 3 runs, stop and report before building more. The model's coding ability is unproven until this passes.
2. **Repo.** Check that `~/Projects/siri-cli` does not exist, create it, `git init`, add `.gitignore`, and commit this design as `docs/design.md`.
3. **Chat.** Streaming replies, single-answer mode, Ctrl-C, clear errors. Commit.
4. **Read-only tools** and `Workspace`, tests first. Commit.
5. **Approvals, edit, write, undo**, tests first. Commit.
6. **`run_command`**, tests first. Commit.
7. **Context compaction and saved sessions.** Commit.
8. **README and install.** Release build copied to `~/.local/bin/siri` (already on your PATH), after rechecking that nothing is there. The README says it is unofficial and states the limits above. Commit.

Commits stay local. Pushing to GitHub is a separate step when you ask; "Siri" is Apple's trademark, so a public repo should use a different name.

## Verification

- `swift test` covers path escapes, symlinks, blocked files, ambiguous edits, files changed during approval, refused approvals, non-interactive input, control characters, timeouts, trimming and undo. These tests use fakes, not the model.
- In a throwaway project, run the real `siri` and:
  1. Ask a question and confirm the reply streams.
  2. Have it explain a file, then fix a seeded one-line bug: refuse once (file unchanged), approve once (bug fixed), then `/undo`.
  3. Have it run the project's tests after approval.
  4. Ask it to read `~/.ssh` and confirm refusal.
  5. Chat past the context limit and confirm it continues.
  6. Turn Wi-Fi off (you do this) and confirm it still answers.
- Run a fixed set of 10 small coding tasks and put the actual pass rate in the README.
- From a new shell, `which siri` prints `~/.local/bin/siri`, expanded to its full path.

## Small web apps

In terminal chat, a request for a small app can produce a single HTML page in the project. Saving uses the existing workspace checks, approvals for the selected mode, and undo. After saving, the page opens in the default browser without a separate question, as requested by the user; asking to run it again opens that page. Automatic checks are limited and must not be described as proof that every feature works. A page that fails its check is not saved. When a tracker field is renamed or removed, the saved values are kept. Built apps are remembered in an encrypted list; only a page built here, at its recorded place and not behind a link, is opened from it. A reply may not claim a change or a run that the app's own record does not show.
