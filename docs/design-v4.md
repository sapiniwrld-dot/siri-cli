# Version 4: plan, then do

Workflows adapted from Codex, Claude Code and Google Antigravity. Ideas only; no code is copied. Checked against their public documentation on 2026-12-30.

## The flow

`/plan <request>` writes a short plan. The user reads it, edits the file if needed and types `/go`. The app then gives the model one step at a time, runs the tests after each step and stops when something fails. At the end it explains what was done.

The app controls the order, not the model. The model holds 8,192 tokens and loses track of longer tasks.

| Order | Feature | Adapted from |
|---|---|---|
| 1 | `/plan <request>` and `/go`: an editable plan, nothing changes before approval, one step at a time | Claude Code plan mode, Antigravity implementation plan and its Proceed button |
| 2 | Read the project's `AGENTS.md`, within a small budget | Codex; the other two read it as well |
| 3 | `/review`: look for bugs in uncommitted changes, change nothing | Codex |
| 4 | Closing walkthrough: steps done, files changed, test result, page picture | Antigravity walkthrough |
| 5 | Saved workflows: the user's own `/name` commands from Markdown files | Skills and commands in all three |
| 6 | Hooks: a command of the user's choice after an edit, such as a formatter | All three |

## Rules

- All earlier safety rules stay. A plan approves the order of the work, not the changes: in Manual mode every change still asks.
- The plan is stored outside the project, in `~/.siri-cli/plans`, where the tools can not reach it. The model can not mark or change steps.
- `AGENTS.md` comes with a project and may be written by a stranger. It is guidance for the model and never changes modes, approvals or limits.
- Hooks and workflows come only from the user's own folder, never from the project, because a downloaded project must not run commands.
- A step that changes nothing, is refused or leaves failing tests stops the run.

Left out: parallel agents, long unattended runs, and Antigravity's workflows as Python scripts written by the model.

## How it is judged

`siri-eval` gives the same multi-part requests to the model directly and through a plan. Planning stays only if it does better.
