# Handoff

## Claude Code continuation

> Continue in `~/Projects/siri-cli`. Read `AGENTS.md`, this handoff, and `docs/design.md`; check git status before changing anything, and never discard uncommitted work. Version 3.1, built from `58f01df`, is installed in `~/.local/bin/siri` since 2027-01-02; it passed 277 unit tests and both acceptance scripts. The release before it (`383ba85`) is kept as `~/.local/bin/siri.backup-383ba85`. Approval choices use arrows or mouse, default No. File creation was measured with `SIRI_EVAL_ONLY=autoname`: the final comparison was 8/12 before and 9/12 after; Markdown improved 0/3 to 3/3, but two text runs had an extra comma and one JSON run missed its extension. Review the traces in `/private/tmp/siri-autoname-*` if present. Fix those only if measurements show improvement, without weakening approval and path safety. Also pending: the file path race, wider Swift type checking, short replies, automatic command input and code editing. Clarify the intended editor and command workflow. Use `caffeinate -i`, keep the lid open, run one eval at a time, repeat INVALID runs, and build nothing during an eval. Tests first for tools, paths and approvals; fakes only in unit tests. After each working step update this handoff, review for private data, commit and push. No third-party dependencies or Apple `fm`.

## GIS, languages and analytics (started 2027-01-02)

**What is on this Mac.** No ArcGIS: no ArcGIS Pro (Windows only), no `arcpy`, no `arcgis` package, and no GDAL, PROJ, QGIS, GeoPandas or Shapely. Compilers and parsers for languages: Python, Node (runs TypeScript, does not check its types), Rust, Swift, C, C++, Ruby, Perl, Bash, SQLite. Missing at first: Go, Java, PHP, R, Kotlin, `tsc`; see below.

**New checks** in `Sources/siri-eval/fields.swift`, kept out of the older scores. `SIRI_EVAL_PROVE=1 .build/release/siri-eval` tries all of them without the model: each rejects the wrong answer and accepts the right one, and every analytics answer is worked out twice (Swift and Python).
- `SIRI_EVAL_ONLY=gis`: 6 GIS tasks that are really run with Python, 4 ArcPy scripts and 14 questions. **The ArcPy scripts run against a stand-in that only records the calls.** A pass means the right tools with the right values according to Esri's documentation, not that it works in ArcGIS.
- `SIRI_EVAL_ONLY=polyglot`: 12 tasks that write code in 10 languages, and 20 "fresh" ones that add Go, Java, Kotlin and C#; `speaks` mostly fixes one operator.
- `SIRI_EVAL_ONLY=analytics`: 14 questions with filters, groups, sums, averages, dates and joins.

**First run, agent unchanged:** gis tasks 4/10, gis questions 2/12 and 1/2 that the notes will not cover, polyglot 6/12. Analytics showed 2/14, but that score is wrong: one question changed a data file and the check then failed all later ones. Each question now gets fresh files. `speaks` 11, 10, 10 of 12 and `data` 8, 7, 8 of 8. None INVALID.

**Causes, from the traces**
- Analytics: the database's answer was right but copied wrongly (50 became 5); a filter came from a sample row (`shipped` when asked for returned); `MONTH()` does not exist in SQLite; two CSV files can not be joined; asked to round an average, the model edited the data file.
- Languages: a whole function is put inside itself (Rust, Ruby, C++, Swift); Rust and TypeScript are not checked before saving.
- GIS: it searches the project for facts that are not there, and invents ArcPy calls.

**What changed (version 3.1, 2027-01-02)**
- Plugins `gis` and `arcpy`. A library that a named file imports picks the plugin. Questions about general facts are answered from the notes, without tools (`asksForFact`).
- Data: joins over several CSV files, `YEAR`/`MONTH`/`DAY`, hints with the values and joins that fit the question. A filter value the user did not mention goes back once. A pure question may not change a file. After a single query, the app adds a note when the reply does not contain its value. `/` keeps its decimals, so whole-number division such as `price / 10 * 10` needs `CAST(price / 10 AS INTEGER) * 10`.
- Code: a whole function sent for a part of it replaces that function, and a whole file sent for one line replaces the file. Functions the model drops twice are kept, and the user is asked. Lost functions are also noticed in C, C++, C#, Java, Kotlin, Go and Perl. Rust, TypeScript, C++ headers and Go are checked before saving. Undefined Python names go back once. Two `module.exports` lines become one.

