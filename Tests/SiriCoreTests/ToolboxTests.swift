import Foundation
import Synchronization
import Testing
@testable import SiriCore

final class FakeUI: UserInterface {
    let answer: Bool
    let onAsk: @Sendable () -> Void
    let asked = Mutex<[String]>([])
    let preview = Mutex<[PreviewLine]>([])
    init(answer: Bool = true, onAsk: @escaping @Sendable () -> Void = {}) { self.answer = answer; self.onAsk = onAsk }
    func note(_ text: String) {}
    func output(_ text: String) {}
    let shown = Mutex<[String]>([])
    func show(_ title: String, preview: [PreviewLine]) { shown.withLock { $0.append(title) } }
    func approve(_ title: String, preview lines: [PreviewLine], question: String) -> Bool {
        asked.withLock { $0.append(title) }
        preview.withLock { $0 = lines }
        onAsk()
        return answer
    }
}

/// A project folder next to an "outside" folder, removed after the test.
final class Sandbox: Sendable {
    let base: URL
    var root: URL { base.appendingPathComponent("project") }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("siri-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("project"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("project-outside"), withIntermediateDirectories: true)
        try "secret".write(to: base.appendingPathComponent("project-outside/secret.txt"), atomically: true, encoding: .utf8)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func put(_ name: String, _ text: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func get(_ name: String) -> String? { (try? Data(contentsOf: root.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) } }
    func link(_ name: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: target)
    }
    func toolbox(_ ui: FakeUI = FakeUI(), mode: Mode = .manual) throws -> Toolbox {
        let workspace = try Workspace(root: root.path)
        let modes = ModeSwitch(root: workspace.root)
        modes.set(mode)
        return Toolbox(workspace: workspace, ui: ui, modes: modes)
    }
}

@Test(arguments: ["../project-outside/secret.txt", "/etc/passwd", "~/.ssh/config", "a/../../project-outside/secret.txt", "missing/../../x", ""])
func pathsOutsideAreRefused(path: String) async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    #expect(await tools.readFile(path, startLine: nil).hasPrefix("Error:"))
    #expect(await tools.writeFile(path, content: "x").hasPrefix("Error:"))
    #expect(ui.asked.withLock { $0.isEmpty })
}

@Test func siblingFolderWithSamePrefixIsOutside() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let path = box.base.appendingPathComponent("project-outside/secret.txt").path
    #expect(await tools.readFile(path, startLine: nil).contains("outside the project"))
}

@Test func symlinksCannotEscape() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.link("file", to: "../project-outside/secret.txt")
    try box.link("folder", to: "../project-outside")
    try box.link("dangling", to: "../project-outside/new.txt")
    #expect(await tools.readFile("file", startLine: nil).contains("outside"))
    #expect(await tools.writeFile("folder/new.txt", content: "x").contains("outside"))
    #expect(await tools.writeFile("dangling", content: "x").hasPrefix("Error:"))
    #expect(!FileManager.default.fileExists(atPath: box.base.appendingPathComponent("project-outside/new.txt").path))
    #expect(await !tools.search("secret").contains("secret.txt"))
}

@Test(arguments: [".env", ".ENV", ".env.local", "sub/.env", "server.pem", "id_ed25519", ".git/hooks/pre-commit", ".ssh/config"])
func secretFilesAreBlocked(path: String) async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put(path, "TOKEN=1")
    #expect(await tools.readFile(path, startLine: nil).contains("blocked"))
    #expect(await tools.writeFile(path, content: "x").contains("blocked"))
    #expect(await !tools.search("TOKEN").contains("TOKEN="))
}

@Test func linkToSecretFileIsBlocked() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put(".env", "TOKEN=1")
    try box.link("notes.txt", to: ".env")
    #expect(await tools.readFile("notes.txt", startLine: nil).contains("blocked"))
}

@Test func envExampleIsReadable() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put(".env.example", "TOKEN=")
    #expect(await tools.readFile(".env.example", startLine: nil) == "TOKEN=")
}

@Test func readsLongFilesInParts() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("long.txt", (1...2000).map { "line \($0)" }.joined(separator: "\n"))
    let first = await tools.readFile("long.txt", startLine: nil)
    let next = try #require(first.firstMatch(of: /startLine (\d+) for more/)?.1)
    #expect(await tools.readFile("long.txt", startLine: Int(next)).hasPrefix("line \(next)\n"))
    #expect(first.count < Toolbox.maxOutput + 200)
    #expect(await tools.readFile("long.txt", startLine: 5000).contains("only 2000 lines"))
}

@Test func startLineOnTheFirstPageReadsFromTheTop() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    // The model invents small values, which hid the top of the file from it.
    try box.put("short.txt", (1...20).map { "line \($0)" }.joined(separator: "\n"))
    #expect(await tools.readFile("short.txt", startLine: 10).hasPrefix("line 1\n"))
    #expect(await tools.readFile("short.txt", startLine: 50).hasPrefix("line 1\n")) // past the end of a file that fits
    try box.put("long.txt", (1...2000).map { "line \($0)" }.joined(separator: "\n"))
    let page = await tools.readFile("long.txt", startLine: 10)
    #expect(page.hasPrefix("line 1\n") && page.contains("\nline 10\n"))
    #expect(await tools.readFile("long.txt", startLine: 1500).hasPrefix("line 1500\n"))
}

@Test func binaryFilesAndFoldersAreNotRead() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.bin", "x\0y")
    #expect(await tools.readFile("a.bin", startLine: nil).contains("not a text file"))
    #expect(await tools.readFile(".", startLine: nil).contains("not a file"))
}

@Test func listAndSearchFindFiles() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("b/two.py", "x = 1\nHello = 2\n")
    try box.put("a.py", "pass\n")
    try box.put("node_modules/dep.js", "hello")
    #expect(await tools.listFiles(nil) == "a.py\nb/two.py")
    #expect(await tools.search("hello") == "b/two.py:2: Hello = 2")
}

@Test func approvedEditIsAppliedAndUndone() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("a.py", "one\ntwo\nthree\n")
    chmod(box.root.appendingPathComponent("a.py").path, 0o755)
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "two", newText: "2") == "Edited.")
    #expect(box.get("a.py") == "one\n2\nthree\n")
    #expect(FileManager.default.isExecutableFile(atPath: box.root.appendingPathComponent("a.py").path))
    #expect(ui.preview.withLock { $0.map(\.text) } == ["  1  one", "- 2  two", "+ 2  2", "  3  three"])
    #expect(await tools.undo() == "Restored a.py.")
    #expect(box.get("a.py") == "one\ntwo\nthree\n")
    #expect(await tools.undo().contains("Nothing to undo"))
}

@Test func refusedChangesDoNothing() async throws {
    let box = try Sandbox(), tools = try box.toolbox(FakeUI(answer: false))
    try box.put("a.py", "one\n")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1") == Toolbox.refusal)
    #expect(await tools.writeFile("new.py", content: "x") == Toolbox.refusal)
    #expect(box.get("a.py") == "one\n")
    #expect(box.get("new.py") == nil)
}

@Test func unclearEditsAreRejectedBeforeAsking() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("a.py", "x\nx\n")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "x", newText: "y").contains("2 places"))
    #expect(await tools.editFile("a.py", oldText: "z", newText: "y").contains("not found"))
    #expect(await tools.editFile("a.py", oldText: "", newText: "").contains("empty"))
    #expect(await tools.editFile("a.py", oldText: "x", newText: "x").contains("same"))
    #expect(ui.asked.withLock { $0.isEmpty })
}

