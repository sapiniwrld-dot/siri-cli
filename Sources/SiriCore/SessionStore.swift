import Foundation
import FoundationModels

/// Saved chats: plain JSON files that only the user can read.
public struct SessionStore: Sendable {
    struct Saved: Codable {
        var folder: String
        var transcript: Transcript
    }

    let directory: URL

    public init(directory: URL = appFolder.appendingPathComponent("sessions")) {
        self.directory = directory
    }

    public static func newID() -> String {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true).year().month().day().time(includingFractionalSeconds: true)
        return Date.now.formatted(format).replacing(":", with: "-") + "-" + UUID().uuidString.prefix(8)
    }

    public func save(_ transcript: Transcript, id: String, folder: String) throws {
        try writePrivately(JSONEncoder().encode(Saved(folder: folder, transcript: transcript)), to: directory.appendingPathComponent(id + ".json"))
    }

    /// The folder of the newest saved chat, if it still exists.
    public func recentFolder() -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.filter({ $0.hasSuffix(".json") }).sorted(by: >) {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data)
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
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data),
                  saved.folder == folder
            else { continue }
            return (id, saved.transcript)
        }
        return nil
    }
}
