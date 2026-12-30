import Foundation
import Synchronization
import Testing
@testable import SiriCore

@Test func commandRunsInProjectAndReportsExitCode() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.txt", "hi\n")
    #expect(await tools.runCommand("cat a.txt; echo oops >&2; exit 3") == "[exit code 3]\nhi\noops\n")
}

@Test func refusedCommandDoesNotRun() async throws {
    let box = try Sandbox(), tools = try box.toolbox(FakeUI(answer: false))
    #expect(await tools.runCommand("touch ran") == Toolbox.refusal)
    #expect(box.get("ran") == nil)
}

@Test func previewShowsEveryLineOfTheCommand() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui)
    _ = await tools.runCommand("echo a\nrm b")
    #expect(ui.preview.withLock { $0.prefix(2).map(\.text) } == ["$ echo a", "$ rm b"])
    #expect(await tools.runCommand(String(repeating: "x", count: 3000)).contains("too long"))
}

@Test func timeoutStopsTheCommandAndItsChildren() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let start = ContinuousClock.now
    #expect(await tools.runCommand("(sleep 2; touch late) & sleep 30", timeout: 0.5).contains("stopped after"))
    #expect(ContinuousClock.now - start < .seconds(2))
    try await Task.sleep(for: .seconds(2.2))
    #expect(box.get("late") == nil)
}

@Test func endlessOutputIsCappedAndTimedOut() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let result = await tools.runCommand("yes", timeout: 0.5)
    #expect(result.contains("stopped after"))
    #expect(result.count < Toolbox.maxOutput + 300)
}

@Test func cancellingStopsTheCommand() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let start = ContinuousClock.now
    let task = Task { await tools.runCommand("sleep 30") }
    try await Task.sleep(for: .milliseconds(300))
    task.cancel()
    #expect(await task.value.contains("stopped by the user"))
    #expect(ContinuousClock.now - start < .seconds(5))
}

@Test func commandCannotReadTheTerminal() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    #expect(await tools.runCommand("cat; echo done") == "[exit code 0]\ndone\n")
}