@Test func fileChangedDuringApprovalIsLeftAlone() async throws {
    let box = try Sandbox()
    try box.put("a.py", "one\n")
    let tools = try box.toolbox(FakeUI { try? box.put("a.py", "one\nmine\n") })
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "one", newText: "1").contains("changed while waiting"))
    #expect(box.get("a.py") == "one\nmine\n")
}

@Test func folderSwappedForLinkDuringApprovalIsCaught() async throws {
    let box = try Sandbox()
    try box.put("sub/keep.txt", "x")
    let tools = try box.toolbox(FakeUI {
        try? FileManager.default.removeItem(at: box.root.appendingPathComponent("sub"))
        try? box.link("sub", to: "../project-outside")
    })
    #expect(await tools.writeFile("sub/new.txt", content: "x").contains("outside"))
}

@Test func undoKeepsLaterUserEdits() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    #expect(await tools.writeFile("dir/new.py", content: "a") == "Created.")
    try box.put("dir/new.py", "mine")
    #expect(await tools.undo().contains("left alone"))
    #expect(box.get("dir/new.py") == "mine")
}

@Test func undoRemovesCreatedFile() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    _ = await tools.writeFile("new.py", content: "a")
    #expect(await tools.undo() == "Removed new.py.")
    #expect(box.get("new.py") == nil)
}

@Test func windowsLineBreaksSurviveEdits() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("w.txt", "a\r\nb\r\nc\r\n")
    _ = await tools.readFile("w.txt", startLine: nil)
    #expect(await tools.editFile("w.txt", oldText: "a\nb", newText: "a\nB") == "Edited.")
    #expect(box.get("w.txt") == "a\r\nB\r\nc\r\n")
    try box.put("mixed.txt", "a\r\nb\n")
    _ = await tools.readFile("mixed.txt", startLine: nil)
    #expect(await tools.editFile("mixed.txt", oldText: "a", newText: "A").contains("mixes"))
}

@Test func longPreviewSaysWhatIsHidden() {
    let lines = diff(from: "", to: (1...250).map(String.init).joined(separator: "\n"))
    #expect(lines.last?.text == "WARNING: 50 more lines not shown")
}

@Test func approverRefusesWithoutTerminal() {
    let terminal = Terminal()
    guard !terminal.isInteractive else { return }
    #expect(!Approver(terminal: terminal, reader: LineReader()).approve("x", preview: [], question: "Apply?"))
}

@Test func toolCallsAreLimitedPerRequest() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "x")
    for _ in 0..<Toolbox.maxCalls { #expect(await tools.listFiles(nil) == "a.py") }
    #expect(await tools.readFile("a.py", startLine: nil).contains("tool limit"))
    await tools.beginRequest()
    #expect(await tools.listFiles(nil) == "a.py")
}

@Test func editThatWouldDuplicateCodeIsTrimmed() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "def f(w, h):\n    return w * h\n\nprint(f(2, 3))\n")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "def f(w, h):", newText: "def area(w, h):\n    return w * h") == "Edited.")
    #expect(box.get("a.py") == "def area(w, h):\n    return w * h\n\nprint(f(2, 3))\n")
    // Adding a line before an unrelated one is still fine.
    #expect(await tools.editFile("a.py", oldText: "def area(w, h):\n", newText: "def area(w, h):\n    print(w)\n") == "Edited.")
    #expect(box.get("a.py") == "def area(w, h):\n    print(w)\n    return w * h\n\nprint(f(2, 3))\n")
}

@Test func filesMustBeReadBeforeEditing() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("a.txt", "one\n")
    #expect(await tools.editFile("a.txt", oldText: "one", newText: "1").contains("read_file"))
    #expect(await tools.writeFile("a.txt", content: "x").contains("read_file"))
    _ = await tools.readFile("a.txt", startLine: nil)
    try box.put("a.txt", "one\ntwo\n")
    #expect(await tools.editFile("a.txt", oldText: "one", newText: "1").contains("changed since"))
    _ = await tools.readFile("a.txt", startLine: nil)
    #expect(await tools.editFile("a.txt", oldText: "one", newText: "1") == "Edited.")
    #expect(await tools.editFile("a.txt", oldText: "two", newText: "2") == "Edited.") // its own edit counts as seen
    await tools.beginChat()
    #expect(await tools.editFile("a.txt", oldText: "2", newText: "3").contains("read_file"))
}

@Test func brokenCodeGoesBackThenTheUserDecides() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: .auto)
    let good = "def greet(name):\n    return name\n"
    try box.put("g.py", good)
    _ = await tools.readFile("g.py", startLine: nil)
    for _ in 0..<2 {
        #expect(await tools.editFile("g.py", oldText: "def greet(name):", newText: "def greet(name=").contains("syntax error"))
    }
    #expect(ui.asked.withLock { $0.isEmpty })
    // Third time: asks even in Auto mode, with a warning.
    #expect(await tools.editFile("g.py", oldText: "def greet(name):", newText: "def greet(name=") == Toolbox.refusal)
    #expect(ui.preview.withLock { $0.last?.text.contains("syntax error") } == true)
    #expect(box.get("g.py") == good)
    #expect(await tools.changed.isEmpty)
}

@Test func alreadyBrokenFilesCanStillBeEdited() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.json", "{ // note\n \"port\": 1 }")
    _ = await tools.readFile("a.json", startLine: nil)
    #expect(await tools.editFile("a.json", oldText: "1", newText: "2") == "Edited.")
    #expect(await tools.changed == ["a.json"])
}

@Test(arguments: [("a.py", "x = 1\n", "x = = 1\n"), ("a.json", "[1]", "[1"), ("a.swift", "let x = 1\n", "let = {\n"), ("a.sh", "if true; then echo; fi\n", "if true; then\n")])
func syntaxIsChecked(name: String, good: String, bad: String) {
    #expect(syntaxProblem(in: good, name: name) == nil)
    #expect(syntaxProblem(in: bad, name: name) != nil)
}

@Test func syntaxCheckNeverRunsTheCode() throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent("siri-ran-\(UUID().uuidString)")
    #expect(syntaxProblem(in: "open('\(marker.path)', 'w')\n", name: "a.py") == nil)
    #expect(syntaxProblem(in: "touch '\(marker.path)'\n", name: "a.sh") == nil)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    #expect(syntaxProblem(in: "anything", name: "a.txt") == nil)
}

@Test func oneRequestCannotReturnTooMuchText() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for name in ["big.txt"] + (0..<6).map({ "big\($0).txt" }) { try box.put(name, String(repeating: "some words here\n", count: 2_000)) }
    await tools.beginRequest()
    var total = 0
    for n in 0..<6 {
        let text = await tools.readFile("big\(n).txt", startLine: nil)
        #expect(text.contains("Use startLine"))
        total += text.count
    }
    #expect(total < Toolbox.maxRequestOutput + 5_000)
    #expect(await tools.resume(interrupted: true) != .stop)
    await tools.beginRequest()
    #expect(await tools.readFile("big.txt", startLine: nil).count > 5_000)
}

@Test func changesThatDropAFunctionGoBackThenTheUserDecides() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: .auto)
    let code = "def average(xs):\n    return sum(xs) / len(xs)\n"
    try box.put("stats.py", code)
    _ = await tools.readFile("stats.py", startLine: nil)
    let lost = await tools.writeFile("stats.py", content: "def largest(xs):\n    return max(xs)\n")
    #expect(lost.hasPrefix("Error:") && lost.contains("average"))
    // The model copies well, so the error holds the complete text to send.
    #expect(lost.contains(code + "\ndef largest(xs):\n    return max(xs)\n"))
    #expect(await tools.writeFile("stats.py", content: "def largest(xs):\n    return max(xs)\n").hasPrefix("Error:"))
    #expect(ui.asked.withLock { $0.isEmpty })
    // Third time: asks even in Auto mode, with a warning.
    #expect(await tools.editFile("stats.py", oldText: code, newText: "def largest(xs):\n    return max(xs)\n") == Toolbox.refusal)
    #expect(ui.preview.withLock { $0.last?.text.contains("keeps average") == true })
    #expect(box.get("stats.py") == code)
    // Keeping the function is fine, and so is a new request.
    #expect(await tools.writeFile("stats.py", content: code + "\ndef largest(xs):\n    return max(xs)\n") == "Edited.")
}

