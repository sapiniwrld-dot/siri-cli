import Foundation
import FoundationModels

/// Saved chats: encrypted JSON files; see Vault.swift.
public struct SessionStore: Sendable {
    struct Saved: Codable {
        var folder: String
        var transcript: Transcript
    }

    let directory: URL
    /// Nil when the key can not be opened. Then nothing is saved or read.
    let vault: Vault?

    public init(vault: Vault?, directory: URL = appFolder.appendingPathComponent("sessions")) {
        self.vault = vault
        self.directory = directory
    }

    public static func newID() -> String {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true).year().month().day().time(includingFractionalSeconds: true)
        return Date.now.formatted(format).replacing(":", with: "-") + "-" + UUID().uuidString.prefix(8)
    }

    public func save(_ transcript: Transcript, id: String, folder: String) throws {
        guard let vault else { throw ToolError("Chats can not be saved without the key.") }
        try vault.write(JSONEncoder().encode(Saved(folder: folder, transcript: transcript)), to: directory.appendingPathComponent(id + ".json"))
    }

    private func load(_ name: String) -> Saved? {
        guard let data = try? vault?.read(directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    /// How many saved chats can not be opened, so the user can be told.
    public var unreadable: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).count { $0.hasSuffix(".json") && load($0) == nil }
    }

    /// The folder of the newest saved chat, if it still exists.
    public func recentFolder() -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.filter({ $0.hasSuffix(".json") }).sorted(by: >) {
            guard let saved = load(name)
            else { continue }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: saved.folder, isDirectory: &isFolder), isFolder.boolValue { return saved.folder }
        }
        return nil
    }

    /// The newest saved chat for this folder, other than the current one.
    public func latest(folder: String, excluding current: String) -> (id: String, transcript: Transcript)? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.filter({ $0.hasSuffix(".json") }).sorted(by: >) {
            let id = String(name.dropLast(5))
            guard id != current,
                  let saved = load(name),
                  saved.folder == folder
            else { continue }
            return (id, saved.transcript)
        }
        return nil
    }
}
