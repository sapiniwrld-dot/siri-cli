import Foundation

/// Does the work behind every tool. Methods never suspend, so the actor
/// handles one tool call, and one approval question, at a time.
public actor Toolbox {
    static let maxOutput = 6_000
    static let refusal = "The user refused this. Do not try again. Ask what they want instead."

    var workspace: Workspace
    let ui: any UserInterface

    public init(workspace: Workspace, ui: any UserInterface) {
        self.workspace = workspace
        self.ui = ui
    }

    public func undo() -> String { attempt { try workspace.undo() } }

    /// Errors go back to the model as text, so it can correct itself.
    func attempt(_ work: () throws -> String) -> String {
        do { return try work() } catch { return "Error: \(error)" }
    }

    func listFiles(_ path: String?) -> String {
        attempt {
            let url = try workspace.resolve(path.flatMap { $0.isEmpty ? nil : $0 } ?? ".")
            ui.note("list \(workspace.relative(url))")
            let (files, complete) = workspace.files(under: url)
            if files.isEmpty { return "No files." }
            let text = files.map(workspace.relative).joined(separator: "\n")
            return trim(text) + (complete ? "" : "\n[list is incomplete: too many files]")
        }
    }

    func readFile(_ path: String, startLine: Int?) -> String {
        attempt {
            let url = try workspace.resolve(path)
            let name = workspace.relative(url)
            ui.note("read \(name)")
            let text = try workspace.text(workspace.data(at: url), name: name).replacingOccurrences(of: "\r\n", with: "\n")
            if text.isEmpty { return "[\(name) is empty]" }
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            let first = max(1, startLine ?? 1)
            guard first <= lines.count else { throw ToolError("\(name) has only \(lines.count) lines.") }
            var taken: [String] = [], size = 0
            for line in lines[(first - 1)...] {
                size += line.count + 1
                if size > Self.maxOutput, !taken.isEmpty { break }
                taken.append(line)
            }
            let last = first + taken.count - 1
            let body = trim(taken.joined(separator: "\n"))
            if first == 1, last == lines.count { return body }
            let more = last < lines.count ? " Use startLine \(last + 1) for more." : ""
            return body + "\n[lines \(first)-\(last) of \(lines.count).\(more)]"
        }
    }

    func search(_ query: String) -> String {
        attempt {
            guard !query.isEmpty else { throw ToolError("Search text is empty.") }
            ui.note("search \(query)")
            var matches: [String] = []
            let (files, complete) = try workspace.files(under: workspace.resolve("."))
            outer: for file in files {
                if Task.isCancelled { break }
                guard let data = try? workspace.data(at: file), let text = try? workspace.text(data, name: "") else { continue }
                for (index, line) in text.components(separatedBy: "\n").enumerated()
                where line.range(of: query, options: .caseInsensitive) != nil {
                    matches.append("\(workspace.relative(file)):\(index + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(160))")
                    if matches.count == 40 { matches.append("[more matches not shown]"); break outer }
                }
            }
            let note = complete ? "" : "\n[search is incomplete: too many files]"
            return (matches.isEmpty ? "No matches." : trim(matches.joined(separator: "\n"))) + note
        }
    }

    func editFile(_ path: String, oldText: String, newText: String) -> String {
        attempt {
            let url = try workspace.resolve(path)
            let name = workspace.relative(url)
            let before = try workspace.data(at: url)
            let raw = try workspace.text(before, name: name)
            // Work with plain line breaks, then restore Windows ones.
            let windows = raw.contains("\r\n")
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            if windows, text.replacingOccurrences(of: "\n", with: "\r\n") != raw {
                throw ToolError("\(name) mixes line break styles, so it cannot be edited safely.")
            }
            guard !oldText.isEmpty else { throw ToolError("oldText is empty.") }
            guard oldText != newText else { throw ToolError("oldText and newText are the same.") }
            let count = text.components(separatedBy: oldText).count - 1
            guard count > 0 else {
                throw ToolError("oldText was not found. Copy it exactly from read_file, including indentation.")
            }
            guard count == 1 else { throw ToolError("oldText matches \(count) places. Include more lines around it.") }
            let edited = text.replacingOccurrences(of: oldText, with: newText, options: .literal)
            let result = windows ? edited.replacingOccurrences(of: "\n", with: "\r\n") : edited
            return try save(result, to: url, path: path, before: before, title: "edit \(name)", preview: diff(from: text, to: edited))
        }
    }

    func writeFile(_ path: String, content: String) -> String {
        attempt {
            let url = try workspace.resolve(path)
            let name = workspace.relative(url)
            var info = stat()
            let before = lstat(url.path, &info) == 0 ? try workspace.data(at: url) : nil
            let old = try before.map { try workspace.text($0, name: name) } ?? ""
            guard before == nil || old != content else { throw ToolError("\(name) already has this content.") }
            return try save(content, to: url, path: path, before: before, title: "\(before == nil ? "create" : "replace") \(name)", preview: diff(from: old, to: content))
        }
    }

    private func save(_ content: String, to url: URL, path: String, before: Data?, title: String, preview: [PreviewLine]) throws -> String {
        let data = Data(content.utf8)
        guard data.count <= Workspace.maxFileSize else { throw ToolError("The new content is too large.") }
        guard ui.approve(title, preview: preview, question: "Apply?") else { return Self.refusal }
        // The file or a link may have changed while the question was open.
        guard try workspace.resolve(path) == url, (try? Data(contentsOf: url)) == before else {
            throw ToolError("\(workspace.relative(url)) changed while waiting for approval. Read it again.")
        }
        try workspace.write(data, to: url, replacing: before)
        return before == nil ? "Created." : "Edited."
    }
}

/// Shortens long output but keeps the start and the end.
func trim(_ text: String, to limit: Int = Toolbox.maxOutput) -> String {
    guard text.count > limit else { return text }
    let half = limit / 2
    return "\(text.prefix(half))\n[... \(text.count - 2 * half) characters removed ...]\n\(text.suffix(half))"
}
