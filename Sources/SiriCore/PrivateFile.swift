import Foundation

/// Everything the app saves lives here, readable only by the user.
public let appFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".siri-cli")

/// Creates the file private and then swaps it in, so it is never readable by
/// others and never half written.
func writePrivately(_ data: Data, to url: URL) throws {
    let manager = FileManager.default, folder = url.deletingLastPathComponent()
    try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    defer { try? manager.removeItem(at: temporary) }
    guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
          rename(temporary.path, url.path) == 0
    else { throw ToolError("Cannot save \(url.lastPathComponent).") }
}

/// Choices kept between runs.
public struct Settings: Codable, Sendable {
    /// `color` is all the Siri-like colors; the others shade one color.
    public enum Look: String, Codable, Sendable, CaseIterable {
        case color, blue, purple, pink, orange, green, mono

        public var title: String { self == .color ? "Siri colors" : self == .mono ? "Black and white" : rawValue.capitalized }

        /// Understands a number from the list or a name.
        public init?(choice: String) {
            let choice = choice.lowercased().trimmingCharacters(in: .whitespaces)
            if let number = Int(choice), number >= 1, number <= Self.allCases.count { self = Self.allCases[number - 1]; return }
            guard let found = Self.allCases.first(where: { $0.rawValue == choice || $0.title.lowercased() == choice }) else { return nil }
            self = found
        }
    }
    public var look = Look.color
    /// Missing until the user has answered the first question about colors.
    public var choseLook: Bool? = nil
    /// The color behind the chat, by name or as `#rrggbb`. Missing: the terminal's own.
    public var background: String? = nil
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
