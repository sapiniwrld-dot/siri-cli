import Foundation

/// Saves finished work to git. Never forces, never touches files the
/// assistant did not change.
public struct Git: Sendable {
    let root: String

    public init(root: String) { self.root = root }

    func run(_ arguments: [String], timeout: TimeInterval = 20) -> (ok: Bool, output: String) {
        guard let result = shell(arguments, timeout: timeout) else { return (false, "") }
        return (result.end == .exited(0), result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Like `run`, for output that has to be whole. `complete` is false when it is not.
    func runWhole(_ arguments: [String]) -> (complete: Bool, output: String) {
        guard let result = shell(arguments, timeout: 20, keep: 4_000_000) else { return (false, "") }
        return (result.end == .exited(0) && !result.cut, result.output)
    }

    private func shell(_ arguments: [String], timeout: TimeInterval, keep: Int = Toolbox.maxOutput) -> CommandResult? {
        let quoted = arguments.map { "'" + $0.replacing("'", with: "'\\''") + "'" }.joined(separator: " ")
        return try? runShell("GIT_TERMINAL_PROMPT=0 GIT_LITERAL_PATHSPECS=1 git \(quoted)", in: root, timeout: timeout, keep: keep)
    }

    public var isRepository: Bool { run(["rev-parse", "--is-inside-work-tree"]).output == "true" }

    /// True when the file has no unsaved work of the user in it.
    func isClean(_ file: String) -> Bool {
        let status = run(["status", "--porcelain", "--", file])
        return status.ok && status.output.isEmpty
    }

    /// Commits only these files. Returns a short description, or an error text.
    public func commit(_ files: [String], message: String) -> (ok: Bool, text: String) {
        let added = run(["add", "--"] + files)
        guard added.ok else { return (false, added.output) }
        let done = run(["commit", "-m", message, "--"] + files, timeout: 120)
        guard done.ok else { return (false, String(done.output.suffix(400))) }
        return (true, run(["log", "-1", "--format=%h %s"]).output)
    }

    /// What a push would send. Nil when there is nothing to push or nowhere to push it.
    public func pending() -> (target: String, commits: [String], address: String)? {
        let target = run(["rev-parse", "--abbrev-ref", "@{upstream}"])
        guard target.ok else { return nil }
        let commits = run(["log", "--format=%h %s", "@{upstream}..HEAD"])
        guard commits.ok, !commits.output.isEmpty else { return nil }
        let remote = String(target.output.split(separator: "/")[0])
        // Hide a name or token stored in the address.
        let address = run(["remote", "get-url", "--push", remote]).output.replacingOccurrences(of: #"//[^/@]*@"#, with: "//", options: .regularExpression)
        return (target.output, commits.output.components(separatedBy: "\n"), address)
    }

    public func push() -> (ok: Bool, text: String) {
        let target = run(["rev-parse", "--abbrev-ref", "@{upstream}"]).output
        guard let slash = target.firstIndex(of: "/") else { return (false, "This branch has no remote branch.") }
        let result = run(["push", String(target[..<slash]), "HEAD:refs/heads/" + target[target.index(after: slash)...]], timeout: 120)
        return (result.ok, String(result.output.suffix(400)))
    }
}

/// A commit message from the user's request.
public func commitMessage(for request: String) -> String {
    let line = request.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count <= 68 ? line : String(line.prefix(67)) + "…"
}