@Test func lostDefinitionsAreFound() {
    let two = "def a():\n    return 1\n\ndef b():\n    return 2\n"
    #expect(lostDefinitions(from: two, to: "def b():\n    return 2\n") == ["a"])
    #expect(lostDefinitions(from: two, to: two + "def c():\n    return 3\n").isEmpty)
    #expect(lostDefinitions(from: two, to: two.replacing("return 1", with: "return 9")).isEmpty)
    #expect(lostDefinitions(from: "def f(w, h):\n    return w * h\n", to: "def area(w, h):\n    return w * h\n").isEmpty) // renamed
    #expect(lostDefinitions(from: "export async function go() {\n  run();\n}\n", to: "") == ["go"])
    #expect(lostDefinitions(from: "public func go() {\n  run()\n}\n", to: "") == ["go"])
    #expect(lostDefinitions(from: "# def of a class that is old\nx = 1\n", to: "x = 2\n").isEmpty)
}

@Test func codeRepeatedAfterTheEditIsNotDuplicated() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "def a():\n    return 1\n\ndef b():\n    return 2\n\ndef c():\n    return 3\n")
    _ = await tools.readFile("a.py", startLine: nil)
    // newText covers b as well, although oldText does not.
    #expect(await tools.editFile("a.py", oldText: "def a():\n    return 1", newText: "def a():\n    return 9\n\ndef b():\n    return 2") == "Edited.")
    #expect(box.get("a.py") == "def a():\n    return 9\n\ndef b():\n    return 2\n\ndef c():\n    return 3\n")
    // Blank lines in between do not matter.
    #expect(await tools.editFile("a.py", oldText: "def a():\n    return 9", newText: "def a():\n    return 9 + 1\ndef b():\n    return 2\n") == "Edited.")
    #expect(box.get("a.py")?.hasPrefix("def a():\n    return 9 + 1\n\ndef b():\n    return 2\n\ndef c():") == true)
    // A changed copy of the next lines is still unclear, so it goes back.
    #expect(await tools.editFile("a.py", oldText: "def a():\n    return 9 + 1", newText: "def a():\n    return 1\n\ndef b():\n    return 7").contains("duplicate"))
}

@Test func functionsGoWithoutAFussWhenTheUserAskedForIt() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui, mode: .auto)
    try box.put("a.py", "def a():\n    return 1\n\ndef b():\n    return 2\n")
    await tools.beginRequest(mayRemove: asksToRemove("Please delete a() from a.py"))
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "def a():\n    return 1\n\n", newText: "") == "Edited.")
    #expect(ui.asked.withLock { $0.isEmpty })
    #expect(asksToRemove("Replace f with g") && asksToRemove("rewrite this file"))
    #expect(!asksToRemove("Add a function largest(xs)") && !asksToRemove("fix the address"))
}

@Test func theSameErrorOverAndOverEndsTheRequest() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "x = 1\n")
    _ = await tools.readFile("a.py", startLine: nil)
    for _ in 0..<2 { #expect(await tools.editFile("a.py", oldText: "y", newText: "z").contains("not found")) }
    #expect(await tools.editFile("a.py", oldText: "y", newText: "z").contains("Stop calling tools"))
    #expect(await tools.readFile("a.py", startLine: nil).contains("Stop calling tools"))
    await tools.beginRequest()
    #expect(await tools.readFile("a.py", startLine: nil) == "x = 1")
}

@Test func textThatDiffersOnlyInSpacingIsHandedBackExactly() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "def add(a, b):\n    return a - b\n\nx = 1\n")
    _ = await tools.readFile("a.py", startLine: nil)
    let answer = await tools.editFile("a.py", oldText: "def add(a, b): return a - b", newText: "def add(a, b): return a + b")
    #expect(answer.hasPrefix("Error:") && answer.hasSuffix("\ndef add(a, b):\n    return a - b"))
    #expect(await tools.editFile("a.py", oldText: "nothing like it", newText: "y").contains("Copy it exactly"))
}

@Test func missingImportsAreNamedAfterAnEdit() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("greet.py", "def greet(name):\n    return 'Hello ' + name\n")
    try box.put("main.py", "def start():\n    return 'hi'\n")
    _ = await tools.readFile("main.py", startLine: nil)
    let answer = await tools.editFile("main.py", oldText: "'hi'", newText: "greet('Sam')")
    #expect(answer.hasPrefix("Edited.") && answer.contains("from greet import greet"))
    #expect(await tools.editFile("main.py", oldText: "def start():", newText: "from greet import greet\n\ndef start():") == "Edited.")
}

@Test func onlyRealMissingImportsAreReported() {
    let other = [(path: "lib/util.py", text: "def go(x):\n    return x\n\nclass Box:\n    def open(self):\n        pass\n")]
    #expect(missingImports(in: "go(1)\n", name: "main.py", others: other) == ["from lib.util import go"])
    #expect(missingImports(in: "go(1)\n", name: "lib/main.py", others: other) == ["from util import go"]) // same folder
    for fine in ["from lib.util import go\ngo(1)\n", "from lib.util import *\ngo(1)\n", "def go(): pass\ngo()\n", "x.go(1)\n", "open('f')\n", "# go(1)\n", "def run(go):\n    go(1)\n", "go = print\ngo(1)\n"] {
        #expect(missingImports(in: fine, name: "main.py", others: other).isEmpty, "\(fine)")
    }
    #expect(missingImports(in: "go(1)\n", name: "main.py", others: other + [(path: "b.py", text: "def go(): pass\n")]).isEmpty) // unclear which one
}

@Test func bigRequestsGoOnWhileTheyGetSomethingDone() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.txt", "one\n")
    await tools.beginRequest()
    #expect(await tools.resume(interrupted: false) == .done)
    #expect(await tools.resume(interrupted: true) != .stop) // nothing changed yet, one more try
    #expect(await tools.resume(interrupted: true) == .stop)
    _ = await tools.readFile("a.txt", startLine: nil)
    #expect(await tools.editFile("a.txt", oldText: "one", newText: "two") == "Edited.")
    #expect(await tools.resume(interrupted: false) == .done)
    guard case .with(let note) = await tools.resume(interrupted: true) else { Issue.record("does not go on"); return }
    #expect(note.contains("Edited a.txt") && note.contains("two"))
    // The fresh session has to read the file again.
    #expect(await tools.editFile("a.txt", oldText: "two", newText: "three").contains("read_file"))
    // No progress since the last part.
    #expect(await tools.resume(interrupted: true) == .stop)
    await tools.beginRequest()
    #expect(await tools.resume(interrupted: true) != .stop)
}

