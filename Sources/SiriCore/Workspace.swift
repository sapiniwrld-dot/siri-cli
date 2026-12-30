import Foundation

public struct ToolError: Error, Equatable, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

/// File access limited to one folder, with undo.
public struct Workspace {
    struct Change {
        let url: URL
        let before: Data?
        let after: Data
    }

    static let maxFileSize = 1_000_000
    static let maxVisited = 5_000
    static let skippedFolders: Set<String> = ["node_modules", "build", "dist", "target", "venv", "__pycache__"]

    public let root: String
    private var changes: [Change] = []

    public init(root: String) throws {
        guard let real = Self.realPath(root) else { throw ToolError("Cannot open folder \(root).") }
        self.root = real
    }

    private static func realPath(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    /// Turns a path from the model into a real location inside the folder.
    /// Symlinks are resolved first, so a link cannot lead outside.
    func resolve(_ path: String) throws -> URL {
        guard !path.isEmpty, !path.contains("\0") else { throw ToolError("Invalid path.") }
        guard !path.hasPrefix("~") else { throw ToolError("\(path) is outside the project folder.") }
        let full = path.hasPrefix("/") ? path : root + "/" + path
        // Reject before resolving, so `missing/../..` cannot confuse the walk below.
        guard !full.split(separator: "/").contains("..") else { throw ToolError("Paths cannot contain `..`.") }

        var existing = full
        var missing: [String] = []
        while true {
            if let real = Self.realPath(existing) {
                existing = real
                break
            }
            var info = stat()
            guard lstat(existing, &info) != 0, errno == ENOENT else { throw ToolError("Cannot open \(path).") }
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        let resolved = missing.reduce(existing) { ($0 as NSString).appendingPathComponent($1) }
        guard resolved == root || resolved.hasPrefix(root == "/" ? "/" : root + "/") else {
            throw ToolError("\(path) is outside the project folder.")
        }
        guard !Self.isBlocked(resolved), !Self.isBlocked(full) else {
            throw ToolError("\(path) is blocked because it may hold secrets or git internals.")
        }
        return URL(fileURLWithPath: resolved)
    }

    static func isBlocked(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        if parts.contains(where: { [".git", ".ssh", ".aws", ".gnupg", ".kube"].contains($0) }) { return true }
        guard let name = parts.last else { return false }
        if [".env.example", ".env.sample", ".env.template"].contains(name) { return false }
        return name == ".env" || name.hasPrefix(".env.")
            || [".netrc", ".npmrc", ".pypirc", ".git-credentials", "credentials", "credentials.json"].contains(name)
            || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: name.hasPrefix)
            || [".pem", ".key", ".p12", ".pfx", ".keychain-db"].contains(where: name.hasSuffix)
    }

    func relative(_ url: URL) -> String {
        url.path == root ? "." : String(url.path.dropFirst(root == "/" ? 1 : root.count + 1))
    }

    func data(at url: URL) throws -> Data {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw ToolError("\(relative(url)) does not exist. Use list_files to see the files.")
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ToolError("\(relative(url)) is not a file.") }
        guard info.st_size <= Self.maxFileSize else { throw ToolError("\(relative(url)) is too large.") }
        do { return try Data(contentsOf: url) } catch { throw ToolError("Cannot read \(relative(url)).") }
    }

    func text(_ data: Data, name: String) throws -> String {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ToolError("\(name) is not a text file.")
        }
        return text
    }

    /// Visible files under a folder. `complete` is false when the walk was cut short.
    func files(under url: URL) -> (paths: [URL], complete: Bool) {
        var found: [URL] = []
        var visited = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey]
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let item = walker?.nextObject() as? URL {
            visited += 1
            if visited > Self.maxVisited || Task.isCancelled { return (found, false) }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if Self.skippedFolders.contains(item.lastPathComponent) { walker?.skipDescendants() }
            } else if values?.isRegularFile == true, !Self.isBlocked(item.path) {
                found.append(item)
            }
        }
        return (found.sorted { $0.path < $1.path }, true)
    }

    mutating func write(_ data: Data, to url: URL, replacing before: Data?) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw ToolError("Cannot write \(relative(url)).")
        }
        changes.append(Change(url: url, before: before, after: data))
    }

    /// Reverts the last change, unless the file was changed again since.
    public mutating func undo() throws -> String {
        guard let change = changes.last else { throw ToolError("Nothing to undo.") }
        let name = relative(change.url)
        guard try resolve(change.url.path) == change.url, (try? Data(contentsOf: change.url)) == change.after else {
            throw ToolError("\(name) changed since that edit, so it was left alone.")
        }
        do {
            if let before = change.before {
                try before.write(to: change.url, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: change.url)
            }
        } catch {
            throw ToolError("Cannot restore \(name).")
        }
        changes.removeLast()
        return change.before == nil ? "Removed \(name)." : "Restored \(name)."
    }
}
