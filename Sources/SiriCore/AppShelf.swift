import AppKit
import Foundation

/// An app that was built here, so that "open my job tracker" works later.
public struct BuiltApp: Codable, Equatable, Sendable {
    public var root: String
    public var path: String
    public var title: String
    public var idea: String

    public init(root: String, path: String, title: String, idea: String) { (self.root, self.path, self.title, self.idea) = (root, path, title, String(idea.prefix(1_500))) }

    /// The page, when it is still there, still ours, and not behind a link.
    public var file: URL? {
        let url = URL(fileURLWithPath: root + "/" + path)
        // Comparing real paths shows links and "..". One folder can have two spellings.
        guard let base = realpath(root, nil), let real = realpath(url.path, nil) else { return nil }
        defer { free(base); free(real) }
        guard String(cString: real) == String(cString: base) + "/" + path,
              let text = try? String(contentsOf: url, encoding: .utf8), text.contains("<style id=\"siri-base\">") else { return nil }
        return url
    }

    /// The words that name it, in a simple singular form.
    private var words: Set<String> { Set(nameWords(title + " " + (path as NSString).deletingLastPathComponent)) }

    func fits(_ name: [String]) -> Bool { !name.isEmpty && Set(name).isSubset(of: words) }

    /// Whether a wish names this app: "make the job tracker pink".
    public func isMeant(by message: String) -> Bool {
        let said = Set(nameWords(message)), own = Set(nameWords(title))
        return !own.isEmpty && own.isSubset(of: said) || message.contains(/\b(?:the|my|this) (?:web ?)?(?:app|page|dashboard|website)\b/.ignoresCase()) && !message.contains(/\w\.[a-z]{1,5}\b/.ignoresCase())
    }
}

private func nameWords(_ text: String) -> [String] {
    text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        .filter { !["my", "the", "a", "an", "app", "application", "page", "website", "please", "now", "again", "in", "browser", "for", "me", "index", "html"].contains($0) }
        .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
}

/// The apps built so far, encrypted like the chats. Without a vault they are
/// known only until siri ends.
public struct AppShelf: Sendable {
    public private(set) var apps: [BuiltApp] = []
    private let vault: Vault?
    private let url: URL
    /// Set when the saved list can not be read. It is then left as it is.
    public private(set) var problem: String?

    public init(vault: Vault?, url: URL = appFolder.appendingPathComponent("apps.json")) {
        (self.vault, self.url) = (vault, url)
        guard let vault, FileManager.default.fileExists(atPath: url.path) else { return }
        do { apps = try JSONDecoder().decode([BuiltApp].self, from: vault.read(url)) } catch { problem = "\(error)" }
    }

    /// The newest is last.
    public mutating func remember(_ app: BuiltApp) throws {
        guard let vault, problem == nil else {
            apps = apps.filter { $0.root != app.root || $0.path != app.path }.suffix(99) + [app]
            throw ToolError("This app will be forgotten when siri ends, because the list of apps could not be saved.")
        }
        let lock = open(url.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw ToolError("Cannot lock the app list.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw ToolError("Cannot lock the app list.") }
        defer { flock(lock, LOCK_UN) }
        if FileManager.default.fileExists(atPath: url.path) {
            do { apps = try JSONDecoder().decode([BuiltApp].self, from: vault.read(url)) }
            catch { problem = "\(error)"; throw ToolError("Cannot read the app list; it was left unchanged.") }
        } else { apps = [] }
        apps = apps.filter { $0.root != app.root || $0.path != app.path }.suffix(99) + [app]
        try vault.write(JSONEncoder().encode(apps), to: url)
    }

    public func latest(in root: String) -> BuiltApp? { apps.last { $0.root == root } }

    /// The app that a short message such as "open my job tracker" asks for.
    /// One from this project comes first, then the newest.
    public func asked(for message: String, in root: String) -> BuiltApp? {
        let text = message.lowercased().replacing("’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?\n"))
        guard let found = text.wholeMatch(of: /(?:(?:ok|okay|hey|great|please|now|let's|can you|could you|i want to)[, ]+)*(?:open|launch|start|run|show)(?: me)?(?: up)? (?:my|the|our) ([a-z0-9' -]{2,60})/) else { return nil }
        let name = nameWords(String(found.1)), fitting = apps.filter { $0.fits(name) }
        return fitting.last { $0.root == root } ?? fitting.last
    }
}

/// Opens a page in the default browser. HTML files often belong to an editor, so
/// this asks for the app that opens web addresses. Returns the app's name.
@MainActor public func openInBrowser(_ page: URL) async throws -> String {
    // For tests and other browsers: a program that gets the file's path.
    if let program = ProcessInfo.processInfo.environment["SIRI_BROWSER"], !program.isEmpty {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = [page.path]
        try process.run()
        return (program as NSString).lastPathComponent
    }
    guard let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { throw ToolError("No default browser is set.") }
    _ = try await NSWorkspace.shared.open([page], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    return browser.deletingPathExtension().lastPathComponent
}
