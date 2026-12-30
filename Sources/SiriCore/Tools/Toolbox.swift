import Foundation

/// Does the work behind every tool. Methods never suspend, so the actor
/// handles one tool call, and one approval question, at a time.
public actor Toolbox {
    static let maxOutput = 6_000
    static let maxCalls = 15
    /// Most text all tools together return for one request, so that a request
    /// that reads many files still fits in the model's memory.
    static let maxRequestOutput = 14_000
    static let planOnly = "Error: Plan mode is on, so nothing can be changed or run. Reply with a short plan instead."
    static let refusal = "The user refused this. Do not try again. Ask what they want instead."

    var workspace: Workspace
    let ui: any UserInterface
    let modes: ModeSwitch
    let launch: @Sendable ([String]) -> Bool
    private var calls = 0
    private var returned = 0
    private var room: Int { min(Self.maxOutput, max(800, Self.maxRequestOutput - returned)) }
    /// Whether this request changed a file or started a command.
    public var acted = false
    /// Files the model has seen in this chat, with the content it saw.
    private var seen: [URL: Data] = [:]
    /// How often a change to a file was sent back for broken syntax.
    private var rejected: [URL: Int] = [:]
    /// Files with a change that was sent back for removing existing functions.
    private var warned: Set<URL> = []
    private var mayRemove = false
    /// How often each error came up in this request.
    private var failures: [String: Int] = [:]
    /// Files changed since the current request began.
    public private(set) var changed: Set<String> = []
    /// The changes of the current request as text.
    public private(set) var changeText = ""
    /// Changed files that already held unsaved work of the user.
    public private(set) var mixed: Set<String> = []
    /// The project's test command, and whether the user has agreed to it.
    public private(set) var testCommand: String?
    var trustsTests = false

    public init(workspace: Workspace, ui: any UserInterface, modes: ModeSwitch? = nil, launch: @escaping @Sendable ([String]) -> Bool = launchApp) {
        self.workspace = workspace
        self.ui = ui
        self.launch = launch
        self.modes = modes ?? ModeSwitch(root: workspace.root)
    }

    /// Call before each user request: resets the tool-call limit.
    /// `mayRemove` says that the user asked to take code away.
    public func beginRequest(mayRemove: Bool = false) {
        self.mayRemove = mayRemove
        failures = [:]
        calls = 0
        returned = 0
        acted = false
        changed = []
        changeText = ""
        mixed = []
        rejected = [:]
        warned = []
    }

    public func setTestCommand(_ command: String?, trusted: Bool) {
        testCommand = command
        trustsTests = trusted
    }

    /// A new round of tool calls within the same request.
    public func allowMoreCalls() { calls = 0; returned = 0; failures = [:] }

    /// Runs the project's tests. Nil when the user said no.
    public func runTests() -> (passed: Bool, output: String)? {
        guard let testCommand, modes.current != .plan else { return nil }
        let result = runCommand(testCommand, timeout: 180)
        return result == Self.refusal || result.hasPrefix("[stopped by the user") ? nil : (result.hasPrefix("[exit code 0]"), result)
    }

    /// Asks the user a yes or no question outside a tool call.
    public func ask(_ title: String, details: [String], question: String) -> Bool {
        ui.approve(title, preview: details.map { PreviewLine(text: $0, style: nil) }, question: question)
    }

    /// Call when the chat starts over, since the model no longer knows the files.
    public func beginChat() { seen = [:]; failures = [:] }

    /// Returns once any tool call in progress has finished.
    public func settle() {}

    public func undo() -> String {
        do { return try workspace.undo() } catch { return "Error: \(error)" }
    }

    /// Errors go back to the model as text, so it can correct itself.
    func attempt(_ work: () throws -> String) -> String {
        calls += 1
        guard calls <= Self.maxCalls else { return "Error: tool limit reached. Stop calling tools and tell the user what is left to do." }
        do {
            // `readFile` already fits; this shortens the others. The extra 200 leave its note whole.
            let result = trim(try work(), to: room + 200)
            returned += result.count
            return result
        } catch {
            failures["\(error)", default: 0] += 1
            guard failures["\(error)"]! < 3 else {
                // Left alone, the model repeats the same call until the limit.
                calls = Self.maxCalls
                return "Error: this failed the same way 3 times. Stop calling tools and tell the user what went wrong."
            }
            return "Error: \(error)"
        }
    }

    func listFiles(_ path: String?) -> String {
        attempt {
            let url = try workspace.resolve(path.flatMap { $0.isEmpty ? nil : $0 } ?? ".")
            ui.note("Listing \(workspace.relative(url))")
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
            ui.note("Reading \(name)")
            let data = try workspace.data(at: url)
            let text = try workspace.text(data, name: name).replacingOccurrences(of: "\r\n", with: "\n")
            seen[url] = data
            if text.isEmpty { return "[\(name) is empty]" }
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            let start = max(1, startLine ?? 1)
            func page(from first: Int) -> [String] {
                var taken: [String] = [], size = 0
                for line in lines[(first - 1)...] {
                    size += line.count + 1
                    if size > room, !taken.isEmpty { break }
                    taken.append(line)
                }
                return taken
            }
            // The model often invents a small startLine and then misses the top
            // of the file, so a line on the first page gets that whole page.
            var first = 1, taken = page(from: 1)
            if start > taken.count, taken.count < lines.count {
                guard start <= lines.count else { throw ToolError("\(name) has only \(lines.count) lines.") }
                first = start
                taken = page(from: start)
            }
            let last = first + taken.count - 1
            let body = trim(taken.joined(separator: "\n"), to: room)
            if first == 1, last == lines.count { return body }
            let more = last < lines.count ? " Use startLine \(last + 1) for more." : ""
            return body + "\n[lines \(first)-\(last) of \(lines.count).\(more)]"
        }
    }

    func search(_ query: String) -> String {
        attempt {
            guard !query.isEmpty else { throw ToolError("Search text is empty.") }
            ui.note("Searching for \(query)")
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
            try requireSeen(url, before)
            let raw = try workspace.text(before, name: name)
            // Work with plain line breaks, then restore Windows ones.
            let windows = raw.contains("\r\n")
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            if windows, text.replacingOccurrences(of: "\n", with: "\r\n") != raw {
                throw ToolError("\(name) mixes line break styles, so it cannot be edited safely.")
            }
            guard !oldText.isEmpty else { throw ToolError("oldText is empty.") }
            guard oldText != newText else { throw ToolError("oldText and newText are the same, so nothing would change. \(name) already contains this text. If something is wrong, newText must be different code.") }
            let count = text.components(separatedBy: oldText).count - 1
            guard count > 0 else {
                if let exact = sameExceptSpacing(oldText, in: text) {
                    throw ToolError("oldText was not found, because its spaces or line breaks differ. Call edit_file again with exactly this as oldText, and format newText the same way:\n\(exact)")
                }
                throw ToolError("oldText was not found. Copy it exactly from read_file, including indentation.")
            }
            guard count == 1 else { throw ToolError("oldText matches \(count) places. Include more lines around it.") }
            let newText = withoutRepeatedEnd(in: text, oldText: oldText, newText: newText)
            if let line = repeatedLine(in: text, oldText: oldText, newText: newText) {
                throw ToolError("newText repeats the line `\(line)` that comes right after oldText, which would duplicate it. Make oldText cover every line that newText replaces.")
            }
            let edited = text.replacingOccurrences(of: oldText, with: newText, options: .literal)
            let result = windows ? edited.replacingOccurrences(of: "\n", with: "\r\n") : edited
            return try save(result, to: url, path: path, before: before, title: "edit \(name)", preview: diff(from: text, to: edited), replaced: oldText, replacement: newText)
        }
    }

    func writeFile(_ path: String, content: String) -> String {
        attempt {
            let url = try workspace.resolve(path)
            let name = workspace.relative(url)
            var info = stat()
            let before = lstat(url.path, &info) == 0 ? try workspace.data(at: url) : nil
            if let before { try requireSeen(url, before) }
            let old = try before.map { try workspace.text($0, name: name) } ?? ""
            guard before == nil || old != content else { throw ToolError("\(name) already has this content.") }
            return try save(content, to: url, path: path, before: before, title: "\(before == nil ? "create" : "replace") \(name)", preview: diff(from: old, to: content), replaced: old, replacement: content)
        }
    }

    /// Editing from memory or a guess is the main cause of wrong edits.
    private func requireSeen(_ url: URL, _ data: Data) throws {
        guard let known = seen[url] else { throw ToolError("Call read_file on \(workspace.relative(url)) first, then edit it.") }
        guard known == data else { throw ToolError("\(workspace.relative(url)) changed since you read it. Call read_file again.") }
    }

    private func save(_ content: String, to url: URL, path: String, before: Data?, title: String, preview: [PreviewLine], replaced: String, replacement: String) throws -> String {
        let data = Data(content.utf8)
        guard data.count <= Workspace.maxFileSize else { throw ToolError("The new content is too large.") }
        if modes.current == .plan { return Self.planOnly }
        // Send broken code back to the model. After two tries the user decides.
        var preview = preview, doubtful = false
        let name = workspace.relative(url)
        let old = before.flatMap { String(data: $0, encoding: .utf8) }
        if let problem = syntaxProblem(in: content, name: name), old.map({ syntaxProblem(in: $0, name: name) == nil }) ?? true {
            rejected[url, default: 0] += 1
            guard rejected[url]! > 2 else {
                ui.note("Found a syntax error in the change, trying again")
                throw ToolError("This change was not applied because \(name) would have a syntax error: \(problem)\nCall the tool again with the complete text. If your text was cut off at a double quote, use single quotes instead.")
            }
            doubtful = true
            preview.append(PreviewLine(text: "WARNING: this change has a syntax error: \(problem.replacing("\n", with: " "))", style: .yellow))
        }
        // Asked to add a function, the model often replaces the others with it.
        let lost = mayRemove ? [] : lostDefinitions(from: old ?? "", to: content)
        if !lost.isEmpty {
            let names = lost.joined(separator: ", ")
            guard !warned.insert(url).inserted else {
                ui.note("The change would remove \(names), trying again")
                let both = [replaced, replacement].map { $0.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n") + "\n"
                let example = both.count <= 3_000 ? "To keep \(names) and add your code, make the call again with exactly this as the new text:\n\(both)" : "Make the call again with new text that also contains \(names)."
                throw ToolError("This change was not applied because it would delete \(names) from \(name). \(example)")
            }
            doubtful = true
            preview.append(PreviewLine(text: "WARNING: this change removes \(names)", style: .yellow))
        }
        if modes.current.appliesChanges, !doubtful {
            ui.show(title, preview: preview)
        } else {
            guard ui.approve(title, preview: preview, question: "Apply this change?") else { return Self.refusal }
        }
        // The file or a link may have changed while the question was open.
        guard try workspace.resolve(path) == url, (try? Data(contentsOf: url)) == before else {
            throw ToolError("\(workspace.relative(url)) changed while waiting for approval. Read it again.")
        }
        if !changed.contains(name), modes.current == .auto, before != nil, !Git(root: workspace.root).isClean(name) { mixed.insert(name) }
        try workspace.write(data, to: url, replacing: before)
        acted = true
        failures = [:]
        seen[url] = data
        changed.insert(name)
        changeText += "\(name)\n" + preview.map(\.text).joined(separator: "\n") + "\n"
        return before == nil ? "Created." : "Edited."
    }
}

/// The model sometimes gives one line as oldText and the whole block as newText.
/// Returns the following line when newText already contains it and oldText does not.
func repeatedLine(in text: String, oldText: String, newText: String) -> String? {
    guard let range = text.range(of: oldText, options: .literal) else { return nil }
    func lines(_ part: some StringProtocol) -> [String] {
        part.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    // Skip the rest of a partly matched line and trivial lines such as `}`.
    let next = lines(text[range.upperBound...]).dropFirst(oldText.hasSuffix("\n") ? 0 : 1).first { $0.count >= 6 }
    guard let next, lines(newText).contains(next), !lines(oldText).contains(next) else { return nil }
    return next
}

/// The model sometimes adds the lines that follow oldText to newText. When they
/// match the file, apart from blank lines, leaves them out of the change.
func withoutRepeatedEnd(in text: String, oldText: String, newText: String) -> String {
    guard let range = text.range(of: oldText, options: .literal), oldText.hasSuffix("\n") || text[range.upperBound...].hasPrefix("\n") else { return newText }
    func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    let after = text[range.upperBound...].components(separatedBy: "\n").filter { !isBlank($0) }
    let new = newText.components(separatedBy: "\n"), filled = new.indices.filter { !isBlank(new[$0]) }
    for count in stride(from: min(after.count, filled.count - 1), to: 0, by: -1) {
        // A lone short line such as `}` may well be new.
        guard filled.suffix(count).map({ new[$0] }) == Array(after[..<count]), after[..<count].contains(where: { $0.trimmingCharacters(in: .whitespaces).count >= 6 }) else { continue }
        let kept = new[...filled[filled.count - count - 1]].joined(separator: "\n")
        return oldText.hasSuffix("\n") ? kept + "\n" : kept
    }
    return newText
}

/// The one place in the file that matches when spaces and line breaks are ignored.
func sameExceptSpacing(_ wanted: String, in text: String) -> String? {
    let wanted = wanted.filter { !$0.isWhitespace }
    guard wanted.count >= 6 else { return nil }
    let filled = text.indices.filter { !text[$0].isWhitespace }, squeezed = String(filled.map { text[$0] })
    let parts = squeezed.components(separatedBy: wanted)
    guard parts.count == 2 else { return nil }
    let start = parts[0].count
    return String(text[filled[start]...filled[start + wanted.count - 1]])
}

/// Shortens long output but keeps the start and the end.
func trim(_ text: String, to limit: Int = Toolbox.maxOutput) -> String {
    guard text.count > limit else { return text }
    let half = limit / 2
    return "\(text.prefix(half))\n[... \(text.count - 2 * half) characters removed ...]\n\(text.suffix(half))"
}

/// Functions and types whose name and first line of code are both gone. A renamed
/// one keeps its code, so it does not count.
func lostDefinitions(from old: String, to new: String) -> [String] {
    func definitions(in text: String) -> [(name: String, code: String)] {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.enumerated().compactMap { index, line in
            guard let match = line.firstMatch(of: /^(?:(?:export|default|public|private|fileprivate|internal|open|static|final|override|mutating|async|pub)\s+)*(?:def|func|function|fn|class|struct|enum)\s+([A-Za-z_]\w*)/) else { return nil }
            return (String(match.1), lines[(index + 1)...].first { !$0.isEmpty } ?? "")
        }
    }
    let kept = Set(definitions(in: new).map(\.name)), code = Set(new.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    return definitions(in: old).filter { !kept.contains($0.name) && ($0.code.isEmpty || !code.contains($0.code)) }.map(\.name)
}

/// Whether the user's own words ask to take code away.
public func asksToRemove(_ request: String) -> Bool {
    request.contains(/\b(?:remov|delet|drop|replac|rewrit|merg|clean|simplif|get rid|start over)/.ignoresCase())
}