**GIS: guidance and tested execution.** The Python formulas and the GeoJSON and paging code were really run. ArcPy was not: there is no ArcGIS on this Mac, so a pass only means the right calls according to Esri's documentation. Sources: developers.arcgis.com (Python API system requirements, REST feature service query, geometry objects) and pro.arcgis.com (ArcPy and tool reference), read on 2027-01-02.

**Old against new, three alternating runs.** Old is the agent at `72284d9`.

| Group | Old | New |
|---|---|---|
| analytics (14) | 6, 6, 6 | 12, 11, 11 (1, 2, 2 of them only through the app's note) |
| gis tasks (10) | 3, 2, 4 | 5, 6, 6 |
| gis questions (12) | 0, 2, 2 | 10, 9, 11 |
| gis questions not in the notes (2) | 0, 1, 1 | 0, 0, 1 |
| polyglot (12) | 5, 5, 5 | 6, 7, 4 |
| speaks (12) | 11, 12, 11 | 12, 12, 11 |
| data (8) | 6, 7, 8 | 7, 7, 7 |

Analytics and GIS are clearly better. The others show no difference beyond the noise. Later changes to the note, the result wording and the code checks were measured in the tables below.

**How the query result is worded.** The totals do not differ beyond the noise. But "How many sales are from Oslo?" failed in 3 of 3 runs with each added wording and in 1 of 3 with only the result, the same as the old version. So the added sentence was taken out.

| Wording | data (8) | analytics (14) |
|---|---|---|
| "The result is exactly 50. Copy it unchanged" | 7, 7, 6 | 12, 9, 10 |
| only the result (kept) | 8, 7, 7 | 11, 10, 9 |
| `COUNT(*) = 50` | 7, 6, 7 | 11, 11, 10 |
| "The answer is 50." | 7, 7, 7 | 11, 11, 10 |

**With and without the code changes.** Kept because of `speaks`. One run was INVALID (the Mac slept; gis tasks 5, questions 10) and was repeated.

| Group | Without | With |
|---|---|---|
| speaks (12) | 10, 10, 9 | 12, 12, 12 |
| polyglot (12) | 5, 6, 6 | 6, 6, 3 |
| gis tasks (10) | 7, 6, 6 | 6, 7, 5 |
| gis questions (12) | 10, 10, 10 | 11, 9, 10 |

**Tried and dropped: notes on 15 programming languages, and GIS notes split by topic.** The language was picked from the request, the file's ending or the project. The notes helped only with the tasks they were tuned on. The model copies examples: "3 / 2 is 1" in the C# notes became `3.0 / 2.0` in a Fahrenheit formula. Ideas for languages should go into checks by the app, not into notes.

| Group | Earlier notes | Earlier notes, new checks (kept) | New notes, new checks |
|---|---|---|---|
| polyglot, tuned on (12) | 7, 4, 8 | 7, 6, 6 | 8, 8, 9 |
| polyglot fresh (20) | 6, 8, 8 | 8, 9, 7 | 8, 5, 7 |
| gis tasks (10) | 7, 7, 7 | not run | 7, 4, 6 |
| gis questions (12) | 10, 11, 9 | not run | 11, 10, 10 |
| speaks (12) | 12, 12, 12 | not run | 11, 12, 12 |

The new checks (lost functions in more languages, headers, Go, exports) do not raise the scores. They stay because they keep the user's functions from being lost.

`go`, `openjdk`, `kotlin` and `dotnet` were installed with Homebrew for the fresh tasks; the project itself needs none of them. PHP and R are still missing. `SIRI_EVAL_PROVE=1` now proves 70 checks. The fresh tasks were read while deciding, so new ideas need new ones.

Regression check of the older groups: three alternating whole runs, `72284d9` against
this version, without `data` (measured above). None was INVALID.

| Group | Old | New |
|---|---|---|
| coding (10) | 8, 9, 9 | 9, 7, 7 |
| several (5) | 5, 5, 4 | 5, 3, 4 |
| direct (12) | 7, 8, 8 | 8, 7, 6 |
| build (12) | 10, 10, 10 | 8, 10, 10 |
| wide (4) | 4, 3, 3 | 2, 3, 4 |
| plugins with / without (10) | 9, 9, 9 / 4, 3, 3 | 9, 8, 8 / 3, 4, 4 |
| test loop (5) | 4, 2, 0 | 2, 4, 4 |
| languages (7) | 6, 5, 6 | 7, 6, 6 |
| long chat (8) | 6, 7, 7 | 8, 7, 7 |
| guide with / without (3) | 2, 2, 3 / 1, 1, 1 | 2, 3, 2 / 2, 2, 2 |
| talk (24) | 22, 21, 22 | 22, 21, 21 |
| memory (26), no-change (8) | 25, 25, 25 and 7, 7, 7 | the same |
| review: bugs (10), good changes (9) | 4, 4, 4 and 9, 9, 9 | the same |

`coding`, `several` and `direct` looked lower, and one answer in each new run was empty.
So the tasks behind that were repeated in ten alternating rounds, again none INVALID:

| Task | Old | New |
|---|---|---|
| handle empty | 5 of 10 | 7 of 10 |
| new file | 3 of 10 | 4 of 10 |
| default argument | 4 of 10 | 7 of 10 |
| several | 39 of 50 | 39 of 50 |
| direct | 75 of 120, 1 empty | 79 of 120, 2 empty |

The drop was noise. `build`, `wide` and `plugins` were not repeated; their small
differences are not explained.

**Still failing nearly always:** percentage returned, department without employees; GIS service pages, Project or Define Projection for an unknown system; Perl add, Rust borrow; most fresh tasks in Java, Kotlin, C#, Go, Perl and Bash.

## Prompt to continue (Claude Code or Codex)

> Continue the siri-cli project in `~/Projects/siri-cli`. That is the working copy; `~/IdeaProjects/siri-cli` is a clone for the editor, so only pull there. Read `AGENTS.md`, this file and `docs/design.md`. Run `git status`, `git log --oneline -5` and `swift test` to see the real state, and never discard, stash or reset uncommitted work.
>
> The user's goal: an agent that does not give up and finishes big tasks quickly, efficiently and correctly, without error messages. Reached: the same change in 10 files, and most other big requests ("big" and "wide" in `siri-eval`). Weakest now: fixing failing tests ("test loop", about 3 of 5), `/review`, and general questions answered with "not found in the project".
>
> **Start here: the section "Idea to app" below, list "Next, in this order".** After that go on in order:
> 1. Do the numbered list at the end of step 0. Judge each change with `siri-eval`, before and after: build with `swift build -c release`, then `SIRI_EVAL_TRACE=1 SIRI_EVAL_ONLY=<part> caffeinate -i .build/release/siri-eval`. A whole run takes about 7 minutes. Read the trace and find the cause before changing code. Change one thing at a time.
> 2. Install each finished step with `cp .build/release/siri ~/.local/bin/.siri.new && mv -f ~/.local/bin/.siri.new ~/.local/bin/siri`.
> 3. Speed: use the traces to find parts that take long without a change.
>
> Rules: tests first for tools, path checks and approvals. Never weaken the safety rules in `docs/design.md`; a "no" from the user always stops the work. Retries need a limit. Run one `siri-eval` at a time and build nothing while it runs. Do not trust the model when it says it is done; the app must check. Report real scores, including bad ones. The repository is public: check for private data, then commit, push to `origin/main` and update this file after each step. Use short answers and simple words.

## Idea to app (2027-01-01, works for trackers)

**Why.** The user typed "can we develop a serverless job tracker dashboard", "make it apple coded", "go ahead and write it for me it is just a severless job tracker that opens the website" and "let's go ahead and run it now". The installed version (`9ce3f59`) read `README.md` up to 28 times, built nothing, and said "The requested file has been rewritten" although no file had changed.

**What the user wants, in their words:** "the user is just putting ideas and the agent follows and makes the process as easy as possible for the user", and "when the command is written the user should be taken to their default browser and should be able to open their applications".

**How it works now**
- `Build.swift`: `buildIdea` recognizes an idea, `changesBuild` a wish for the last built app, `opensBuild` "run it now", `claimsChange` a claim to have changed a file. `Agent.buildPage` is the entry point for the chat and the evaluation.
- `AppPlan.swift`: for apps that keep a list, and for calculators, the model only fills in a plan (fields, choices, formulas, colors). The app's code is ready-made. Formulas are checked by `isArithmetic` before they become code. The plan is saved in the page, so a later wish changes the plan and the user's entries stay.
- Websites and everything else (games, timers) are written by the model (`writePage`), tried out and repaired, at most three drafts.
- `PageCheck.swift`: `siri --check-page app|site FILE`, a separate process without internet, fills in the fields and presses every button. It reports errors with the line, dead buttons, placeholders, `NaN`, and apps with nothing to use.
- `Toolbox.putPage` saves with the normal approval, path checks and undo. `build()` in `siri/main.swift` connects it all and opens the saved page in the default browser.

**Measured** with `SIRI_EVAL_ONLY=build` (six ideas, each with one follow-up; `SIRI_EVAL_PAGES=<folder>` keeps the pages). Look at the pages too, not only at the score.

| Version | Pages that work |
|---|---|
| Model writes whole files | stopped after 5 pages in 10 minutes; 2 of those 5 had no errors |
| App supplies frame and style | 8 of 12, but most were empty shells that a weak check let through |
| Stricter check, separate app and website instructions | 2 of 12 (only the website) |
| Ready-made code with a plan | stopped early by the user: of the first 6, 4 passed |

**State on 2027-01-01 after regression checks.** 230 unit tests pass. The release at `f6cd1ab` passed both acceptance scripts and is installed in `~/.local/bin/siri`.

The user's conversation passes in the real terminal app (`python3 Scripts/accept.py .build/release/siri`): a refusal saves nothing, approval saves one page, it opens by itself, the follow-ups work, "run it now" and, after a restart, "open my job tracker" open it, and an ordinary question leaves the app alone. In that test a small program stands in for the browser (`SIRI_BROWSER`). `node Scripts/accept-browser.mjs` then uses the saved page in real Chrome with a profile of its own: two jobs are still there after Chrome was closed, and after the app was changed (rename and a new field).

What was added that day:
- `ClaimFilter.swift`: a sentence that claims a change, or that something was run or opened, is held back until the app's own record confirms it. False ones are left out and replaced by the truth. Also in editors (`--acp`).
- `PageCheck.swift`: trackers are really used: add, search, filter, edit, delete, open again, and an entry made with the old version has to survive a change. 30 seconds at most.
- `AppChange.swift`: fields are renamed and removed by the app, with the saved values kept. Fields the model forgets come back. Features that exist are explained.
- `AppShelf.swift`: built apps are remembered in `~/.siri-cli/apps.json` (encrypted); `/apps` lists them. Opens the default browser, not the editor that owns `.html`.
- A page that fails its check is not saved. Model answers for apps have a time limit (`limited`).

**Dashboard wording, 2027-01-02:** A regression test now covers the user’s exact request, including `making` and `dashbaord`. The builder recognizes those words while keeping the original idea for planning. The existing terminal and browser acceptance scripts passed on the release build, as did all 231 tests. A real-app run of the exact request saved and opened a checked page. Its generated plan had goals, status, due date and notes, but no separate task list: improving that remains open. The folder was `try-dashboard`, another rough edge.

**App list, 2027-01-02:** Saving now locks the list across processes and refuses to replace it if a fresh read fails. Tests cover damage after startup and simultaneous saves. All 233 tests pass.

**Page-request typos, 2027-01-02:** A bounded one-letter correction recognizes common build verbs and page types, including swaps, for routing only; the model receives the original words. It is not a general spell checker. 234 tests and both acceptance scripts pass. This has not been measured in alternating `siri-eval` runs and is not installed.

**Color choice, 2027-01-02:** An extreme negative number crashed on subtraction. Bounds are now checked first; the regression test reproduced the crash and all 235 tests pass after the fix.

**Tasks and goals, 2027-01-02:** For a new tracker request naming both, the plan now includes a Task/Goal choice, used by the existing filter. A real-app run of the exact request saved and opened a page whose plan included both types; its general page check passed. The two types have not yet been exercised separately in a browser. 236 unit tests and both acceptance scripts passed. Not installed.

**Swift edit, 2027-01-02:** A targeted guard rejects a whole one-line Swift function inserted into part of that same function and gives the model the full old line for a retry. The regression test reproduced the bad edit; 237 tests pass. In three valid alternating `SIRI_EVAL_ONLY=speaks` runs, before scored 9, 8, 8/12 and after 11, 11, 11/12; Swift failed all three before and passed all three after. After failures: C, C++, C. No INVALID runs. Traces are `/private/tmp/siri-swiftfix-{before,after}-{1,2,3}-1.txt`. This catches one shape of error, not all Swift type errors. Not installed.

**Review follow-up still open:** The path checks and later file reads/writes are separate operations, leaving a race if another process swaps a path between them. A descriptor-based fix needs tests for reads, writes and undo, including a swap after the final check. The Swift guard above addresses only the observed nested edit; Swift parse-only checks still miss other type errors. The user also requested short replies, automatic command input and code editing; clarify the editor and command workflow before implementing.

**Conversational page requests, 2027-01-02:** Routing tests found four missed creation phrases (put together, keep track, to do list, and a new tracker with an added feature) and two missed open phrases (show it to me, open it again). They now route, while tests still reject questions, requests to edit an existing site, and code requests. Real CLI runs built and reopened a budget tracker, bills tracker and task list; each passed its normal page check. The budget example was an expense list, not a complete budget. A habit tracker with a calendar produced a dated list, not a calendar: the app now says so and avoids claiming a calendar in its title. Final real CLI test confirmed the notice and reopening. All 241 unit tests, the release build, and both acceptance scripts passed. This does not cover every vague prompt or prove all requested features work. Not installed.

**Installed 2027-01-02:** Release build of `ecd017c` passed `Scripts/accept.py` and `Scripts/accept-browser.mjs` and was copied to `~/.local/bin/siri`; the installed binary matched the build. Earlier notes saying these changes were not installed describe their state before this installation. Open issues above remain open.

**Approval controls, 2027-01-02:** The chat approval shows Yes and No; No starts selected. Up/Left selects Yes, Down/Right selects No, and Enter confirms the selection. Mouse clicks on either choice work in an SGR-capable terminal. `y` and `n` still work; an unselected Enter, cancellation, and pasted input never approve. Mouse mode is enabled only while a question is open. 244 unit tests and both acceptance scripts pass. In temporary terminal sessions, mouse No refused, mouse Yes approved, and Up then Enter approved. Installed in `383ba85`.

**File creation, 2027-01-02:** Direct requests to create files now enable tools, ask the model to choose a suitable name and extension, and retry once if no file was made; Plan mode and a user refusal still stop changes. A requested Markdown checklist is checked for Markdown checkbox syntax before approval, unless the user asks to omit checkboxes. Four `SIRI_EVAL_ONLY=autoname` checks are separate from old scores; each was proved against a correct file and an empty folder. Initial baseline: 2, 2, 3/4. First alternating comparison: before 2, 3, 3; simple hint 2, 3, 3/4. Refined hint comparison: before 2, 3, 3; after 4, 3, 2/4. Final checked comparison: before 2, 3, 3; after 3, 3, 3/4; Markdown 0/3 before and 3/3 after. Final misses were two text files with an extra comma and one JSON file without `.json`; no INVALID runs. Real CLI: refusal saved nothing; a fresh chat with project tests off approved a correctly named Markdown checklist. A prior real run failed the checklist check, and the final real run needed retries and briefly gave a confusing failure message before succeeding. 250 tests and both acceptance scripts passed. Traces are `/private/tmp/siri-autoname-*`. Installed in `383ba85`.

**Next, in this order**
1. **Regression check before installing: done, no loss found in the compared groups.** Alternating valid runs of `9ce3f59` and `81d5f0b`: test loop 2, 2, 0 vs 1, 0, 3 of 5 (4/15 each); several 5, 4, 3 vs 4, 5, 4 of 5 (12/15 vs 13/15); languages 4, 5, 5 vs 7, 6, 7 of 7 (14/21 vs 20/21). Both test-loop scores are below the earlier about 3/5. Release `f6cd1ab` passed `swift test` (230 tests), `Scripts/accept.py` and `Scripts/accept-browser.mjs`, and was installed.

   Earlier results: One whole run of `81d5f0b` on 2027-01-01, marked INVALID because the Mac slept for 30 s: coding 7/10, languages 6/7 (C ran into the time limit), no-change 7/8, test loop 1/5, several 3/5, talk 21/24, big 10/10, wide 4/4, data 7/8, guide 3/3 with and 1/3 without, review 4/10 bugs and 9/9 good changes left alone, direct 8/12, long chat 8/8, plugins 9/10 with and 5/10 without, memory 25/26. The test loop looked worse than the earlier about 3/5, prompting the comparison above.
   `SIRI_EVAL_ONLY=build`, a separate valid run: 10 of 12. Both failures are the memory card game. In the whole run it was also 10 of 12, but one of those passes only said "I could not do this part" (marking a to-do as important); `siri-eval` counts that as a pass.
2. Fixed 2027-01-01: status boxes show the count and the sum, such as "2 · $14.00", when there is a money field. The page check tests it on every tracker. 230 unit tests pass. `Scripts/accept.py` and `Scripts/accept-browser.mjs` passed on the release build; installed.
3. The real default browser was never opened by a test, only the stand-in. Try it once by hand.
4. **Language work started.** Rebuilt `Sources/siri-eval/speaks.swift`: 12 separate tasks covering JavaScript, Python, Rust, Swift, C, C++, Ruby, Perl, Bash and SQL. Only `SIRI_EVAL_ONLY=speaks` selects them, preserving other scores. `SIRI_EVAL_PROVE_SPEAKS=1 .build/release/siri-eval` confirms every check rejects its broken input and accepts a hand-written solution using the real compiler or interpreter (12/12 on this Mac). First valid baseline: 11/12; Swift failed because the edit nested a function. 230 unit tests pass. Short language notes were tested in a separate copy in three valid alternating runs: without notes 10, 9, 10/12; with notes 7, 11, 9/12 (29/36 vs 27/36). The notes were not added. A fresh valid run without notes scored 10/12: Swift nested a whole function inside the old one, and C repeated a similarly nested edit after it was rejected; the other ten passed. Its trace is in `/private/tmp/siri-speaks-fresh.txt`. The supplied trace directory was no longer present when checked. Next: inspect any available traces, investigate failures, and compare changes in alternating runs; keep notes only if they help. The tasks are small and do not prove broad language ability.
5. Calculators: test that results are right, not only that buttons respond.
6. Games, timers, quizzes: ready-made code like the trackers. Until then siri says beforehand that they may not work out, and saves nothing that fails its check.
7. The cause of the repeated reading of `README.md` is not found. Ideas avoid that path now; other requests do not.
8. Building apps works only in the terminal chat, not in editors.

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

0. **In progress on 2026-12-31. A, B and C are done; the numbered list below is next: changing data (item 7), then item 8.** All 184 unit tests pass and the release build works. Three pieces of work:

   **A. Plan-then-do removed, tool fixes kept. Measured.** Two full `siri-eval` runs each, `cebdc46` against the tree at that time (before B and C): several 4/10 to 8/10, test loop 4/10 to 5/10, coding 15/20 to 14/20, languages 13/14 both, talk 44/48 to 45/48. No regression found.

   **B. Big requests go on by themselves. Works for the same change in many files.** `Agent.send` asks `Toolbox.resume(interrupted:)` how to go on after the model stops; the answer is a fresh session with a note about what is done. `SIRI_EVAL_ONLY=big siri-eval` changes one constant in 10 files. Files right, out of 10, on 2026-12-31:

   | Version | Runs | Time |
   |---|---|---|
   | Before | 3, 2, 0, 4; one file damaged | 145 to 256 s |
   | The note names `read_file` and `edit_file` | 9, 8, 10; two files damaged | 81 to 107 s |
   | One file at a time from the start (`firstPart`), more turns for an unchanged file | 9, 10, 10, 10, 10; one file damaged | 36 to 54 s |
   | No whole-file replacement on a file's first turn | 10 in all 8 runs, none damaged | 36 to 73 s |

   Causes, from the traces: told only to "make the change", the model typed the changed file as its reply; in the first part it read up to ten files at once and ran out of memory or tool calls; it sent `edit_file` and a badly retyped `write_file` at the same moment. A file now counts as done only when the app saw it change; otherwise it gets 2 turns, or 3 after an error, and is then named for the user to check.
   Limits: `firstPart` needs a change request with a numbered range, "all", "every", "each" or "both" and at least three named files, and nothing else to do (`oneByOne`), or a rename. Other big requests start with everything at once and go on when they run out of room.

   **C. Direct replies. Measured on 2026-12-31, half of it kept.** Alternating runs with the same code, only `Prompt.swift` swapped:

   | | Old wording | New wording |
   |---|---|---|
   | `direct`, right answers in 4 runs | 29 of 48, about 14 words | 26 of 48, about 9 words |
   | `talk` in 4 runs | 84 of 96, about 36 words | 83 of 96, about 23 words |
   | coding, languages in 2 runs | 16 of 20, 12 of 14 | 17 of 20, 11 of 14 |
   | long chat in 2 runs | 8 and 8 of 8 | 8 and 2 of 8 |

   `talkInstructions` keeps the new wording. `codingInstructions` went back to the wording of `cebdc46`: with the new one the model once answered six questions about files without reading them, all wrong.
   Weak in both: general questions such as "What does git stash do?" often end in "not found in the project". "several: two files" failed in all 4 full runs, because `cart.py` kept the old name after a rename.

   Then, in this order:
   1. Done 2026-12-31: other big requests. `SIRI_EVAL_ONLY=wide` has four: a numbered range without "all", a 900-line file, a rename across the project, four new files. 1 of 4 in two runs before, 4, 4 and 3 of 4 after. The rename went from 80 to 116 s (when the model did it) to 2 s.
      - **The failure after 1 part is explained.** When a prompt or a tool result alone overfills the memory, the framework throws the internal type `GenerativeError`, not `LanguageModelError`, so the `catch` missed it. `isOutOfRoom` knows both. It can only recognize the internal one by its text, so check it after macOS updates.
      - A numbered range counts as "every file".
      - For a rename, a file is done when the old name is gone. A plain rename is done by the app itself (`renameByItself`); each file is still shown and asked about.
      - A long file shows the parts the request names (`partsNamed`). A file seen only in part can not be replaced whole.
      - Warnings about lost functions count per change, not per request.
      Still open: the model sometimes forgets one of several changes and says it is done.
   2. Done 2026-12-31: C measured.
   3. Done 2026-12-31: installed to `~/.local/bin/siri`; approving and rejecting a change through `--acp` works with the installed copy.
   4. Done 2026-12-31: edits that used to fail. No overall gain: in alternating runs "several" gave 21 of 30 against 22 of 30 before, and the test loop 8 of 15 against 9 of 15. Kept because the rename across two files went from 0 to 2 of 4, and because a deleted function no longer goes unnoticed. An empty `oldText` adds to the end of the file; refused, the model replaced the whole file. `lostDefinitions` also notices a lost function when a new one starts with the same line. An edit sent twice is reported as done. When the model looks for a renamed name in a file that only uses it, the error holds the exact edit as one block. Tried and dropped: listing every line that shares a name with the wrong `oldText` (7 of 15). Still open: files that use the old name but that the model never tries to edit.
   5. Done 2026-12-31: `AGENTS.md` and `/review` (`ProjectGuide.swift`, `Agent.review`).
      - Only short list items about code are passed on. With the whole file, the model took "read docs/HANDOFF.md first" as its task: coding 10 of 16 against 15 of 16 without. Now 20 of 24 with and without, and the rules are followed in 8 of 9 tries against 3 of 9 (`SIRI_EVAL_ONLY=guide`; `SIRI_EVAL_GUIDE=<folder>` adds rules to the coding tasks).
      - `/review` fills in a form with three worked examples per changed spot. Asked for a list of bugs, the model found some in every change (0 of 3 good changes left alone). Now 8 of 8 good changes are left alone, but only 4 of 9 bugs are found, and 0 of the 3 that were added after the wording was settled. It is weak; the app says so. Idea: run the examples in the sandbox instead of letting the model guess the result.
      - The third identical look at a file or search is answered with a notice. Test loop 9 of 15 against 5 of 15 in alternating runs, coding equal. `docs/design-v4.md` also lists ideas from Agent S.
   6. Done 2027-01-01: encryption of chats and memories (`Vault.swift`). AES-GCM; the file name is part of the check, so files can not be swapped.
      - The key is a Secure Enclave key, not a Keychain item: the app is unsigned, and the Keychain may ask for the password again after each new build. Different builds can open the same key file without a question.
      - The first start encrypts old plain files. Until that is done the key is called `key.new`, so an interrupted start goes on. `key.lock` keeps two starts from making two keys. Later, plain files are refused.
      - Tried with the real app in a temporary home folder: old files converted, resume, broken key, restored key, changed chat.
      - Not covered: settings (they hold the chosen test commands) and plugins are plain; putting back an older copy of the same chat is not noticed.
   7. Reading done 2027-01-01: `query_data` runs one SELECT on SQLite, CSV, TSV and JSON files inside the project (`DataQuery.swift`). Databases are opened read-only, and SQLite's authorizer refuses everything except reading. Limits: 5 seconds, 50 rows, 200 characters per cell.
      - `SIRI_EVAL_ONLY=data`: 2 of 8 at first, then 8, 7 and 8 of 8. The model wrote good SQL with wrong names and then guessed a number. So the app accepts any table name for a file with one table, adds a forgotten FROM, says which table has a missing column and how to join it, and shows only the top of a long CSV when a question is asked.
      - One more tool does not hurt the rest, in alternating runs: coding 20 of 24 with it and 19 of 24 without, "several" 13 of 15 and 11 of 15. "big" 10 of 10, "wide" 3 of 4.
      - Still open: changing a database (approval each time, and a way to undo). Online databases need passwords and internet access, so ask the user first.
      - Several helpers at once do not make the on-device model faster, measured 2027-01-01: 4 requests took 16.4 s one by one and 15.8 s together. Helpers could still save room in the chat, not time.
      - Code review of `7341b8f..156cba2` on 2027-01-01: 17 findings, all real, all fixed (`ReviewFixTests.swift`). Worth remembering: a rename needs two clear names (`notNames`, and the request must end or go on after the new name); `immutable=1` ignores a leftover `-journal` file and then returned half-written data; `runShell` keeps only the two ends of long output, so use `Git.runWhole` when all of it matters.
      - After the fixes, against the version before, in alternating runs: coding 15 of 16 and 13 of 16, "several" 8 of 10 and 9 of 10, data 20 of 24 and 23 of 24. "big" 10 of 10, "wide" 3 of 4, `/review` 4 of 10 bugs with no false alarm in 9.
      - **Next for data:** in the failed data traces that were compared, both versions got the same results from the database, but the model sometimes copies a number wrongly (20018 became 200, 100 became 1) or picks the wrong row. The app should show the database's own result, or check the reply against it.
   8. Optional second engine, approved by the user on 2026-12-31: a larger model through its API, such as Claude. Off by default, switched on only by the user (`/heavy`), key in the Keychain, cost shown, spending limit. It sends code off the Mac, so say that clearly. `Agent` already takes any `LanguageModel`.
   9. Later, only after the app is finished: plugins (chip design, GIS, car simulation) and a free skill for Agensi. The user creates the account and uploads it.

1. Done 2026-12-30. Long chats went from 3 to 4 of 8 to 8 of 8 in three runs.
2. Done 2026-12-30. Five test-loop cases in `siri-eval`: 1 of 5 before, 3 and 4 of 5 after. Still weak: a bug in an imported file, and code that looks right to the model.
3. Done 2026-12-30. Eight explanation cases in `siri-eval`, three times each: 19 of 48 before, 44 of 48 after. Much of the gain is that it now ends with an offer it can carry out. Still weak: after a rename it often offers to update a call that the change already updated, which the checks do not count.
4. Started 2026-12-30: `siri --acp` works with the real model from a script, both approving and rejecting a change (`ACP.swift`, `ACPTests.swift`). Registered on this Mac on 2026-12-31 for IntelliJ in `~/.jetbrains/acp.json`, and for VS Code and Cursor in the setting `acp.agents`. Next: the user tries it inside each editor. The "ACP Client" extension (`formulahendry.acp-client`) runs custom agents from the setting `acp.agents` in VS Code and Cursor. Xcode 27 accepts custom agents under Settings > Intelligence > Add an Agent, according to the guides of other agents; not tried with this one. Not included yet: loading old chats, native diffs, the test loop.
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
- Do not finish the model's work for it when a later step depends on it. Asked to add a function, the model often sends only the new one. When the app joined it with the old code by itself, the next step, fixing failing tests, fell to 2 of 15 against 7 of 15 in alternating runs: the model had never written the old code out and then searched in circles. Sending the change back is slower and works better.
- Handing the model the changed files and their imports together with the failing tests did not help either: 4 of 15.
- A drop in one run may be chance or real. Compare both versions in turn, at least three runs each, before deciding. Copy each `siri-eval` build to its own file first, and check that the build succeeded.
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
