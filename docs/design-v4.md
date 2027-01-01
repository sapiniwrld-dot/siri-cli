# Version 4: workflows from other agents

Workflows adapted from Codex, Claude Code and Google Antigravity. Ideas only; no code is copied. Checked against their public documentation on 2026-12-30.

## Plan-then-do: tried and removed

Measured on 2026-12-30 with the multi-part requests in `siri-eval`. With a plan 7 of 15 passed, directly 6 of 15. After fixes to the tools it was 4 of 10 with a plan and 7 of 10 directly, so it was taken out. The last commit that has it is `cebdc46`. The fixes stayed, because they help direct requests: `edit_file` names missing Python imports, and a change that drops functions goes back twice before the user is asked.

The original design, for reference:

`/plan <request>` writes a short plan. The user reads it, edits the file if needed and types `/go`. The app then gives the model one step at a time, runs the tests after each step and stops when something fails. At the end it explains what was done.

The app controls the order, not the model. The model holds 8,192 tokens and loses track of longer tasks.

| Order | Feature | Adapted from |
|---|---|---|
| removed | `/plan <request>` and `/go`: an editable plan, nothing changes before approval, one step at a time | Claude Code plan mode, Antigravity implementation plan and its Proceed button |
| done | Read the project's `AGENTS.md`, within a small budget | Codex; the other two read it as well |
| done | `/review`: look for bugs in uncommitted changes, change nothing | Codex |
| 4 | Closing walkthrough: files changed, test result, page picture | Antigravity walkthrough |
| 5 | Saved workflows: the user's own `/name` commands from Markdown files | Skills and commands in all three |
| 6 | Hooks: a command of the user's choice after an edit, such as a formatter | All three |

## Rules

- All earlier safety rules stay.
- `AGENTS.md` comes with a project and may be written by a stranger. It is guidance for the model and never changes modes, approvals or limits.
- Hooks and workflows come only from the user's own folder, never from the project, because a downloaded project must not run commands.

## Ideas from Agent S (proposed 2026-12-31, nothing built)

Source: https://github.com/simular-ai/Agent-S, Apache-2.0. Reimplement the ideas in Swift. Any copied text or code must keep its license notice and be credited.

| Order | Idea | In Agent S | Here |
|---|---|---|---|
| 1 | Several attempts, keep the best | S3 runs a task several times and a judge compares the results | Try a change up to three times in temporary copies; tests and syntax checks choose, not the model |
| 2 | Helper sessions | S3 has a separate worker, code agent and reflection agent | A search session reads files and returns a short summary, so the main chat keeps its room |
| 3 | Notice being stuck | S3 reflects on repeated actions | Fixed rules exist for repeated errors; add repeated calls that succeed but change nothing |
| 4 | Improve the tools from failures | S4 evolves the tool interface and keeps what scores best on unseen tasks | By hand: change tool texts from `siri-eval` traces, and hold back some tasks to check that the gain is real |
| 5 | Screen control | All versions | Later, one approved action at a time |

The 8,192-token limit belongs to Apple's model and can not be raised. Separate sessions each get their own 8,192, at the cost of time and of details lost in the summaries.

Left out: parallel agents that change the project, long unattended runs, and Antigravity's workflows as Python scripts written by the model.

## How it is judged

`siri-eval`, before and after each feature. A feature that changes what the model is told stays only if the scores do not drop.
