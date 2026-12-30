import Foundation
import Testing
@testable import SiriCore

@Test func speechSkipsCodeAndSymbols() {
    #expect(spokenText("Done. See **calc.py**.\n```py\nx = 1\n```\nMore at https://a.b/c?d now.") == "Done. See calc.py. More at a link now.")
    #expect(spokenText(String(repeating: "One two. ", count: 200)).count <= 500)
    #expect(spokenText("```\ncode\n```").isEmpty)
}

@Test func picksThePageToShow() throws {
    let box = try Sandbox(), root = box.root.path
    #expect(pageToShow(changed: ["a.py"], root: root) == nil)
    #expect(pageToShow(changed: ["a.py", "site/b.html"], root: root) == "site/b.html")
    #expect(pageToShow(changed: ["style.css"], root: root) == nil)
    try box.put("index.html", "x")
    #expect(pageToShow(changed: ["css/style.css"], root: root) == "index.html")
}

private func repository() throws -> (Sandbox, Git) {
    let box = try Sandbox(), git = Git(root: box.root.path)
    #expect(git.run(["init", "-q", "-b", "main"]).ok)
    for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false"), ("core.hooksPath", "/dev/null")] { _ = git.run(["config", key, value]) }
    try box.put("a.txt", "one\n")
    try box.put("mine.txt", "one\n")
    #expect(git.commit(["a.txt", "mine.txt"], message: "start").ok)
    return (box, git)
}

@Test func commitsOnlyTheGivenFiles() throws {
    let (box, git) = try repository()
    try box.put("a.txt", "two\n")
    try box.put("mine.txt", "unfinished\n")
    try box.put("it's new.txt", "x")
    _ = git.run(["add", "mine.txt"]) // even when already staged
    #expect(git.commit(["a.txt", "it's new.txt"], message: "it's $(touch x) done").text.hasSuffix("it's $(touch x) done"))
    #expect(!git.isClean("mine.txt") && git.isClean("a.txt") && git.isClean("it's new.txt"))
    #expect(box.get("x") == nil)
}

@Test func unsavedUserWorkIsNoticedInAuto() async throws {
    let (box, _) = try repository()
    let tools = try box.toolbox(FakeUI(), mode: .auto)
    try box.put("mine.txt", "one\nunfinished\n")
    for file in ["a.txt", "mine.txt"] {
        _ = await tools.readFile(file, startLine: nil)
        #expect(await tools.editFile(file, oldText: "one", newText: "1") == "Edited.")
    }
    #expect(await tools.mixed == ["mine.txt"])
}

@Test func pushSendsPendingCommitsAndHidesTokens() throws {
    let (box, git) = try repository()
    #expect(git.pending() == nil)
    let remote = box.base.appendingPathComponent("remote.git").path
    _ = git.run(["init", "-q", "--bare", remote])
    _ = git.run(["remote", "add", "origin", remote])
    #expect(git.run(["push", "-q", "-u", "origin", "main"]).ok)
    #expect(git.pending() == nil)
    try box.put("a.txt", "two\n")
    #expect(git.commit(["a.txt"], message: "change").ok)
    #expect(git.pending()?.target == "origin/main" && git.pending()?.commits.count == 1)
    #expect(git.push().ok)
    #expect(git.pending() == nil)
    try box.put("a.txt", "three\n")
    _ = git.commit(["a.txt"], message: "again")
    _ = git.run(["remote", "set-url", "origin", "https://user:token@example.com/x.git"])
    #expect(git.pending()?.address == "https://example.com/x.git")
}

@Test func commitMessagesAreShort() {
    #expect(commitMessage(for: "Fix the\nbug") == "Fix the bug")
    #expect(commitMessage(for: String(repeating: "word ", count: 50)).count == 68)
}
