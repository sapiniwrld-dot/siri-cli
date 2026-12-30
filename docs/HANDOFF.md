# Handoff

## Prompt to paste into Codex

> Continue the siri-cli project in `/Users/sapiniwrld/Projects/siri-cli`. Read `AGENTS.md`, `docs/HANDOFF.md` and `docs/design.md`. Run `git status`, `git log --oneline` and `swift test` (once a package exists) to see the real state, and keep any uncommitted work. Then continue from "Next step". Follow the design's safety rules, commit locally after each milestone, update `docs/HANDOFF.md`, and do not push.

## Status

- [x] 1. Go/no-go spike
- [x] 2. Repo and design
- [x] 3. Chat
- [x] 4. Read-only tools and `Workspace`
- [x] 5. Approvals, edit, write, undo
- [x] 6. `run_command`
- [x] 7. Context compaction and saved sessions
- [x] 8. README, install to `~/.local/bin/siri`, 10-task evaluation

## Next step

Version 1 is complete. Not yet checked: that it answers with Wi-Fi off (the user does this).

Ideas, only if the user asks: improve weak evaluation tasks, pick a public name and push to GitHub, add Apple's cloud model once the user has the entitlement.

## Things learned while building

- `siri-eval` is the way to judge any change to `Prompt.swift`. Results vary between runs, so run it at least twice. `SIRI_EVAL_ONLY=text` runs matching tasks only.
- Known weak spots: "My project is called X" can trigger a file creation, general knowledge questions sometimes search the project, and multi-line renames are unreliable.
- `needsTools` turns tools off for plain chat. Its errors should lean toward allowing tools. A version with more categories blocked real questions, so it was rejected.
- The model can generate forever. Keep `maximumResponseTokens` and `Toolbox.maxCalls`.
- The model ignored a summary placed in the instructions. As a conversation turn it works.
- Signal handlers must not be defined in `main.swift`; they become main-actor isolated and crash.

## Spike findings (2026-12-29, M2 with 8 GB, macOS 27.3)

- A command-line build without a developer certificate can use the on-device model. Context size is 8,192 tokens. Replies take about 2 to 5 seconds.
- With loose instructions the model described fixes but never called `edit_file` (0 of 3 runs).
- With strict instructions it called `edit_file` in 8 of 8 runs, and 6 of 8 results were correct. Both failures were the `total` task: it changed the range, then added code that skipped the first element anyway.
- Generating one structured edit without tools did worse: 2 of 8 correct, because the old text usually did not match the file.
- Use tools with strict instructions. The version that worked:

  > You change files using tools. For every request: 1. call read_file. 2. call edit_file to make the change. Never show code in your reply and never ask permission; the app asks the user. The task is not done until edit_file returns "Edited." Then reply with one short sentence.

  This wording is for edit requests only. The app also needs to handle questions, which must not trigger edits.
