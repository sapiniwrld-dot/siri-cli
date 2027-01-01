import Foundation
import FoundationModels
import Testing
@testable import SiriCore

private let memoryVault = try! Vault(folder: FileManager.default.temporaryDirectory.appendingPathComponent("siri-memory-key"), keys: fakeKeys)

private func temporary() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("siri-memory-\(UUID().uuidString)/memory.json")
}

@Test func memoriesPersistPrivatelyPerProject() throws {
    let url = temporary()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var one = try MemoryStore(folder: "/one", vault: memoryVault, url: url)
    try one.add("likes  tabs\n", everywhere: true)
    try one.add("deploys with make", everywhere: false)
    try one.add("LIKES tabs", everywhere: true) // same thing again
    #expect(try MemoryStore(folder: "/one", vault: memoryVault, url: url).forChat == ["deploys with make", "LIKES tabs"])
    #expect(try MemoryStore(folder: "/two", vault: memoryVault, url: url).forChat == ["LIKES tabs"])
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(try one.forget(1).text == "deploys with make")
    #expect(throws: ToolError.self) { try one.forget(9) }
    #expect(try MemoryStore(folder: "/one", vault: memoryVault, url: url).forChat == ["LIKES tabs"])
}

@Test func replacingRemovesOnlyTheOldMemory() throws {
    let url = temporary()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var store = try MemoryStore(folder: "/one", vault: memoryVault, url: url)
    try store.add("prefers tabs", everywhere: true)
    try store.add("name is Orion", everywhere: true)
    try store.add("prefers spaces", everywhere: true, replacing: store.current[0])
    #expect(store.forChat == ["name is Orion", "prefers spaces"])
}

@Test func chatGetsTheNewestMemoriesThatFit() throws {
    let url = temporary()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var store = try MemoryStore(folder: "/one", vault: memoryVault, url: url)
    for number in 1...20 { try store.add("fact \(number) " + String(repeating: "word ", count: 30), everywhere: true) }
    #expect(store.forChat.joined().count <= MemoryStore.maxTotal)
    #expect(store.forChat.last?.hasPrefix("fact 20 ") == true)
}

@Test func damagedMemoryFileIsNotOverwritten() throws {
    let url = temporary()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try writePrivately(Data("oops".utf8), to: url)
    #expect(throws: ToolError.self) { try MemoryStore(folder: "/one", vault: memoryVault, url: url) }
    #expect(try String(contentsOf: url, encoding: .utf8) == "oops")
}

@Test(arguments: ["my password is hunter2", "the API key is abc", "use sk-ant-REDACTED", "card 4111 1111 1111 1111", "PIN 1234"])
func secretsAreNotSaved(text: String) throws {
    var store = try MemoryStore(folder: "/one", vault: memoryVault, url: temporary())
    #expect(throws: ToolError.self) { try store.add(text, everywhere: true) }
}

@Test func ordinaryFactsAreNotSecrets() {
    for text in ["I prefer tabs", "Tests live in Sources/SiriCoreTests/Version2", "Uses Python 3.15 and Swift 6"] { #expect(!looksSecret(text)) }
}

@Test func inventedFactsAreRejected() {
    let message = "I prefer tabs over spaces."
    func draft(_ text: String) -> LessonDraft { LessonDraft(learned: text) }
    #expect(accept(draft("The user prefers tabs over spaces."), from: message, known: []) != nil)
    #expect(accept(draft("The user works at Acme building rockets."), from: message, known: []) == nil)
    #expect(accept(draft(""), from: message, known: []) == nil)
    let known = [Memory(text: "The user prefers tabs over spaces.", folder: nil)]
    #expect(accept(draft("The user prefers tabs over spaces."), from: message, known: known) == nil)
}

@Test(arguments: ["Fix the bug in my parser.", "Do you always sort first?", "I like it", "it never finishes", "I'm a bit lost", "Use a loop here", "I prefer the loop this time", "I use a loop in calc.py, is that ok?"])
func passingRemarksAreNotLasting(message: String) { #expect(!statesSomethingLasting(message)) }

@Test func onlyPlainStatementsSkipTheTools() {
    #expect(isPlainStatement("My project is called Bluebird. Reply OK."))
    #expect(isPlainStatement("I prefer tabs over spaces."))
    for text in ["We use pytest here, fix the tests", "I prefer tabs, update calc.py", "Fix the bug", "What is this?"] { #expect(!isPlainStatement(text)) }
}

@Test func personalFactsApplyEverywhere() {
    for text in ["I prefer tabs", "My name is Orion", "Always add type hints"] { #expect(!isAboutProject(text)) }
    for text in ["We deploy with make", "our app uses Python", "This project targets macOS"] { #expect(isAboutProject(text)) }
}

@Test func memoryTurnIsRecognized() {
    let turn = memoryTurn(["likes tabs"])
    #expect(isMemoryTurn(turn))
    #expect(!isMemoryTurn(summaryTurn("x", of: [])))
    #expect(memoryTurn([]).isEmpty)
}
