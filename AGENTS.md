# siri-cli

Unofficial terminal coding agent on Apple's on-device model (FoundationModels, macOS 27, Swift 6). No third-party dependencies.

Read `docs/HANDOFF.md` for current status and the next step, then `docs/design.md` for the approved design. The safety rules in the design are requirements.

- Test: `swift test`. Build: `swift build -c release`.
- Write tests first for tools, path checks and approvals. Tests use fakes, never the live model.
- Commit locally after each milestone and update `docs/HANDOFF.md` in the same commit. Push to `origin/main` afterwards; the user asked for this on 2026-12-30. The repository is public, so check for private data first.
- Do not route through Apple's `fm` command to reach the cloud model.