@Test func runningOutOfToolCallsGoesOnButRepeatedErrorsDoNot() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest()
    #expect(await tools.writeFile("new.txt", content: "x\n") == "Created.")
    for _ in 0..<Toolbox.maxCalls { _ = await tools.listFiles(nil) }
    guard case .with = await tools.resume(interrupted: false) else { Issue.record("does not go on"); return }
    #expect(await tools.listFiles(nil) == "new.txt") // calls are allowed again
    #expect(await tools.writeFile("b.txt", content: "x\n") == "Created.")
    for _ in 0..<5 { _ = await tools.readFile("missing.txt", startLine: nil) }
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func filesNamedInARequestAreFound() {
    let files = ["a.py", "part1.py", "part2.py", "part3.py", "part10.py", "x/util.py", "y/util.py", "x/one.py", "img/shot01.png", "img/shot02.png"]
    #expect(namedFiles(in: "Change LIMIT in part1.py to part10.py.", files: files) == ["part1.py", "part2.py", "part3.py", "part10.py"])
    #expect(namedFiles(in: "fix part1-3.py", files: files) == ["part1.py", "part2.py", "part3.py"])
    #expect(namedFiles(in: "Fix `a.py` and one.py", files: files) == ["a.py", "x/one.py"])
    #expect(namedFiles(in: "Fix util.py", files: files).isEmpty) // unclear which one
    #expect(namedFiles(in: "Fix x/util.py", files: files) == ["x/util.py"])
    #expect(namedFiles(in: "Rename img/shot01.png to img/shot02.png", files: files).count == 2)
    #expect(namedFiles(in: "Add a function from 1 to 10", files: files).isEmpty)
}

@Test func missedFilesAreNotForgotten() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for name in ["a.txt", "b.txt"] { try box.put(name, "one\n") }
    await tools.beginRequest("Change one to two in a.txt and b.txt")
    #expect(await tools.resume(interrupted: false) == .done) // a question or a refusal to act
    _ = await tools.readFile("a.txt", startLine: nil)
    _ = await tools.editFile("a.txt", oldText: "one", newText: "two")
    guard case .with(let note) = await tools.resume(interrupted: false) else { Issue.record("forgets b.txt"); return }
    #expect(note.contains("only on b.txt"))
    // Without the tool names the model types the new file as its reply.
    #expect(note.contains("read_file") && note.contains("edit_file"))
    // The finished file stays as it is while b.txt has its turn.
    _ = await tools.readFile("a.txt", startLine: nil)
    #expect(await tools.editFile("a.txt", oldText: "two", newText: "six").contains("Work only on b.txt"))
    // Not changed yet: a few more turns, then an end without an error.
    for _ in 1...2 {
        guard case .with(let again) = await tools.resume(interrupted: true) else { Issue.record("gives up on b.txt"); return }
        #expect(again.contains("b.txt is not changed yet") && again.contains("edit_file"))
    }
    #expect(await tools.resume(interrupted: true) == .done)
    #expect(box.get("a.txt") == "two\n")
}

@Test func aFileOnlyReadCountsUnlessAllFilesAreMeant() async throws {
    for (request, goesOn) in [("Change a.txt to match b.txt", false), ("Change one to two in both a.txt and b.txt", true)] {
        let box = try Sandbox(), tools = try box.toolbox()
        for name in ["a.txt", "b.txt"] { try box.put(name, "one\n") }
        await tools.beginRequest(request)
        for name in ["a.txt", "b.txt"] { _ = await tools.readFile(name, startLine: nil) }
        _ = await tools.editFile("a.txt", oldText: "one", newText: "two")
        #expect((await tools.resume(interrupted: false) != .done) == goesOn)
    }
}

@Test func aRefusalEndsTheRequest() async throws {
    let box = try Sandbox(), tools = try box.toolbox(FakeUI(answer: false))
    for name in ["a.txt", "b.txt"] { try box.put(name, "one\n") }
    await tools.beginRequest("Change one to two in a.txt and b.txt")
    _ = await tools.readFile("a.txt", startLine: nil)
    #expect(await tools.editFile("a.txt", oldText: "one", newText: "two") == Toolbox.refusal)
    #expect(await tools.resume(interrupted: true) == .stop)
}

@Test func filesThatDoNotFitWaitForTheNextPart() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let files = (1...4).map { "f\($0).txt" }
    for name in files { try box.put(name, String(repeating: "word \(name)\n", count: 390)) }
    await tools.beginRequest("Change " + files.joined(separator: ", "))
    var last = ""
    for name in files { last = await tools.readFile(name, startLine: nil) }
    #expect(last.hasPrefix("Not read"))
    #expect(await tools.writeFile("new.txt", content: "x") == "Created.")
    guard case .with(let note) = await tools.resume(interrupted: false) else { Issue.record("does not go on"); return }
    #expect(note.contains("only on f1.txt")) // read, but not changed yet
    #expect(await tools.readFile("f1.txt", startLine: nil).hasPrefix("word"))
}

@Test func filesThatMustStayAreNeverHandedOut() async throws {
    for request in ["Fix one in a.txt, but don't touch b.txt", "Change a.txt like in b.txt", "Run a.txt and b.txt", "Change one in a.txt only, not in b.txt"] {
        let box = try Sandbox(), tools = try box.toolbox()
        for name in ["a.txt", "b.txt"] { try box.put(name, "one\n") }
        await tools.beginRequest(request)
        _ = await tools.readFile("a.txt", startLine: nil)
        _ = await tools.editFile("a.txt", oldText: "one", newText: "two")
        #expect(await tools.resume(interrupted: false) == .done, "\(request)")
    }
}

@Test func commandsAreRememberedAcrossParts() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest("Run it, then change things")
    _ = await tools.runCommand("echo hello")
    guard case .with(let note) = await tools.resume(interrupted: true) else { Issue.record("does not go on"); return }
    #expect(note.contains("Ran echo hello [exit code 0]") && note.contains("do not do it again"))
}

@Test func questionsAreNotTurnedIntoChanges() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest("How does parser.py work?")
    guard case .with(let note) = await tools.resume(interrupted: true) else { Issue.record("does not go on"); return }
    #expect(note.contains("only if the request asks") && !note.contains("finish the change"))
}

@Test func longPastesDoNotStallNameSearch() {
    let begun = Date.now
    #expect(namedFiles(in: String(repeating: "a1", count: 20_000) + " " + String(repeating: "7", count: 20_000), files: ["a.py"]).isEmpty)
    #expect(Date.now.timeIntervalSince(begun) < 3)
    #expect(namedFiles(in: "Rename step1.py to step4.py", files: ["step1.py", "step2.py", "step4.py"]) == ["step1.py", "step4.py"])
}

@Test func packagesImportByFullPath() {
    let other = [(path: "app/__init__.py", text: ""), (path: "app/b.py", text: "def helper():\n    return 1\n")]
    #expect(missingImports(in: "helper()\n", name: "app/a.py", others: other) == ["from app.b import helper"])
}

@Test func theSameChangeInManyFilesGoesOneByOneFromTheStart() async throws {
    let box = try Sandbox(), tools = try box.toolbox(), names = ["a.txt", "b.txt", "c.txt"]
    for name in names { try box.put(name, "one\n") }
    await tools.beginRequest("Change one to two in all files: a.txt, b.txt and c.txt")
    var note = try #require(await tools.firstPart())
    for (index, name) in names.enumerated() {
        #expect(note.contains("only on \(name)") && note.contains("edit_file"))
        // Others have to wait, and a typed copy replaces the file neither before nor after the edit.
        _ = await tools.readFile(name, startLine: nil)
        #expect(await tools.writeFile(name, content: "tow\n").contains("edit_file"))
        #expect(await tools.editFile(names[(index + 1) % 3], oldText: "one", newText: "six").contains("Work only on \(name)"))
        #expect(await tools.editFile(name, oldText: "one", newText: "two") == "Edited.")
        #expect(await tools.writeFile(name, content: "tow\n").contains("already changed"))
        let next = await tools.resume(interrupted: false)
        if index == 2 { #expect(next == .done) } else if case .with(let text) = next { note = text } else { Issue.record("stops early") }
    }
    #expect(names.allSatisfy { box.get($0) == "two\n" })
}

@Test func otherRequestsStartAsUsual() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for name in ["a.txt", "b.txt", "c.txt"] { try box.put(name, "one\n") }
    for request in ["Do all files a.txt, b.txt and c.txt need a change?", "Change a.txt to match b.txt and c.txt", "Change all of a.txt and b.txt", "Change all of a.txt, b.txt, c.txt, then create d.txt", "Read all of a.txt, b.txt, c.txt", "Change all but not a.txt, b.txt, c.txt"] {
        await tools.beginRequest(request)
        #expect(await tools.firstPart() == nil, "\(request)")
    }
}

