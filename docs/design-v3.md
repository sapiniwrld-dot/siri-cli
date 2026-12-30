# Version 3 proposal (not approved yet)

Ideas adapted from OpenClaw, Hermes Agent, DeepSeek terminal agents and harnesses for small local models. Ideas only; no code is copied. The model is small, so the first items matter most: they catch its mistakes.

| Order | Feature | Adapted from |
|---|---|---|
| 1 | Check syntax of every proposed edit before asking the user. If an edit breaks a file that was valid, send the error back to the model. Parse only, never run the code. | DeepSeek-TUI diagnostics, small-model harnesses |
| 2 | Refuse to edit a file that was not read in this chat | little-coder |
| 3 | Test loop: remember the project's test command, offer to run it after a change, feed failures back, stop after 3 tries. Each run still asks. | Verification loops in coding agents |
| 4 | Skills: short Markdown instructions in `~/.siri-cli/skills`, loaded only when relevant. After a success the app can suggest saving the steps as a skill. | OpenClaw, Hermes |
| 5 | Small project map: file names with their main functions, within a token budget | Aider |
| 6 | IDE access: `siri --acp`, the Agent Client Protocol, for IntelliJ, Xcode and extensions for VS Code | Zed and JetBrains standard |
| 7 | Siri AI tool: a small signed Mac app with an `@AppIntent(.tool)` intent. The user signs in to Xcode first. | Apple's Developer Preview |

Left out on purpose:

- Skills downloaded from public registries. Malicious OpenClaw skills have been reported writing themselves into agent memory.
- Skills or memories saved from file content or command output, and skills saved without the user's `y`.
- Background wake-ups that act while the user is away.

Judge items 1 to 5 with `siri-eval`, at least twice before and after.
