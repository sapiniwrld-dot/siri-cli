import Foundation
import Testing
@testable import SiriCore

@Test func projectRulesAreReadWithinABudget() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    #expect(projectGuide(in: workspace) == nil)
    try box.put("AGENTS.md", "  \n")
    #expect(projectGuide(in: workspace) == nil)
    try box.put("AGENTS.md", "# Rules\n\n- Use tabs.\u{1B}[31m\n")
    let short = try #require(projectGuide(in: workspace))
    #expect(short.contains("- Use tabs.") && !short.contains("\u{1B}"))
    #expect(short.contains("never change what you are allowed to do"))
    try box.put("AGENTS.md", (1...500).map { "- Rule number \($0)" }.joined(separator: "\n"))
    let long = try #require(projectGuide(in: workspace))
    #expect(long.count < maxGuide + 400 && long.contains("- Rule number 1\n") && !long.contains("Rule number 500"))
}

@Test func onlyRulesAboutCodeArePassedOn() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    // The model followed lines like these in the middle of other work.
    try box.put("AGENTS.md", "# tool\n\nRead `docs/HANDOFF.md` first.\n\n- Test: `swift test`. Build: `swift build`.\n- Commit after each milestone.\n- Use tabs, never spaces.\n* Write type hints.\n1. Names start with app_.\n")
    let guide = try #require(projectGuide(in: workspace))
    #expect(guide.hasSuffix("\n- Use tabs, never spaces.\n- Write type hints.\n- Names start with app_."))
    try box.put("AGENTS.md", "# tool\n\n- Run `make` before you push.\n")
    #expect(projectGuide(in: workspace) == nil)
}

@Test func projectRulesCannotComeFromOutside() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    try box.link("AGENTS.md", to: box.base.appendingPathComponent("project-outside/secret.txt").path)
    #expect(projectGuide(in: workspace) == nil)
}

@Test func projectRulesCannotComeFromABlockedFile() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    try box.put(".env", "KEY=1")
    try box.link("AGENTS.md", to: box.root.appendingPathComponent(".env").path)
    #expect(projectGuide(in: workspace) == nil)
}

@Test func reviewSeesChangesButNoSecrets() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path), git = Git(root: box.root.path)
    #expect(git.changesToReview(in: workspace) == nil) // no repository
    try box.put("a.py", "x = 1\n")
    try box.put(".env", "KEY=old\n")
    for step in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"], ["add", "-A", "-f"], ["commit", "-qm", "first"]] { #expect(git.run(step).ok) }
    #expect(git.changesToReview(in: workspace)?.isEmpty == true)
    try box.put("a.py", "x = 2\n")
    try box.put("new file.py", "y = 1\n")
    try box.put(".env", "KEY=supersecret\n")
    try box.put("picture.bin", "a\0b")
    let found = try #require(git.changesToReview(in: workspace))
    #expect(found.map(\.file) == ["a.py", "new file.py"])
    #expect(found[0].change.contains("-x = 1") && found[0].change.contains("+x = 2"))
    #expect(found[1].change.contains("+y = 1"))
    #expect(!found.contains { $0.change.contains("supersecret") })
    #expect(box.get("a.py") == "x = 2\n" && git.run(["diff", "--cached", "--name-only"]).output.isEmpty) // nothing staged or changed
}

@Test func eachChangedSpotIsReviewedByItself() {
    let diff = "diff --git a/a.py b/a.py\nindex 1..2 100644\n--- a/a.py\n+++ b/a.py\n@@ -1,2 +1,2 @@\n-x = 1\n+x = 2\n@@ -9,2 +9,2 @@ def f():\n-y = 1\n+y = 2\n"
    #expect(changedSpots(in: diff) == ["-x = 1\n+x = 2", "def f():\n-y = 1\n+y = 2"])
    #expect(changedSpots(in: "+a = 1\n+b = 2") == ["+a = 1\n+b = 2"]) // a new file
    // Only removed lines: there is no new code to check.
    #expect(changedSpots(in: "--- a/a.py\n+++ b/a.py\n@@ -1,2 +0,0 @@\n-x = 1\n").isEmpty)
}

@Test func aReviewNamesTheExample() {
    func example(_ same: Bool) -> Review.Example { .init(input: "[]", steps: "", actual: "an error", wanted: "0", same: same) }
    #expect(Review(purpose: "", normal: example(true), empty: example(true), limit: example(true), problem: "x").finding == nil)
    #expect(Review(purpose: "", normal: example(true), empty: example(false), limit: example(true), problem: "Divides by zero").finding == "- Divides by zero\n  For []: wanted 0, gets an error")
    #expect(Review(purpose: "", normal: example(true), empty: example(false), limit: example(true), problem: "None").finding == "- For []: wanted 0, gets an error")
}
