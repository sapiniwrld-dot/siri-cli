import Foundation
import Testing
@testable import SiriCore

@Test func planModeBlocksEveryChange() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui, mode: .plan)
    try box.put("a.py", "one\n")
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1") == Toolbox.planOnly)
    #expect(await tools.writeFile("new.py", content: "x") == Toolbox.planOnly)
    #expect(await tools.runCommand("touch ran") == Toolbox.planOnly)
    #expect(await tools.readFile("a.py", startLine: nil) == "one")
    #expect(box.get("a.py") == "one\n" && box.get("new.py") == nil && box.get("ran") == nil)
    #expect(ui.asked.withLock { $0.isEmpty })
}

@Test func autoModeAppliesFilesButAsksForCommands() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: .auto)
    try box.put("a.py", "one\n")
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1") == "Edited.")
    #expect(ui.shown.withLock { $0 } == ["edit a.py"])
    #expect(ui.asked.withLock { $0.isEmpty })
    #expect(await tools.undo() == "Restored a.py.")
    #expect(await tools.runCommand("touch ran") == Toolbox.refusal)
    #expect(box.get("ran") == nil)
    #expect(await tools.writeFile(".env", content: "x").contains("blocked"))
}

@Test func autoIsNotAllowedInOrAboveHome() {
    for root in ["/", "/Users", "/Users/me"] {
        let modes = ModeSwitch(root: root, home: "/Users/me")
        #expect(!modes.set(.auto))
        #expect(modes.current == .edit)
        modes.cycle(); #expect(modes.current == .plan)
        modes.cycle(); #expect(modes.current == .edit)
    }
}

@Test func modesCycleInOrder() {
    let modes = ModeSwitch(root: "/Users/me/app", home: "/Users/me")
    let seen = (0..<3).map { _ in modes.cycle(); return modes.current }
    #expect(seen == [.auto, .plan, .edit])
}