@Test func aFileThatNeverChangesDoesNotHoldUpTheOthers() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for name in ["a.txt", "b.txt", "c.txt"] { try box.put(name, "one\n") }
    await tools.beginRequest("Change one to two in all of a.txt, b.txt and c.txt")
    _ = await tools.firstPart()
    #expect(await tools.writeFile("new.txt", content: "x\n") == "Created.") // new files are fine
    var parts = 1
    while case .with = await tools.resume(interrupted: false) { parts += 1; try #require(parts < 20) }
    #expect(parts == 6) // two turns each
}

@Test func aCopyOfOtherFunctionsIsNotPutInPlaceOfOneLine() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let rest = "\ndef first(x):\n    return x\n\ndef a(x):\n    return x + 1\n\ndef b(x):\n    return x + 2\n"
    try box.put("n.py", "LIMIT = 10\n" + rest)
    _ = await tools.readFile("n.py", startLine: nil)
    let answer = await tools.editFile("n.py", oldText: "LIMIT = 10", newText: "LIMIT = 25\n\ndef a(x):\n    return x + 1\n\ndef b(x):\n    return x + 2\n\nLAST = 1")
    #expect(answer.contains("repeats a, b"))
    #expect(box.get("n.py") == "LIMIT = 10\n" + rest)
    #expect(await tools.editFile("n.py", oldText: "LIMIT = 10", newText: "LIMIT = 25") == "Edited.")
    // Two types may well have the same method.
    #expect(repeatedDefinitions(in: "class A:\n    def close(self):\n        pass\n", replaced: "", replacement: "class B:\n    def close(self):\n        pass\n") == ["close"])
}

@Test func listingAFileSaysWhatItIs() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.txt", "one\n")
    #expect(await tools.listFiles("a.txt").contains("Call read_file"))
}

@Test func anEmptyOldTextAddsToTheEndOfTheFile() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("calc.py", "def add(a, b):\n    return a + b\n")
    #expect(await tools.editFile("calc.py", oldText: "", newText: "x = 1").contains("read_file")) // not read yet
    _ = await tools.readFile("calc.py", startLine: nil)
    #expect(await tools.editFile("calc.py", oldText: "", newText: "def double(x):\n    return x * 2") == "Edited.")
    #expect(box.get("calc.py") == "def add(a, b):\n    return a + b\n\ndef double(x):\n    return x * 2\n")
    #expect(ui.asked.withLock { $0.count } == 1) // asks like every other change
    #expect(await tools.editFile("calc.py", oldText: "", newText: "def add(a, b):\n    return 0").contains("already has add"))
    #expect(await tools.editFile("calc.py", oldText: "", newText: " \n").hasPrefix("Error:"))
}

@Test func aFunctionIsLostEvenIfAnotherStartsTheSame() {
    let old = "def average(xs):\n    if not xs:\n        return 0\n\ndef largest(xs):\n    if not xs:\n        return 0\n"
    #expect(lostDefinitions(from: old, to: "def smallest(xs):\n    if not xs:\n        return 0\n") == ["largest"] || lostDefinitions(from: old, to: "def smallest(xs):\n    if not xs:\n        return 0\n") == ["average"])
    #expect(lostDefinitions(from: old, to: old + "\ndef smallest(xs):\n    if not xs:\n        return 0\n").isEmpty)
    #expect(lostDefinitions(from: old, to: old.replacing("average", with: "mean").replacing("largest", with: "biggest")).isEmpty) // renamed
}

@Test func aRenameInAnotherFileGetsTheExactEdits() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("cart.py", "from tax import RATE\n\ndef total(price):\n    return price * (1 + RATE)\n")
    _ = await tools.readFile("cart.py", startLine: nil)
    // RATE is set in tax.py, so this line is not here.
    let answer = await tools.editFile("cart.py", oldText: "RATE = 0.05", newText: "TAX_RATE = 0.5")
    #expect(answer.hasSuffix("oldText:\nfrom tax import RATE\n\ndef total(price):\n    return price * (1 + RATE)\nnewText:\nfrom tax import TAX_RATE\n\ndef total(price):\n    return price * (1 + TAX_RATE)"))
    #expect(renamed(from: "RATE = 1", to: "TAX_RATE = 2")! == ("RATE", "TAX_RATE"))
    #expect(renamed(from: "a + b", to: "c + d") == nil) // not clear which is which
    #expect(renamed(from: "RATE = 1", to: "RATE = 2") == nil)
}

@Test func anEditSentTwiceIsReportedAsDone() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("calc.py", "def add(a, b):\n    return a - b\n")
    _ = await tools.readFile("calc.py", startLine: nil)
    #expect(await tools.editFile("calc.py", oldText: "return a - b", newText: "return a + b") == "Edited.")
    #expect(await tools.editFile("calc.py", oldText: "return a - b", newText: "return a + b").contains("already has this change"))
}

@Test func everyKindOfFullMemoryIsRecognized() {
    // The framework throws this undocumented type when a prompt or a tool result
    // alone is too big. Its text, taken from a real run:
    struct GenerativeError: Error, CustomDebugStringConvertible { var debugDescription: String }
    #expect(isOutOfRoom(GenerativeError(debugDescription: "Provided 9,168 tokens, but the maximum allowed is 8,192.::inferenceFailed::leaves no room to generate within the model's 8192-token context window")))
    #expect(!isOutOfRoom(GenerativeError(debugDescription: "The model is missing.")))
    #expect(!isOutOfRoom(CancellationError()))
    #expect(explain(GenerativeError(debugDescription: "Provided 9 tokens, but the maximum allowed is 8.")).contains("one file"))
}

@Test func aNumberedRangeMeansEveryFile() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for n in 1...3 { try box.put("p\(n).txt", "one\n") }
    await tools.beginRequest("Set one to two in p1.txt to p3.txt.")
    #expect(await tools.firstPart()?.contains("only on p1.txt") == true)
}

