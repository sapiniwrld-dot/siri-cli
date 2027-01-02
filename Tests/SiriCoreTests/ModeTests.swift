import Foundation
import Testing
@testable import SiriCore

@Test func planModeBlocksEveryChange() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui, mode: .plan)
    try box.put("a.py", "one\n")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1") == Toolbox.planOnly)
    #expect(await tools.writeFile("new.py", content: "x") == Toolbox.planOnly)
    #expect(await tools.runCommand("touch ran") == Toolbox.planOnly)
    #expect(await tools.readFile("a.py", startLine: nil) == "one")
    #expect(box.get("a.py") == "one\n" && box.get("new.py") == nil && box.get("ran") == nil)
    #expect(ui.asked.withLock { $0.isEmpty })
}

@Test(arguments: [Mode.edit, .auto]) func filesApplyAtOnceButCommandsAsk(mode: Mode) async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: mode)
    try box.put("a.py", "one\n")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1") == "Edited.")
    #expect(ui.shown.withLock { $0 } == ["edit a.py"])
    #expect(ui.asked.withLock { $0.isEmpty })
    #expect(await tools.undo() == "Restored a.py.")
    #expect(await tools.runCommand("touch ran") == Toolbox.refusal)
    #expect(box.get("ran") == nil)
    #expect(await tools.writeFile(".env", content: "x").contains("blocked"))
}

@Test func onlySafeModesInOrAboveHome() {
    for root in ["/", "/Users", "/Users/me"] {
        let modes = ModeSwitch(root: root, home: "/Users/me")
        #expect(!modes.set(.auto) && !modes.set(.edit))
        #expect(modes.current == .manual)
        modes.cycle(); #expect(modes.current == .plan)
        modes.cycle(); #expect(modes.current == .manual)
    }
}

@Test func modesCycleInOrder() {
    let modes = ModeSwitch(root: "/Users/me/app", home: "/Users/me")
    let seen = (0..<4).map { _ in modes.cycle(); return modes.current }
    #expect(seen == [.edit, .auto, .plan, .manual])
}

@Test func autoRunsOnlyTrustedCommandsByItself() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: .auto)
    #expect(await tools.runCommand("pwd").hasPrefix("[exit code 0]"))
    #expect(ui.asked.withLock { $0.isEmpty })
    await tools.setTestCommand("echo ok", trusted: false)
    #expect(await tools.runTests() == nil) // found, but not agreed to yet
    await tools.setTestCommand("echo ok", trusted: true)
    #expect(await tools.runTests()?.passed == true)
    for command in ["echo ok; touch x", "pwd; rm -rf .", "ls $(touch x)", "git diff --output=x"] { #expect(await tools.runCommand(command) == Toolbox.refusal) }
    #expect(box.get("x") == nil)
}

@Test func otherModesAlwaysAskForTests() async throws {
    for mode in [Mode.manual, .edit] {
        let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: mode)
        await tools.setTestCommand("echo ok", trusted: true)
        #expect(await tools.runTests() == nil)
        #expect(ui.asked.withLock { $0.count } == 1)
    }
}

@Test func sealedCommandsCannotLeaveTheProject() async throws {
    // Outside the temporary folder, which sealed commands may write to.
    let base = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/siri-tests-\(UUID().uuidString)")
    let root = base.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let workspace = try Workspace(root: root.path), modes = ModeSwitch(root: workspace.root)
    modes.set(.auto)
    let tools = Toolbox(workspace: workspace, ui: FakeUI(answer: false), modes: modes)
    let command = "echo a > inside; echo b > ../outside; echo c > .git/hook; /usr/bin/nc -z -w 1 127.0.0.1 22 2>&1; ls ~/.siri-cli; echo done"
    await tools.setTestCommand(command, trusted: true)
    let output = await tools.runTests()?.output ?? ""
    #expect(output.contains("done"))
    #expect(output.components(separatedBy: "not permitted").count - 1 >= 3)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("inside").path))
    #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("outside").path))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".git/hook").path))
}

@Test func testCommandsAreFound() throws {
    let box = try Sandbox()
    #expect(detectTestCommand(in: box.root.path) == nil)
    try box.put("test_a.py", "def test_x(): pass")
    #expect(detectTestCommand(in: box.root.path) == "python3 -m pytest -q")
    try box.put("test_a.py", "import unittest")
    #expect(detectTestCommand(in: box.root.path) == "python3 -m unittest")
    try box.put("package.json", #"{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}"#)
    #expect(detectTestCommand(in: box.root.path) == "python3 -m unittest")
    try box.put("package.json", #"{"scripts":{"test":"vitest"}}"#)
    #expect(detectTestCommand(in: box.root.path) == "npm test")
}

@Test func extremeColorNumbersAreRejected() {
    #expect(Settings.Look(choice: String(Int.min)) == nil)
    #expect(Settings.Look(choice: String(Int.max)) == nil)
    #expect(Settings.Look(choice: "1") == .color)
}
