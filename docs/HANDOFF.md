# Handoff

## Prompt to continue (Claude Code or Codex)

> Continue the siri-cli project in `~/Projects/siri-cli`. That is the working copy; `~/IdeaProjects/siri-cli` is a clone for the editor, so only pull there. Read `AGENTS.md`, this file and `docs/design.md`. Run `git status`, `git log --oneline -5` and `swift test` to see the real state, and never discard, stash or reset uncommitted work.
>
> The user's goal: an agent that does not give up and finishes big tasks quickly, efficiently and correctly, without error messages. First target: 10 of 10 files in the "big" evaluation, repeatedly.
>
> Then go on in order:
> 1. Finish step 0 B below. Build with `swift build -c release`, then run `SIRI_EVAL_TRACE=1 SIRI_EVAL_ONLY=big caffeinate -i .build/release/siri-eval` at least three times. Read the trace and find the cause before changing code. Change one thing at a time.
> 2. Run the whole `siri-eval` once and compare with the numbers in step 0.
> 3. Measure C, the direct replies, against `Prompt.swift` from `cebdc46`: `SIRI_EVAL_ONLY=direct`, then `talk`, then the coding tasks. Keep it only if replies get shorter and the scores do not drop.
> 4. Install with `cp .build/release/siri ~/.local/bin/siri`. Then connect the editors, see step 4 of "Next steps".
> 5. Speed: use the traces to find parts that take long without a change.
> 6. Go on with the numbered list at the end of step 0.
>
> Rules: tests first for tools, path checks and approvals. Never weaken the safety rules in `docs/design.md`; a "no" from the user always stops the work. Retries need a limit. Run one `siri-eval` at a time and build nothing while it runs. Do not trust the model when it says it is done; the app must check. Report real scores, including bad ones. The repository is public: check for private data, then commit, push to `origin/main` and update this file after each step. Use short answers and simple words.

## Done on 2026-12-30

Version 2: message box at the bottom, menu-bar-style symbol, memory, `siri --ask`, two Siri shortcuts.

Version 3 so far:

- [x] Flowing wave while it works; color question on the first start, `/look` later
- [x] Four modes: Plan, Manual, Edit, Auto
- [x] Syntax check before a change is shown; files must be read before they are edited
- [x] Test loop after changes, with up to two fix attempts
- [x] Pictures of changed web pages in the terminal, `/show` for full size
- [x] Auto commits finished work; `/commit`; `/push` always asks
- [x] Spoken replies with `/voice` (off by default)
- [x] Long chats: old tool results dropped, older turns summarized, one safe retry
- [x] Text plugins (`SKILL.md`), four built in: architecture, cloud, networking, remote-access
- [x] `open_app`, always asks
- [x] After a change it explains the work and suggests a next step, in a separate session (`Agent.talk`)

## Next steps

