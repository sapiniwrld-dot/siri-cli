import Foundation
import FoundationModels
import Testing
@testable import SiriCore

private func segment(_ text: String) -> Transcript.Segment { .text(.init(content: text)) }
private func turn(_ ask: String, _ answer: String) -> [Transcript.Entry] {
    [.prompt(.init(segments: [segment(ask)])), .response(.init(assetIDs: [], segments: [segment(answer)]))]
}

@Test func turnsStartAtPromptsAndSkipInstructions() {
    let entries = [.instructions(.init(segments: [segment("rules")], toolDefinitions: []))] + turn("a", "1") + turn("b", "2")
    #expect(turns(in: entries) .map(\.count) == [2, 2])
}

@Test func splitKeepsRecentTurnsWithinBudget() async {
    let all = [turn("a", "1"), turn("b", "2"), turn("c", "3")]
    #expect(await split(all, keeping: 4) { $0.count }.recent.count == 2)
    #expect(await split(all, keeping: 1) { $0.count }.recent.isEmpty)
    #expect(await split(all, keeping: 99) { $0.count }.old.isEmpty)
}

@Test func plainTextShortensToolResults() {
    let output = Transcript.Entry.toolOutput(.init(id: "1", toolName: "read_file", segments: [segment(String(repeating: "x", count: 5000))]))
    let text = plainText(turn("hello", "hi") + [output])
    #expect(text.hasPrefix("User: hello\nAssistant: hi\nTool result: x"))
    #expect(text.count < 500)
}

@Test func savedChatsArePrivateAndMatchedByFolder() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("siri-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let store = SessionStore(vault: try Vault(folder: base.appendingPathComponent("home"), keys: fakeKeys), directory: base)
    let chat = Transcript(entries: turn("a", "1"))
    try store.save(chat, id: "2026-01", folder: "/one")
    try store.save(Transcript(entries: turn("b", "2")), id: "2026-02", folder: "/two")
    try store.save(chat, id: "2026-01", folder: "/one") // saving again replaces it
    let mode = { (path: String) in try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
    #expect(try mode(base.path) == 0o700)
    #expect(try mode(base.appendingPathComponent("2026-01.json").path) == 0o600)
    #expect(store.latest(folder: "/one", excluding: "x")?.transcript == chat)
    #expect(store.latest(folder: "/one", excluding: "2026-01") == nil)
    try store.save(chat, id: "2026-02b", folder: FileManager.default.temporaryDirectory.path)
    #expect(store.recentFolder() == FileManager.default.temporaryDirectory.path) // /one and /two do not exist
    try Data("broken".utf8).write(to: base.appendingPathComponent("2026-03.json"))
    #expect(store.latest(folder: "/two", excluding: "x")?.id == "2026-02")
}

@Test func sessionIDsSortByTime() async throws {
    let first = SessionStore.newID()
    try await Task.sleep(for: .milliseconds(5))
    #expect(first < SessionStore.newID())
}

@Test func summaryKeepsUserMessagesAndStaysSmall() {
    let recap = summaryTurn("All fine.", of: [turn("my name is Orion", "hello"), turn(String(repeating: "x", count: 9000), "ok")])
    #expect(turns(in: recap).count == 1)
    let text = plainText(recap)
    #expect(text.contains("- my name is Orion\n"))
    #expect(text.contains("Summary:\nAll fine."))
    #expect(text.count < 3_300)
}

@Test func lookIsRemembered() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("siri-settings-\(UUID().uuidString)/settings.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    #expect(Settings.load(from: url).look == .color)
    var settings = Settings()
    settings.look = .mono
    try settings.save(to: url)
    #expect(Settings.load(from: url).look == .mono)
}

@Test func oldToolResultsAreDroppedButRecentOnesStay() {
    func read(_ text: String) -> Transcript.Entry { .toolOutput(.init(id: "1", toolName: "read_file", segments: [segment(text)])) }
    let long = String(repeating: "x", count: 900)
    let result = droppingOldResults([turn("a", "1") + [read(long)], turn("b", "2") + [read("short")], turn("c", "3") + [read(long)]])
    #expect(plainText(result[0]).contains("call read_file again"))
    #expect(plainText(result[0]).contains("User: a\nAssistant: 1"))
    #expect(plainText(result[1]).contains("short"))
    #expect(plainText(result[2]).contains("xxx"))
}

@Test func looksAreChosenByNumberOrName() throws {
    typealias Look = Settings.Look
    #expect(Look(choice: "1") == .color && Look(choice: "7") == .mono && Look(choice: " Purple ") == .purple && Look(choice: "black and white") == .mono)
    #expect(Look(choice: "0") == nil && Look(choice: "8") == nil && Look(choice: "fix the bug") == nil)
    // Settings from before the question existed still load, and get the question.
    let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"look":"mono"}"#.utf8))
    #expect(old.look == .mono && old.choseLook == nil)
}

@Test func explanationsHearOfFailingTestsOnlyWhenThereAreSome() {
    #expect(!talkFacts(request: "a", change: "b", news: []).contains("fail"))
    #expect(!talkFacts(request: "a", change: "b", news: ["the tests passed"]).contains("fail"))
    #expect(talkFacts(request: "a", change: "b", news: ["the tests still fail"]).contains("not solved yet"))
}
