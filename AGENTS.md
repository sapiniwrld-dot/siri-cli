# siri-cli

Unofficial terminal coding agent on Apple's on-device model (FoundationModels, macOS 27, Swift 6). No third-party dependencies.

Read `docs/HANDOFF.md` for current status and the next step, then `docs/design.md` for the approved design. The safety rules in the design are requirements.

- Test: `swift test`. Build: `swift build -c release`.
- Write tests first for tools, path checks and approvals. Tests use fakes, never the live model.
- Commit locally after each milestone and update `docs/HANDOFF.md` in the same commit. Do not push unless the user asks.
- Do not route through Apple's `fm` command to reach the cloud model.