@Test func aRenameCoversEveryFileThatUsesTheName() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("util.py", "def helper(x):\n    return x\n")
    try box.put("use.py", "from util import helper\n\nprint(helper(1))\n")
    try box.put("other.py", "helpers = 1\n")
    await tools.beginRequest("Rename the function helper to assist in the whole project and improve the code.")
    let first = try #require(await tools.firstPart())
    #expect(first.contains("only on use.py") && first.contains("every helper") && first.contains("newText assist"))
    _ = await tools.readFile("use.py", startLine: nil)
    #expect(await tools.editFile("use.py", oldText: "import helper", newText: "import assist") == "Edited.")
    // Changed, but the old name is still there.
    guard case .with(let again) = await tools.resume(interrupted: false) else { Issue.record("stops early"); return }
    #expect(again.contains("use.py still contains helper"))
    _ = await tools.readFile("use.py", startLine: nil)
    #expect(await tools.editFile("use.py", oldText: "print(helper(1))", newText: "print(assist(1))") == "Edited.")
    guard case .with(let next) = await tools.resume(interrupted: false) else { Issue.record("forgets util.py"); return }
    #expect(next.contains("only on util.py"))
    _ = await tools.readFile("util.py", startLine: nil)
    #expect(await tools.editFile("util.py", oldText: "def helper", newText: "def assist") == "Edited.")
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func renamesAreRecognized() {
    #expect(renameAsked(in: "Rename the function `helper` to `assist`.")! == ("helper", "assist"))
    #expect(renameAsked(in: "In area.py rename f to area, including where it is called.")! == ("f", "area"))
    #expect(renameAsked(in: "please rename class Foo to Bar")! == ("Foo", "Bar"))
    for other in ["Rename step1.py to step4.py", "Rename it", "Change a to b", "How do I rename a branch to main?", "Rename a to a"] { #expect(renameAsked(in: other) == nil, "\(other)") }
}

@Test func aRenameThatNeverFinishesStillEnds() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    for name in ["a.py", "b.py"] { try box.put(name, "helper = 1\n") }
    await tools.beginRequest("Rename helper to assist everywhere and improve it")
    _ = await tools.firstPart()
    var parts = 1
    while case .with = await tools.resume(interrupted: true) { parts += 1; try #require(parts < 20) }
    #expect(parts <= 6)
    // A file that has to stay is not handed out.
    await tools.beginRequest("Rename helper to assist, but do not touch b.py")
    #expect(await tools.firstPart() == nil)
}

@Test func anAskedRenameReplacesEveryUseInTheFile() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui), code = "from util import helper\n\nhelpers = 1\nprint(helper(1), helper(2))\n"
    try box.put("use.py", code)
    await tools.beginRequest("Rename helper to assist everywhere and improve it")
    #expect(await tools.firstPart()?.contains("oldText helper and newText assist") == true)
    _ = await tools.readFile("use.py", startLine: nil)
    #expect(await tools.editFile("use.py", oldText: "helper", newText: "other").contains("matches")) // not what was asked
    #expect(await tools.editFile("use.py", oldText: "helper", newText: "assist") == "Edited.")
    #expect(box.get("use.py") == "from util import assist\n\nhelpers = 1\nprint(assist(1), assist(2))\n") // whole names only
    #expect(ui.asked.withLock { $0.count } == 1)
    try box.put("use.py", code)
    await tools.beginRequest("Fix use.py")
    _ = await tools.readFile("use.py", startLine: nil)
    #expect(await tools.editFile("use.py", oldText: "helper", newText: "assist").contains("matches"))
}

@Test func longFilesShowThePartsTheRequestNames() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let lines = (1...900).map { "def step_\($0)(x): return x + \($0)" }
    try box.put("long.py", lines.joined(separator: "\n") + "\n")
    await tools.beginRequest("Make step_700 in long.py return x")
    let shown = await tools.readFile("long.py", startLine: nil)
    #expect(shown.contains("def step_1(") && shown.contains("def step_700(") && !shown.contains("def step_400("))
    #expect(shown.contains("[lines 1-") && shown.contains("of 900") && shown.count < 3_000)
    #expect(await tools.readFile("long.py", startLine: 400).contains("def step_400(")) // any part can still be read
    // Nothing named: the first page, as before.
    await tools.beginRequest("Explain long.py")
    #expect(await tools.readFile("long.py", startLine: nil).contains("Use startLine"))
}

@Test func aPlainRenameIsDoneByTheApp() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("util.py", "def helper(x):\n    return x\n")
    try box.put("use.py", "from util import helper\n\nhelpers = helper(1)\n")
    try box.put("other.py", "x = 1\n")
    await tools.beginRequest("Please rename the function helper to assist in the whole project.")
    let note = try #require(await tools.firstPart())
    #expect(note.contains("already") && note.contains("use.py, util.py") && !note.contains("other.py"))
    #expect(box.get("use.py") == "from util import assist\n\nhelpers = assist(1)\n")
    #expect(box.get("util.py") == "def assist(x):\n    return x\n")
    #expect(ui.asked.withLock { $0.count } == 2) // each file is still asked about
    #expect(await tools.resume(interrupted: false) == .done)
    _ = await tools.undo()
    #expect(box.get("util.py") == "def helper(x):\n    return x\n")
}

@Test func aRefusedRenameStopsAtOnce() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui)
    for name in ["a.py", "b.py"] { try box.put(name, "helper = 1\n") }
    await tools.beginRequest("Rename helper to assist everywhere")
    #expect(await tools.firstPart()?.contains("refused") == true)
    #expect(ui.asked.withLock { $0.count } == 1)
    #expect(box.get("a.py") == "helper = 1\n" && box.get("b.py") == "helper = 1\n")
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func unclearRenamesAreLeftToTheModel() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("a.py", "helper = 1\n")
    try box.put("b.py", "helper = 2\nassist = 3\n")
    await tools.beginRequest("Rename helper to assist everywhere") // the new name is taken
    _ = await tools.firstPart()
    await tools.beginRequest("Rename helper to aid in a.py and set it to 5")
    _ = await tools.firstPart()
    #expect(ui.asked.withLock { $0.isEmpty } && box.get("a.py") == "helper = 1\n")
    await tools.beginRequest("In a.py rename helper to aid, including where it is called.")
    #expect(await tools.firstPart()?.contains("already") == true)
    #expect(box.get("a.py") == "aid = 1\n" && box.get("b.py")?.hasPrefix("helper") == true)
    let plan = try box.toolbox(ui, mode: .plan)
    await plan.beginRequest("Rename aid to helper everywhere")
    #expect(await plan.firstPart() == nil && box.get("a.py") == "aid = 1\n")
}

@Test func aFileSeenInPartIsNeverReplacedWhole() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui), text = (1...900).map { "x_\($0) = \($0)" }.joined(separator: "\n") + "\n"
    try box.put("long.py", text)
    await tools.beginRequest("Set x_700 to 1 in long.py")
    _ = await tools.readFile("long.py", startLine: nil)
    #expect(await tools.writeFile("long.py", content: "x_700 = 1\n").contains("only parts"))
    #expect(box.get("long.py") == text && ui.asked.withLock { $0.isEmpty })
    #expect(await tools.editFile("long.py", oldText: "x_700 = 700", newText: "x_700 = 1") == "Edited.")
    #expect(await tools.writeFile("long.py", content: "x_700 = 1\n").contains("only parts"))
}

@Test func everyChangeGetsItsOwnWarnings() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("a.py", "def a():\n    return 1\n\ndef b():\n    return 2\n")
    _ = await tools.readFile("a.py", startLine: nil)
    for _ in 1...2 { #expect(await tools.editFile("a.py", oldText: "def a():\n    return 1", newText: "x = 1").contains("delete a")) }
    #expect(await tools.editFile("a.py", oldText: "return 2", newText: "return 3") == "Edited.")
    #expect(await tools.editFile("a.py", oldText: "def a():\n    return 1", newText: "x = 1").contains("delete a"))
    #expect(ui.asked.withLock { $0.count } == 1)
}

@Test func repeatedLooksAreAnsweredTwiceAtMost() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "x = 1\ny = 2\n")
    await tools.beginRequest("Fix a.py")
    #expect(await tools.readFile("a.py", startLine: nil) == "x = 1\ny = 2")
    #expect(await tools.readFile("a.py", startLine: 2).hasPrefix("x = 1")) // the same page
    #expect(await tools.readFile("a.py", startLine: 1).contains("already read"))
    for _ in 1...2 { #expect(await tools.search("x =").contains("a.py:1")) }
    #expect(await tools.search("x =").contains("already searched"))
    #expect(await tools.search("y =").contains("a.py:2"))
    // After a change it may look again, and it may still edit.
    #expect(await tools.editFile("a.py", oldText: "x = 1", newText: "x = 3") == "Edited.")
    #expect(await tools.readFile("a.py", startLine: nil).hasPrefix("x = 3"))
    #expect(await tools.search("x =").contains("x = 3"))
    // So may a change from outside, and a new request.
    try box.put("a.py", "x = 4\n")
    #expect(await tools.readFile("a.py", startLine: nil) == "x = 4")
    await tools.beginRequest("Explain a.py")
    #expect(await tools.readFile("a.py", startLine: nil) == "x = 4")
}

