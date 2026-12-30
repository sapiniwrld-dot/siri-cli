import Foundation

/// Everything the app saves lives here, readable only by the user.
public let appFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".siri-cli")

/// Creates the file private and then swaps it in, so it is never readable by
/// others and never half written.
func writePrivately(_ data: Data, to url: URL) throws {
    let manager = FileManager.default, folder = url.deletingLastPathComponent()
    try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).tmp")
    try? manager.removeItem(at: temporary)
    guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
          rename(temporary.path, url.path) == 0
    else { throw ToolError("Cannot save \(url.lastPathComponent).") }
}

/// Choices kept between runs.
public struct Settings: Codable, Sendable {
    public enum Look: String, Codable, Sendable { case color, mono }
    public var look = Look.color
    /// Whether replies are read aloud.
    public var voice: Bool? = nil
    /// Test commands the user chose, by project folder.
    public var tests: [String: String]? = nil

    public static func load(from url: URL = appFolder.appendingPathComponent("settings.json")) -> Settings {
        (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))) ?? Settings()
    }

    public func save(to url: URL = appFolder.appendingPathComponent("settings.json")) throws {
        try writePrivately(JSONEncoder().encode(self), to: url)
    }
}
