import Foundation
import FoundationModels

/// Saved chats: plain JSON files that only the user can read.
public struct SessionStore: Sendable {
    struct Saved: Codable {
        var folder: String
        var transcript: Transcript
    }

    let directory: URL

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".siri-cli/sessions")) {
        self.directory = directory
    }

    public static func newID() -> String {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true).year().month().day().time(includingFractionalSeconds: true)
        return Date.now.formatted(format).replacing(":", with: "-") + "-" + UUID().uuidString.prefix(8)
    }

    public func save(_ transcript: Transcript, id: String, folder: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Saved(folder: folder, transcript: transcript))
        // Create the file private, then swap it in, so it is never readable by others.
        let temporary = directory.appendingPathComponent(".\(id).tmp")
        try? manager.removeItem(at: temporary)
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, directory.appendingPathComponent(id + ".json").path) == 0
        else { throw ToolError("Cannot save this chat.") }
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