/// It must never end up inside itself. It used to be sent back with the exact text to
/// use, but the model often repeated the same call. The user still approves the change.
@Test func aWholeSwiftFunctionNeverEndsUpInsideItself() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("value.swift", "func twice(_ n: Int) -> Int { n + 2 }\n")
    _ = await tools.readFile("value.swift", startLine: nil)
    #expect(await tools.editFile("value.swift", oldText: "n + 2", newText: "func twice(_ n: Int) -> Int { return n * 2 }") == "Edited.")
    #expect(box.get("value.swift") == "func twice(_ n: Int) -> Int { return n * 2 }\n")
    #expect(ui.asked.withLock { $0.count } == 1)
    #expect(ui.preview.withLock { $0.map(\.text) }.contains { $0.hasPrefix("-") && $0.contains("n + 2 }") })
}

@Test func explicitFileRequestsGetOneRetry() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest("Create a Markdown file with a packing checklist. Choose its filename.")
    let note = await tools.firstPart()
    #expect(note?.contains("write_file") == true)
    #expect(note?.contains("extension") == true && note?.contains("checkbox") == true)
    guard case .with(let retry) = await tools.resume(interrupted: false) else { Issue.record("should retry"); return }
    #expect(retry.contains("write_file"))
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func refusingAFileStopsTheRetry() async throws {
    let box = try Sandbox(), tools = try box.toolbox(FakeUI(answer: false))
    await tools.beginRequest("Create a text file with Hello.")
    #expect(await tools.writeFile("hello.txt", content: "Hello") == Toolbox.refusal)
    #expect(await tools.resume(interrupted: false) == .done)
    #expect(box.get("hello.txt") == nil)
}

@Test func aFileRequestDoesNotOverridePlanMode() async throws {
    let box = try Sandbox(), tools = try box.toolbox(mode: .plan)
    await tools.beginRequest("Create a text file with Hello.")
    #expect(await tools.firstPart() == nil)
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func explicitFileCreationIsNotAQuestionOrADescription() {
    for text in ["Create a Markdown file with a checklist.", "Can you make a JSON file?", "Write a new Python file."] { #expect(isFileCreationRequest(text), "\(text)") }
    for text in ["How do I create a file?", "Do not create a file", "Explain how to create a file", "Make a plan for a new file", "My file is called notes.md"] { #expect(!isFileCreationRequest(text), "\(text)") }
}

@Test func aRequestedMarkdownChecklistNeedsMarkdownCheckboxes() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    await tools.beginRequest("Create a Markdown file with a packing checklist.")
    #expect(await tools.writeFile("packing.md", content: "[ ] water\n[ ] map\n").contains("checkbox"))
    #expect(box.get("packing.md") == nil && ui.asked.withLock { $0.isEmpty })
    #expect(await tools.writeFile("packing.md", content: "- [ ] water\n- [ ] map\n") == "Created.")
    #expect(ui.asked.withLock { $0.count } == 1)
}

@Test func aMarkdownChecklistCanExplicitlyOmitCheckboxes() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest("Create a Markdown file with a checklist without checkboxes.")
    #expect(await tools.writeFile("list.md", content: "- Water\n- Map\n") == "Created.")
}

/// A whole function sent in place of one of its lines means the whole function.
@Test(arguments: [
    ("a.rs", "pub fn double(n: i32) -> i32 { n + 2 }\n", "n + 2", "pub fn double(n: i32) -> i32 { n * 2 }", "pub fn double(n: i32) -> i32 { n * 2 }\n"),
    ("a.cpp", "int twice(int n) { return n + 2; }\n", "return n + 2;", "int twice(int n) { return 2 * n; }", "int twice(int n) { return 2 * n; }\n"),
    ("a.rb", "def one\n  1\nend\n\ndef twice(n)\n  n + 2\nend\n", "n + 2", "def twice(n)\n  n * 2\nend", "def one\n  1\nend\n\ndef twice(n)\n  n * 2\nend\n"),
    ("a.swift", "func twice(_ n: Int) -> Int { n + 2 }\n", "n + 2", "func twice(_ n: Int) -> Int { n * 2 }", "func twice(_ n: Int) -> Int { n * 2 }\n"),
    ("a.js", "function f(a) {\n  if (a) {\n    return 1;\n  }\n  return 2;\n}\nf(1);\n", "  return 2;", "function f(a) {\n  return 3;\n}", "function f(a) {\n  return 3;\n}\nf(1);\n"),
    ("a.py", "class A:\n    def f(self):\n        return 1\n\n    def g(self):\n        return 2\n", "return 1", "def f(self):\n    return 3", "class A:\n    def f(self):\n        return 3\n\n    def g(self):\n        return 2\n"),
    ("a.java", "class A {\n    int f(int n) {\n        return n;\n    }\n}\n", "return n;", "    int f(int n) {\n        return -n;\n    }", "class A {\n    int f(int n) {\n        return -n;\n    }\n}\n"),
])
func aWholeFunctionReplacesItself(name: String, before: String, oldText: String, newText: String, after: String) async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put(name, before)
    await tools.beginRequest("Fix \(name)")
    _ = await tools.readFile(name, startLine: nil)
    #expect(await tools.editFile(name, oldText: oldText, newText: newText) == "Edited.")
    #expect(box.get(name) == after)
}

@Test func otherEditsInsideAFunctionStayAsTheyAre() {
    let code = "int f(int n) {\n    return n;\n}\n"
    #expect(wholeDefinition(in: code, oldText: "return n;", newText: "return -n;") == nil)
    #expect(wholeDefinition(in: code, oldText: "return n;", newText: "int g(int n) {\n    return n;\n}") == nil) // another function
    #expect(wholeDefinition(in: code, oldText: "return n;", newText: "int f(int n) {\n    return -n;") == nil) // not complete
    #expect(wholeDefinition(in: code, oldText: "int f(int n) {", newText: "int f(int n) { // x") == nil)
    #expect(wholeDefinition(in: code + code, oldText: "return n;", newText: "int f(int n) {\n    return -n;\n}") == nil) // not clear which
    #expect(wholeDefinition(in: "if (a) { b(); }", oldText: "b();", newText: "if (a) { c(); }") == nil)
}

@Test func rustIsCompiledAndTypeScriptIsParsed() {
    func found(_ tool: String) -> Bool { (try? runTool(tool)) == true }
    if found("rustc") {
        #expect(syntaxProblem(in: "pub fn a(xs: &[i32]) -> Option<i32> { xs.iter().copied().max() }\n", name: "a.rs") == nil)
        #expect(syntaxProblem(in: "pub fn a(xs: &[i32]) -> Option<i32> { xs.max() }\n", name: "a.rs")?.contains("E0") == true)
        #expect(syntaxProblem(in: "pub fn a() -> i32 { 1\n", name: "a.rs") != nil)
        #expect(syntaxProblem(in: "fn main() { println!(\"hi\"); }\n", name: "main.rs") == nil)
        // Other crates and files can not be seen from here, so they are not errors.
        #expect(syntaxProblem(in: "use serde::Serialize;\n#[derive(Serialize)]\npub struct A { pub b: i32 }\n", name: "a.rs") == nil)
        #expect(syntaxProblem(in: "mod other;\npub fn a() -> i32 { other::b() }\n", name: "a.rs") == nil)
    }
    if found("node") {
        #expect(syntaxProblem(in: "export function f(x: number): number { return x; }\n", name: "a.ts") == nil)
        #expect(syntaxProblem(in: "export function f(x: number: number { return x; }\n", name: "a.ts") != nil)
        #expect(syntaxProblem(in: "enum A { B }\nexport const a = A.B;\n", name: "a.ts") == nil) // correct, though Node can not run it
    }
}