0. **In progress on 2026-12-31. Committed as it stands, but C is not measured.** All 124 unit tests pass and the release build works. Three pieces of work:

   **A. Plan-then-do removed, tool fixes kept. Measured.** Two full `siri-eval` runs each, `cebdc46` against the tree at that time (before B and C): several 4/10 to 8/10, test loop 4/10 to 5/10, coding 15/20 to 14/20, languages 13/14 both, talk 44/48 to 45/48. No regression found.

   **B. Big requests go on by themselves. Works for the same change in many files.** `Agent.send` asks `Toolbox.resume(interrupted:)` how to go on after the model stops; the answer is a fresh session with a note about what is done. `SIRI_EVAL_ONLY=big siri-eval` changes one constant in 10 files. Files right, out of 10, on 2026-12-31:

   | Version | Runs | Time |
   |---|---|---|
   | Before | 3, 2, 0, 4; one file damaged | 145 to 256 s |
   | The note names `read_file` and `edit_file` | 9, 8, 10; two files damaged | 81 to 107 s |
   | One file at a time from the start (`firstPart`), more turns for an unchanged file | 9, 10, 10, 10, 10; one file damaged | 36 to 54 s |
   | No whole-file replacement on a file's first turn | 10 in all 8 runs, none damaged | 36 to 73 s |

   Causes, from the traces: told only to "make the change", the model typed the changed file as its reply; in the first part it read up to ten files at once and ran out of memory or tool calls; it sent `edit_file` and a badly retyped `write_file` at the same moment. A file now counts as done only when the app saw it change; otherwise it gets 2 turns, or 3 after an error, and is then named for the user to check.
   Limits: `firstPart` needs a change request with "all", "every", "each" or "both" and at least three named files, and nothing else to do (`oneByOne`). Other big requests still start with everything at once and go on only after they run out of room; no evaluation covers them yet. The failure after 1 part from the earlier notes did not come back in 20 runs and is unexplained; a refused `run_command` is the likely reason, because it ends the request on purpose.

   **C. Direct replies. Written, not measured.** `Prompt.swift`: answer first, no greeting, recap or buzzwords, change only what was asked. Adapted from the caveman plugin (Apache-2.0). Compare with the old `Prompt.swift` from `cebdc46`: `SIRI_EVAL_ONLY=direct` (correct, fluff, words), `talk`, and the coding tasks. Keep it only if replies get shorter and the scores do not drop.

   Then, in this order:
   1. Run the whole `siri-eval` again, because B changes every request. Add an evaluation for a big request that is not the same change in many files.
   2. Measure C.
   3. Install to `~/.local/bin/siri`. The copy there is older than `--acp`, so no editor can use it yet.
   4. After a rename, name the files that still use the old name.
   5. `AGENTS.md` support and `/review`, see `docs/design-v4.md`. It also lists ideas from Agent S.
   6. Encryption, asked for by the user on 2026-12-31. Today chats and memories are plain text that only the user can read, and they hold file text the model read. Encrypt them with AES-GCM from CryptoKit, which also shows when a file was changed, and keep the key in the Keychain. Decide before building: what happens to old plain files, what happens when the key is gone (say so, never delete), and whether the Keychain asks again after each unsigned build. It does not protect against a program that already runs as the user.
   7. Optional second engine, approved by the user on 2026-12-31: a larger model through its API, such as Claude. Off by default, switched on only by the user (`/heavy`), key in the Keychain, cost shown, spending limit. It sends code off the Mac, so say that clearly. `Agent` already takes any `LanguageModel`.
   8. Later, only after the app is finished: plugins (chip design, GIS, car simulation) and a free skill for Agensi. The user creates the account and uploads it.

1. Done 2026-12-30. Long chats went from 3 to 4 of 8 to 8 of 8 in three runs.
2. Done 2026-12-30. Five test-loop cases in `siri-eval`: 1 of 5 before, 3 and 4 of 5 after. Still weak: a bug in an imported file, and code that looks right to the model.
3. Done 2026-12-30. Eight explanation cases in `siri-eval`, three times each: 19 of 48 before, 44 of 48 after. Much of the gain is that it now ends with an offer it can carry out. Still weak: after a rename it often offers to update a call that the change already updated, which the checks do not count.
4. Started 2026-12-30: `siri --acp` works with the real model from a script, both approving and rejecting a change (`ACP.swift`, `ACPTests.swift`). Next: try it in IntelliJ through `~/.jetbrains/acp.json` (the user must do this), then VS Code through an extension. The "ACP Client" extension (`formulahendry.acp-client`) runs custom agents from the setting `acp.agents` in VS Code and Cursor. Xcode 27 accepts custom agents under Settings > Intelligence > Add an Agent, according to the guides of other agents; not tried with this one. Not included yet: loading old chats, native diffs, the test loop.
5. Siri AI tool app with `@AppIntent(.tool)`. The user must sign in to Xcode first. Do not use `_ModelDelegationIntent`; Apple marks it internal.
6. Asked for by the user, needs a decision before building:
   - Controlling the screen, with permission. It needs macOS Accessibility and Screen Recording permission, and this model makes mistakes on about 2 of 10 small edits. Suggested start: one approved action at a time.
   - Plugins that run code (MCP servers). Today plugins are text only.
   - Connections to Slack, Gmail, Outlook, Mail, Teams and Excel (asked on 2026-12-31). Mail and Excel files could work locally. Slack, Gmail, Outlook and Teams need internet access, sign-in and stored tokens, which ends the promise that the app works offline.
   - Automotive work (asked on 2026-12-31): ABS, sensors and Tesla FSD. Realistic scope is a text plugin for simulation: wheel slip control, sensor filtering, CAN decoding, lane and path following. Not for use on a real vehicle. Tesla's FSD code is private, so developing it is out of reach.
   - Chip design and ML hardware (asked on 2026-12-31). Realistic scope: a text plugin with timing, pipelining, memory bandwidth, quantization and accelerator basics; small Verilog modules checked by a simulator; and exact calculators for cycles, throughput and bandwidth, because the model should not do that arithmetic itself. Designing a complete, manufacturable chip is out of reach.
   - GIS (asked on 2026-12-31): ArcGIS, GIS theory and GIS in Rust. Realistic scope: a text plugin with projections, spatial joins, raster and vector data, ArcPy patterns and the Rust `geo`, `proj` and `gdal` crates; plus scripts checked on small sample data. ArcPy comes with ArcGIS Pro, which runs on Windows only, so ArcPy scripts can be written but not tested on this Mac.
   - iPhone shortcut over SSH. It needs Remote Login, which only the user should turn on.

