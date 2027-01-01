import CryptoKit
import Foundation
import FoundationModels
import Testing
@testable import SiriCore

/// Stands in for the Secure Enclave: the "wrapped" key is the key itself.
let fakeKeys = Vault.KeyMaker(create: { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }, unwrap: {
    guard $0.count == 32 else { throw ToolError("bad key") }
    return SymmetricKey(data: $0)
})

private final class Home {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("siri-vault-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func put(_ name: String, _ text: String) throws { try writePrivately(Data(text.utf8), to: file(name)) }
    func raw(_ name: String) -> Data? { try? Data(contentsOf: file(name)) }
    func vault() throws -> Vault { try Vault(folder: url, keys: fakeKeys) }
}

@Test func sealedFilesHideTheirTextAndShowDamage() throws {
    let home = Home(), vault = try home.vault(), url = home.file("memory.json")
    try vault.write(Data("very private".utf8), to: url)
    let sealed = try #require(home.raw("memory.json"))
    #expect(!String(decoding: sealed, as: UTF8.self).contains("private"))
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(try vault.read(url) == Data("very private".utf8))
    #expect(try home.vault().read(url) == Data("very private".utf8)) // the next start
    // One changed byte anywhere is noticed.
    for index in [0, 7, sealed.count / 2, sealed.count - 1] {
        var bad = sealed
        bad[index] ^= 1
        try writePrivately(bad, to: url)
        #expect(throws: ToolError.self, "byte \(index)") { try vault.read(url) }
    }
    // So is a file that was put in the place of another.
    try writePrivately(sealed, to: home.file("other.json"))
    #expect(throws: ToolError.self) { try vault.read(home.file("other.json")) }
    // So is a plain file slipped in later.
    try home.put("memory.json", "[]")
    #expect(throws: ToolError.self) { try vault.read(url) }
}

@Test func oldPlainFilesAreEncryptedOnce() throws {
    let home = Home()
    try home.put("memory.json", "old memory")
    try home.put("sessions/1.json", "old chat")
    try home.put("settings.json", "{}")
    let vault = try home.vault()
    #expect(try vault.read(home.file("memory.json")) == Data("old memory".utf8))
    #expect(try vault.read(home.file("sessions/1.json")) == Data("old chat".utf8))
    #expect(!String(decoding: home.raw("sessions/1.json")!, as: UTF8.self).contains("old chat"))
    #expect(home.raw("settings.json") == Data("{}".utf8)) // holds only choices
    #expect(FileManager.default.fileExists(atPath: home.file("key").path) && !FileManager.default.fileExists(atPath: home.file("key.new").path))
}

@Test func anInterruptedStartLosesNothing() throws {
    let home = Home()
    try home.put("sessions/1.json", "first")
    try home.put("sessions/2.json", "second")
    let vault = try home.vault()
    // As if the app had stopped after the first file: the key is not final yet.
    try FileManager.default.moveItem(at: home.file("key"), to: home.file("key.new"))
    try home.put("sessions/2.json", "second")
    _ = vault
    let next = try home.vault()
    #expect(try next.read(home.file("sessions/1.json")) == Data("first".utf8))
    #expect(try next.read(home.file("sessions/2.json")) == Data("second".utf8))
}

@Test func aDamagedKeyIsReportedAndNothingIsReplaced() throws {
    let home = Home()
    try home.vault().write(Data("chat".utf8), to: home.file("sessions/1.json"))
    let sealed = home.raw("sessions/1.json")
    try home.put("key", "broken")
    #expect(throws: ToolError.self) { try home.vault() }
    #expect(home.raw("key") == Data("broken".utf8) && home.raw("sessions/1.json") == sealed)
    // Without the key the old chat stays, unreadable, and new ones work.
    try FileManager.default.removeItem(at: home.file("key"))
    let vault = try home.vault()
    #expect(home.raw("sessions/1.json") == sealed)
    #expect(throws: ToolError.self) { try vault.read(home.file("sessions/1.json")) }
    let store = SessionStore(vault: vault, directory: home.file("sessions"))
    #expect(store.latest(folder: "/one", excluding: "x") == nil && store.unreadable == 1)
}

@Test func twoStartsAtOnceShareOneKey() async throws {
    let home = Home(), folder = home.url
    try home.put("sessions/1.json", "chat")
    let read = try await withThrowingTaskGroup(of: Data.self) { group in
        for _ in 0..<8 { group.addTask { try Vault(folder: folder, keys: fakeKeys).read(folder.appendingPathComponent("sessions/1.json")) } }
        return try await group.reduce(into: [Data]()) { $0.append($1) }
    }
    #expect(read == Array(repeating: Data("chat".utf8), count: 8))
}

@Test func withoutAVaultNothingIsSavedInPlainText() throws {
    let home = Home(), store = SessionStore(vault: nil, directory: home.file("sessions"))
    #expect(throws: ToolError.self) { try store.save(Transcript(entries: []), id: "1", folder: "/one") }
    #expect(home.raw("sessions/1.json") == nil)
}