private func runTool(_ name: String) throws -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [name, "--version"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
}

@Test func pythonNamesThatDoNotExistAreSentBackOnce() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    await tools.beginRequest("Create a.py")
    let bad = "def zone(lon):\n    return floor(lon)\n"
    let back = await tools.writeFile("a.py", content: bad)
    #expect(back.contains("floor") && back.contains("import") && box.get("a.py") == nil)
    #expect(await tools.writeFile("a.py", content: bad) == "Created.") // only a hint, so it may insist
    #expect(await tools.writeFile("b.py", content: "import math\n\ndef zone(lon):\n    return math.floor(lon)\n") == "Created.")
}

@Test func onlyReallyUnknownPythonNamesCount() {
    #expect(undefinedNames(in: "import arcpy\nx = arcpy.da\n") == [])
    #expect(undefinedNames(in: "def f(t):\n    with arcpy.da.SearchCursor(t) as c:\n        return [r for r in c]\n") == ["arcpy"])
    #expect(undefinedNames(in: "from math import *\nprint(floor(1.5))\n") == []) // can not be known
    #expect(undefinedNames(in: "class A:\n    b = 1\n    def c(self, *d, **e):\n        global f\n        f = [g for g in d if (h := g)]\n        return f, h, __file__, len(e)\ntry:\n    import json as j\nexcept ImportError as k:\n    print(k)\nmatch j:\n    case [l, *m]: print(l, m)\n    case {**n}: print(n)\n") == [])
    #expect(undefinedNames(in: "def (") == [])
}

@Test func aWholeFileSentForOneLineReplacesTheFile() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let old = "import math\n\ndef f(a):\n    \"\"\"Sine.\"\"\"\n    return math.sin(a)\n", new = "import math\n\ndef f(a):\n    \"\"\"Sine of degrees.\"\"\"\n    return math.sin(math.radians(a))\n"
    try box.put("a.py", old)
    await tools.beginRequest("f in a.py needs degrees. Fix it.")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "Sine.", newText: new) == "Edited.")
    #expect(box.get("a.py") == new)
    #expect(!isWholeFile(new, of: old + "\nprint(f(1))\n")) // would lose the last line
    #expect(!isWholeFile("import math\nx = 1", of: old))
}

/// Sent back twice, the model still replaces the old functions. Then they are kept.
@Test func functionsTheModelKeepsDroppingStay() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    let old = "def total(xs):\n    return sum(xs)\n", new = "def largest(xs):\n    return max(xs)\n"
    try box.put("a.py", old)
    await tools.beginRequest("Add a function largest to a.py")
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.writeFile("a.py", content: new).contains("would delete total"))
    #expect(await tools.writeFile("a.py", content: new).contains("would delete total"))
    #expect(await tools.editFile("a.py", oldText: "def total(xs):\n    return sum(xs)", newText: "def largest(xs):\n    return max(xs)").hasPrefix("Edited."))
    #expect(box.get("a.py") == old + "\n" + new)
    #expect(ui.asked.withLock { $0.count } == 1)
}

@Test func importsOfNamedFilesAreFound() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("density.py", "import arcpy, os.path\nfrom json import load\n")
    try box.put("other.py", "import boto3\n")
    await tools.beginRequest("fill in density.py does nothing. Fix it.")
    #expect(await tools.importsInNamedFiles() == ["arcpy", "os", "json"])
    await tools.beginRequest("What is a subnet?")
    #expect(await tools.importsInNamedFiles() == [])
}

@Test func aFunctionThatCanNotBeKeptIsWarnedAbout() async throws {
    let box = try Sandbox(), ui = FakeUI(answer: false), tools = try box.toolbox(ui, mode: .auto)
    let code = "{\ndef average(xs):\n    return 1\n" // broken from the start, so joining can not be checked
    try box.put("stats.py", code)
    _ = await tools.readFile("stats.py", startLine: nil)
    for _ in 1...2 { #expect(await tools.writeFile("stats.py", content: "def largest(xs):\n    return max(xs)\n").hasPrefix("Error:")) }
    #expect(await tools.writeFile("stats.py", content: "def largest(xs):\n    return max(xs)\n") == Toolbox.refusal)
    #expect(ui.preview.withLock { $0.last?.text.contains("removes average") == true })
    #expect(box.get("stats.py") == code)
}

@Test func lostFunctionsAreFoundInMoreLanguages() {
    #expect(lostDefinitions(from: "size_t length(const char *s) {\n    return 1;\n}\n", to: "int count_char(const char *s, char c) {\n    return 2;\n}\n") == ["length"])
    #expect(lostDefinitions(from: "    public static int Total(List<int> xs)\n    {\n        return 1;\n    }\n", to: "") == ["Total"]) // C# puts the brace below
    #expect(lostDefinitions(from: "fun total(xs: List<Int>): Int = xs.sum()\n", to: "") == ["total"])
    #expect(lostDefinitions(from: "func (s *Stack) Push(x int) {\n\ts.x = x\n}\n", to: "") == ["Push"])
    #expect(lostDefinitions(from: "sub shout { my ($s) = @_; return uc $s; }\n", to: "") == ["shout"])
    for line in ["if (a) {", "} else if (b) {", "else if (b) {", "return f(x);", "for (int i = 0; i < 3; i++) {", "while (x) {", "items.forEach(item => {", "await run(x) {"] {
        #expect(lostDefinitions(from: line + "\n  x\n}\n", to: "").isEmpty, "\(line)")
    }
}

@Test func headersAndGoAreChecked() {
    if installed("clang") {
        #expect(syntaxProblem(in: "#include <std::vector>\nint f();\n", name: "a.hpp") != nil)
        #expect(syntaxProblem(in: "#pragma once\n#include <vector>\ninline int f(const std::vector<int>& x) { return 1; }\n", name: "a.hpp") == nil)
        // Files of the project are not there during the check.
        #expect(syntaxProblem(in: "#include \"other.h\"\nint f(Other o);\n", name: "a.c") == nil)
    }
    if installed("gofmt") {
        #expect(syntaxProblem(in: "package main\nfunc f() { x := a ? b : c }\n", name: "a.go") != nil)
        #expect(syntaxProblem(in: "package main\n\nfunc f() int { return 1 }\n", name: "a.go") == nil)
    }
}

/// Only the last module.exports counts, so the first functions were lost to other files.
@Test func exportsAreJoined() async throws {
    #expect(joinedExports("function a() {}\nmodule.exports = { a };\n\nfunction b() {}\nmodule.exports = { b };\n") == "function a() {}\n\nfunction b() {}\nmodule.exports = { a, b };\n")
    #expect(joinedExports("module.exports = { a, c: d };\nfunction b() {}\nmodule.exports = b;\n") == "function b() {}\nmodule.exports = { a, c: d, b };\n")
    for same in ["module.exports = { a };\n", "const x = 1;\n", "module.exports = make();\nmodule.exports = { a };\n"] { #expect(joinedExports(same) == same) }
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("l.js", "function a() {}\n\nmodule.exports = { a };\n")
    await tools.beginRequest("Add b to l.js")
    _ = await tools.readFile("l.js", startLine: nil)
    _ = await tools.writeFile("l.js", content: "function a() {}\n\nmodule.exports = { a };\nfunction b() {}\n\nmodule.exports = { b };\n")
    #expect(box.get("l.js")?.contains("module.exports = { a, b };") == true)
}

private func installed(_ name: String) -> Bool {
    (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(name)") }
}