Only the user can check: the look in a real Terminal window, the sound of `/voice`, the two shortcuts through Siri, and a question with Wi-Fi off.

## Things learned while building

- A rule such as "if the tests still fail, say so" made the model announce failing tests every time. `talkFacts` adds that sentence only when the app knows that they fail. The first checks scored this 21 of 24, so read the replies, not only the score.
- Asked to add a function, the model often replaced the existing ones with it, in every mode. `lostDefinitions` sends such a change back once with the full text to use, then asks the user even in Auto. It is off when the user's own words ask to remove something (`asksToRemove`).
- The model copies text from an error message well. Errors that contain the exact text to send work better than advice.
- The duplicate check rejected correct edits 13 times in a row. `withoutRepeatedEnd` now trims lines that already follow the edit.
- After the same error three times without a change, the request ends. Left alone, the model repeats the call until the limit.
- The small tasks vary a lot: 44, 42 and 39 of 50 over two runs each. Before blaming a change, repeat the failing tasks on both versions in turn. Doing that here gave 5 of 12 before and 8 of 12 after.
- Keep the lid open during an evaluation. Sleep ruins the scores; `siri-eval` prints INVALID when it happened. Check the build succeeded before judging its result.
- Long chats failed because the model invented `startLine: 10` for `read_file`, missed the top of the file, and then copied its own earlier call every turn until a summary cleared the history. The commit before `open_app` failed the same way. `read_file` now returns the first page from the top when the requested line is on it.
- `SIRI_EVAL_TRACE=1` prints the tool calls and replies of the long chat. Several long chats can run side by side; the small tasks can not, because of their 20-second limit.
- The repository is public: https://github.com/sapiniwrld-dot/siri-cli (MIT). The user asked for later commits to be pushed.
- `siri-eval` is the way to judge any change to `Prompt.swift`. Results vary between runs, so run it at least twice. `SIRI_EVAL_ONLY=text` runs matching tasks only.
- Known weak spots: "My project is called X" can trigger a file creation, general knowledge questions sometimes search the project, and multi-line renames are unreliable.
- `needsTools` turns tools off for plain chat. Its errors should lean toward allowing tools. A version with more categories blocked real questions, so it was rejected.
- Asking the coding step to explain itself in 2 or 3 sentences dropped the language tasks from 5/7 to 3/7. Keep its reply to one sentence and talk in a separate session.
- WebKit content rules do not support `|` in `url-filter`.
- `swift` commands cannot run inside `sandbox-exec`, so they always ask.
- The model can generate forever. Keep `maximumResponseTokens` and `Toolbox.maxCalls`.
- The model ignored a summary placed in the instructions. As a conversation turn it works.
- The model words memories well but calls every message worth remembering, so `statesSomethingLasting` decides with fixed rules.
- Swift regex literals that start with `^` fail to parse inside an array; the memory rules are strings for that reason.
- Signal handlers must not be defined in `main.swift`; they become main-actor isolated and crash.

## Spike findings (2026-12-29, M2 with 8 GB, macOS 27.3)

- A command-line build without a developer certificate can use the on-device model. Context size is 8,192 tokens. Replies take about 2 to 5 seconds.
- With loose instructions the model described fixes but never called `edit_file` (0 of 3 runs).
- With strict instructions it called `edit_file` in 8 of 8 runs, and 6 of 8 results were correct. Both failures were the `total` task: it changed the range, then added code that skipped the first element anyway.
- Generating one structured edit without tools did worse: 2 of 8 correct, because the old text usually did not match the file.
- Use tools with strict instructions. The version that worked:

  > You change files using tools. For every request: 1. call read_file. 2. call edit_file to make the change. Never show code in your reply and never ask permission; the app asks the user. The task is not done until edit_file returns "Edited." Then reply with one short sentence.

  This wording is for edit requests only. The app also needs to handle questions, which must not trigger edits.
