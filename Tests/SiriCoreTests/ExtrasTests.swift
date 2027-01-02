import Foundation
import Synchronization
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

@Test func pluginsAreReadCheckedAndRemoved() throws {
    let box = try Sandbox(), store = PluginStore(folder: box.base.appendingPathComponent("plugins"))
    try box.put("mine/SKILL.md", "---\nname: brew-tips\ndescription: Coffee\nkeywords: coffee, espresso\n---\nUse 18 g.\n")
    try box.put("mine/run.sh", "echo no")
    let plugin = try PluginStore.read(box.root.appendingPathComponent("mine"))
    try store.add(plugin)
    #expect(store.best(for: "How much coffee?")?.name == "brew-tips")
    #expect(store.best(for: "Fix the bug in stats.py") == nil)
    #expect(!FileManager.default.fileExists(atPath: store.folder.appendingPathComponent("brew-tips/run.sh").path))
    #expect(plugin.added(to: "How much?").hasPrefix("How much?\n"))
    try store.remove("brew-tips")
    #expect(store.best(for: "How much coffee?") == nil)
    #expect(throws: ToolError.self) { try store.remove("cloud") }
    #expect(throws: ToolError.self) { try store.remove("../..") }
    for bad in ["no header", "---\nname: ../x\ndescription: d\n---\ntext", "---\nname: a\n---\ntext", "---\nname: a\ndescription: d\n---\n" + String(repeating: "x", count: 5_000)] {
        #expect(throws: ToolError.self) { try Plugin(markdown: bad) }
    }
}

@Test func builtInPluginsFitAndMatch() {
    let store = PluginStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("no-plugins"))
    #expect(builtInPlugins.allSatisfy { $0.text.count <= Plugin.maxText })
    for (message, name) in [("What is a subnet?", "networking"), ("Set up AWS Lambda", "cloud"), ("how do i ssh into my mac", "remote-access"), ("Draw the architecture", "architecture"),
                            ("Write an ArcPy script that buffers wells", "arcpy"), ("Is GeoJSON longitude first?", "gis"), ("Which UTM zone is Oslo in?", "gis")] {
        #expect(store.best(for: message)?.name == name)
    }
    #expect(store.best(for: "Import the report and support tabs") == nil) // no match inside words
}

@Test func appsOpenOnlyWithApprovalAndSafeFiles() async throws {
    let box = try Sandbox(), launched = Mutex<[[String]]>([])
    try box.put("index.html", "x")
    try box.put("run.command", "x")
    func tools(_ answer: Bool, _ mode: Mode) throws -> Toolbox {
        let workspace = try Workspace(root: box.root.path), modes = ModeSwitch(root: workspace.root)
        modes.set(mode)
        return Toolbox(workspace: workspace, ui: FakeUI(answer: answer), modes: modes) { arguments in launched.withLock { $0.append(arguments) }; return true }
    }
    #expect(try await tools(false, .auto).openApp("Safari", file: nil) == Toolbox.refusal) // asks even in Auto
    #expect(try await tools(true, .plan).openApp("Safari", file: nil) == Toolbox.planOnly)
    let open = try tools(true, .manual)
    #expect(await open.openApp("Terminal", file: "run.command").contains("could run code"))
    #expect(await open.openApp("Safari", file: "../outside.html").hasPrefix("Error"))
    #expect(await open.openApp("No Such App 9", file: nil).contains("No installed app"))
    #expect(launched.withLock { $0.isEmpty })
    #expect(await open.openApp("safari", file: "index.html") == "Opened Safari.")
    #expect(launched.withLock { $0.first?[1].hasSuffix("Safari.app") == true && $0.first?[2].hasSuffix("/index.html") == true })
}

@Test func newsFollowsTheMessage() {
    #expect(withNews([], "hi") == "hi")
    #expect(withNews(["the tests passed"], "hi") == "hi\n\n[Since your last reply: the tests passed]")
}

@Test func theLibraryInAFilePicksThePlugin() {
    let store = PluginStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("no-plugins"))
    #expect(store.best(for: "DENSITY stays 0. Fix density.py", imports: ["os", "arcpy"])?.name == "arcpy")
    #expect(store.best(for: "Convert roads.py to UTM", imports: ["arcpy"])?.name == "arcpy") // closer than "UTM"
    #expect(store.best(for: "Which UTM zone is Oslo in?", imports: [])?.name == "gis")
}

/// Such questions are answered from the notes, without looking through the project.
@Test func factQuestionsDoNotNeedTheProject() {
    for question in ["Can I run ArcPy on my Mac?", "In GeoJSON, which coordinate comes first?", "Which field token gives x and y in an arcpy.da.SearchCursor?", "What is a subnet?"] {
        #expect(asksForFact(question, files: ["notes.txt", "app/main.py"]), "\(question)")
    }
    for question in ["Which port does my app use?", "What does this project deploy to AWS?", "Is notes.txt about GeoJSON?", "What does main do with the subnet?", "Which coordinate system do we use here?",
                     "Where is the subnet set in our code?", "Create a GeoJSON file", "Which subnet is in the config?", "Fix the subnet"] {
        #expect(!asksForFact(question, files: ["notes.txt", "app/main.py"]), "\(question)")
    }
}
