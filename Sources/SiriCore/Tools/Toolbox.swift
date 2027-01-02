import Foundation

/// Does the work behind every tool. Methods never suspend, so the actor
/// handles one tool call, and one approval question, at a time.
public actor Toolbox {
    static let maxOutput = 6_000
    static let maxCalls = 15
    /// Most text all tools together return for one request, so that a request
    /// that reads many files still fits in the model's memory.
    static let maxRequestOutput = 10_000
    static let planOnly = "Error: Plan mode is on, so nothing can be changed or run. Reply with a short plan instead."
    public static var refused: String { refusal }
    static let refusal = "The user refused this. Do not try again. Ask what they want instead."

    var workspace: Workspace
    let ui: any UserInterface
    let modes: ModeSwitch
    let launch: @Sendable ([String]) -> Bool
    private var calls = 0
    private var returned = 0
    private var budget: Int { Self.maxRequestOutput / (small ? 2 : 1) }
    private var room: Int { min(Self.maxOutput, max(800, budget - returned)) }
    /// Files the model has seen in this chat, with the content it saw.
    private var seen: [URL: Data] = [:]
    /// How often a change to a file was sent back for broken syntax.
    private var rejected: [URL: Int] = [:]
    /// How often a change to a file was sent back for removing existing functions.
    private var warned: [URL: Int] = [:]
    /// How often a change to a file was sent back for repeating existing functions.
    private var repeated: [URL: Int] = [:]
    /// Files whose unknown names were pointed out once in this request.
    private var unknown: Set<URL> = []
    private var mayRemove = false
    /// What this request did, for a fresh session that continues it.
    var log: [String] = []
    /// Whether this request really ran a command or opened an app.
    public var ran: Bool { log.contains { $0.hasPrefix("Ran ") || $0.hasPrefix("Opened ") } }
    private var reported = 0
    /// Files the request names, and files read or changed for it.
    private var named: [String] = []
    private var touched: Set<String> = []
    /// Whether every named file is meant to change.
    private var sweeping = false
    private var wantsChange = false
    private var newFileRequested = false
    private var retriedNewFile = false
    private var markdownChecklist = false
    /// Whether a file was not read for lack of room.
    private var held = false
    /// The one file this part works on, those that had their turn without a
    /// change, and those where something went wrong.
    private var focus: String?
    private var settled: Set<String> = []
    private var failed: [String] = []
    private var refused = false
    private var rounds = 0
    /// How often the file in focus had a turn without being changed.
    private var tries = 0
    /// Whether the request is the same change in many files and nothing else.
    private var oneByOne = false
    /// The old and new name when the request is a rename.
    private var rename: (old: String, new: String)?
    /// Named files that used the old name when the request began.
    private var hadOldName: Set<String> = []
    /// Every name in the request, to find the parts of a long file it is about.
    private var mentioned: Set<String> = []
    /// The request itself, and whether it only asks something.
    var wording = ""
    var onlyAsks = false
    /// Filter values that were questioned once in this request.
    private var doubted: Set<String> = []
    /// The newest result that is one value, to check the reply against.
    var lastValue: (file: String, label: String, value: String)?
    /// How many queries were answered in this request.
    var answers = 0
    /// Whether the request is a rename and nothing else.
    private var onlyRename = false
    /// What the model has looked at since the last change, to notice going in circles.
    private var looked: [String: Int] = [:]
    /// Files that are longer than what the model saw of them.
    private var partly: Set<URL> = []
    private var outOfCalls = false
    /// Set after the memory was full: less text per part.
    private var small = false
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
    /// `request` is the user's own text, to check later that no file it names was missed.
    public func beginRequest(_ request: String = "", mayRemove: Bool = false) {
        // Editors attach files by their full path.
        let request = request.replacing(workspace.root + "/", with: "")
        // "Do not touch b.py" names a file that has to stay as it is.
        let excludes = request.contains(/\b(?:don'?t|don’t|do not|not|never|except|without|leave|only|unlike|like)\b/.ignoresCase())
        wantsChange = request.contains(/\b(?:chang|fix|add|renam|set|replac|updat|mak|convert|edit|improv|refactor|translat)/.ignoresCase())
        newFileRequested = isFileCreationRequest(request)
        retriedNewFile = false
        markdownChecklist = newFileRequested && request.contains(/\bmarkdown\b/.ignoresCase()) && request.contains(/\bchecklist\b/.ignoresCase()) && !request.contains(/\b(?:without|no)\s+(?:markdown\s+)?checkbox(?:es)?\b/.ignoresCase())
        wantsChange = wantsChange || newFileRequested
        // "Do all files need a change?" is a question; "Can you change them?" is not.
        let asks = request.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") && !request.contains(/^\s*(?:can|could|would|will|please)\b/.ignoresCase())
        let hasFileName = wantsChange && !excludes && !asks && request.contains(/\w\.\w/)
        wording = request.trimmingCharacters(in: .whitespacesAndNewlines)
        onlyAsks = isOnlyQuestion(wording)
        doubted = []
        lastValue = nil
        answers = 0
        mentioned = Set(request.prefix(4_000).matches(of: /[A-Za-z_]\w{2,}/).map { String($0.0) })
        rename = excludes || asks ? nil : renameAsked(in: request)
        let files = hasFileName || rename != nil ? (try? workspace.resolve(".")).map { workspace.files(under: $0).paths.map(workspace.relative) } ?? [] : []
        named = hasFileName ? namedFiles(in: request, files: files) : []
        // Without a file name, a rename is meant for every file that uses the name.
        let everywhere = rename != nil && (!request.contains(/\w\.\w/) || meansWholeProject(request))
        if everywhere { named += files.filter { !named.contains($0) && hasOldName($0) } }
        hadOldName = Set(named.filter(hasOldName))
        onlyRename = rename != nil && asksOnlyToRename(request, files: named)
        sweeping = onlyRename || everywhere || !numberedNames(in: request).isEmpty || request.contains(/\b(?:all|every|each|both)\b/.ignoresCase())
        let more = request.contains(/\b(?:creat|new file|then|run|test|delet|mov|cop|merg|split|commit)/.ignoresCase())
        oneByOne = sweeping && !more && named.count >= (everywhere ? 1 : 3)
        held = false
        focus = nil
        tries = 0
        settled = []
        failed = []
        touched = []
        refused = false
        rounds = 0
        self.mayRemove = mayRemove
        allowMoreCalls()
        log = []
        small = false
        reported = 0
        changed = []
        changeText = ""
        mixed = []
        rejected = [:]
        warned = [:]
        repeated = [:]
        unknown = []
    }

    public func setTestCommand(_ command: String?, trusted: Bool) {
        testCommand = command
        trustsTests = trusted
    }

    /// What to add to the request before the first part. The same change in many
    /// files goes one file at a time from the start: left to itself, the model
    /// reads them all at once and runs out of memory or tool calls.
    public func firstPart() -> String? {
        if let note = renameByItself() { return note }
        if newFileRequested, modes.current != .plan {
            return "[Create the requested file with write_file. Choose a suitable filename with the right extension if none was given. \(markdownChecklist ? "For a Markdown checklist use - [ ] checkboxes. " : "")The app will ask the user before saving. Do not claim the file exists until write_file says Created.]"
        }
        guard oneByOne, modes.current != .plan, let first = named.first else { return nil }
        focus = first
        startPart()
        ui.note("Working on \(named.count) files, one at a time")
        return turn(for: first, done: "")
    }

    /// A plain rename needs no model, which typed whole files for it. Every file
    /// still goes through the same checks and questions as other changes.
    private func renameByItself() -> String? {
        guard onlyRename, let rename, modes.current != .plan, !named.isEmpty else { return nil }
        let uses = named.filter(hasOldName)
        guard !uses.isEmpty, !uses.contains(where: { name in
            guard let url = try? workspace.resolve(name), let data = try? workspace.data(at: url), let text = try? workspace.text(data, name: name) else { return true }
            return !wholeWord(rename.new, in: text).isEmpty // the new name is taken
        }) else { return nil }
        startPart()
        for name in uses {
            guard !Task.isCancelled, let url = try? workspace.resolve(name), let data = try? workspace.data(at: url) else { continue }
            allowMoreCalls() // The limit is for the model, not for the app.
            seen[url] = data
            _ = editFile(name, oldText: rename.old, newText: rename.new)
            if refused { return "[The user refused this rename. Do not change anything. Ask in one short sentence what they want instead.]" }
        }
        allowMoreCalls()
        let done = uses.filter { !hasOldName($0) }, left = uses.filter(hasOldName)
        named = left
        return "[The app has already renamed \(rename.old) to \(rename.new) in \(done.joined(separator: ", "))." + (left.isEmpty ? " Nothing is left to do. Do not call any tools. Reply with one short sentence that says so.]" : " It did not work in \(left.joined(separator: ", ")). Do that now.]")
    }

    /// Naming the tools matters: told only to "make the change", the model typed
    /// the whole changed file as its reply.
    private func turn(for name: String, done: String, again: Bool = false) -> String {
        let rename = hasOldName(name) ? rename : nil
        return "[Work only on \(name) now; the app takes care of the other files." + (done.isEmpty ? "" : " Done so far, do not do it again:\n\(done)\n")
            + (again ? (rename != nil && changed.contains(name) ? " \(name) still contains \(rename!.old)." : " \(name) is not changed yet.") : "")
            + (rename.map { " For this rename, call edit_file once with oldText \($0.old) and newText \($0.new); the app then replaces every \($0.old) in the file." } ?? "")
            + " 1. call read_file on \(name). 2. call edit_file\(rename == nil ? " with only the lines that change" : ""). Never write the file in your reply. Then reply with one short sentence.]"
    }

    /// Called when the model stopped. A request that ran out of memory or tool
    /// calls, or that missed files it names, goes on in a fresh session.
    public func resume(interrupted: Bool) -> Resume {
        if refused { return interrupted ? .stop : .done }
        if newFileRequested, modes.current != .plan, changed.isEmpty, !retriedNewFile, !Task.isCancelled {
            retriedNewFile = true
            startPart()
            return .with("[No file was created. Choose a suitable filename if needed and call write_file with the requested content. The app asks the user before saving.]")
        }
        if let focus, !isFinished(focus) {
            // The model may say that it is done, but the file did not change. It
            // gets a few turns at most, so this always ends.
            tries += 1
            let trouble = interrupted || outOfCalls || !failures.isEmpty
            if tries < (trouble ? 3 : 2) {
                startPart()
                ui.note("\(focus) is not finished yet, trying again")
                return .with(turn(for: focus, done: "", again: true))
            }
            settled.insert(focus)
            failed.append(focus)
        }
        // The model often says that it is done after the first few files. A file
        // that was only read may be a reference, unless all files are meant.
        // One that was read before the memory was full may still need its change.
        if interrupted || outOfCalls { sweeping = true }
        let missed = changed.isEmpty && focus == nil ? [] : named.filter { !isFinished($0) && !settled.contains($0) && (sweeping || !touched.contains($0) || hadOldName.contains($0)) }
        let done = trim(log.joined(separator: "\n"), to: missed.isEmpty ? 4_000 : 1_500)
        if let next = missed.first {
            focus = next
            tries = 0
            startPart()
            ui.note("Continuing with \(next), \(missed.count) left")
            return .with("[Work only on \(next) now; the app takes care of the other files. Done so far, do not do it again:\n\(done)\n1. call read_file on \(next). 2. call edit_file with only the lines that change. Never write the file in your reply. Then reply with one short sentence.]")
        }
        if focus != nil {
            if !failed.isEmpty { ui.note("Not changed, please check: \(failed.joined(separator: ", "))") }
            return .done
        }
        guard interrupted || outOfCalls && (!log.isEmpty || held) else { return .done }
        // Without progress only one more try, with less text to read.
        guard rounds < 8, log.count > reported || log.isEmpty && !small else { return interrupted ? .stop : .done }
        rounds += 1
        reported = log.count
        small = small || interrupted || held
        held = false
        startPart()
        ui.note("This is a big task. Continuing with the rest")
        let steps = wantsChange ? "Work in small steps: read one file, finish the change in it, then go to the next file." : "Read only what you need, one file at a time. Change files only if the request asks for it."
        return .with(log.isEmpty ? "[\(steps)]" : "[You already started on this. Done so far, do not do it again:\n\(done)\nNow do only what is still missing. \(steps) If nothing is missing, reply with one short sentence.]")
    }

    /// A file counts as done when it changed and, for a rename, has no old name left.
    /// One that never had the old name was named for something else.
    private func isFinished(_ name: String) -> Bool {
        rename == nil ? changed.contains(name) : !hasOldName(name) && (onlyRename || hadOldName.contains(name) || changed.contains(name))
    }

    private func hasOldName(_ name: String) -> Bool {
        guard let rename, let url = try? workspace.resolve(name), let data = try? workspace.data(at: url), let text = try? workspace.text(data, name: name) else { return false }
        return text.contains(rename.old) && !wholeWord(rename.old, in: text).isEmpty
    }

    private func startPart() {
        allowMoreCalls()
        seen = [:] // The next session has not read any file.
    }

    /// False from the third time on that the model looks at the same thing.
    private func isNew(_ key: String) -> Bool {
        looked[key, default: 0] += 1
        return looked[key]! <= 2
    }

    /// While one file has the model's attention, the others wait.
    private func requireTurn(_ name: String) throws {
        if let focus, name != focus, named.contains(name) { throw ToolError("Leave \(name) alone; the app takes care of it. Work only on \(focus).") }
    }

    /// After a command, files may differ from what the model saw.
    func forgetLooks() { looked = [:] }

    /// A new round of tool calls within the same request.
    public func allowMoreCalls() { looked = [:]; calls = 0; returned = 0; failures = [:]; outOfCalls = false }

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
        guard calls <= Self.maxCalls else {
            // Stopped for repeating an error is not the same as running out.
            outOfCalls = !failures.values.contains { $0 >= 3 }
            return "Error: tool limit reached. Stop calling tools and tell the user what is left to do."
        }
        do {
            // `readFile` already fits; this shortens the others. The extra 200 leave its note whole.
            let result = trim(try work(), to: room + 200)
            returned += result.count
            if result == Self.refusal { refused = true }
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
            // "No files." made the model list the same file again and again.
            if (try? workspace.data(at: url)) != nil { return "\(workspace.relative(url)) is a file. Call read_file to see it." }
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
            guard returned < budget || seen[url] != nil || log.isEmpty && !wantsChange else {
                // The model often reads many files at once. This keeps room to change them.
                outOfCalls = true
                held = true
                return "Not read: no room left. First finish the changes in the files you already read. Then stop; the app continues with \(name)."
            }
            ui.note("Reading \(name)")
            if DataQuery.isDatabase(url) {
                touched.insert(name)
                return "\(name) is a database. Ask it with query_data. Its tables:\n" + (try { let data = try DataQuery(url, name: name); return try data.overview() + tips(data, url) }())
            }
            let data = try workspace.data(at: url)
            let text = try workspace.text(data, name: name).replacingOccurrences(of: "\r\n", with: "\n")
            seen[url] = data
            touched.insert(name)
            if text.isEmpty { return "[\(name) is empty]" }
            // Given all rows, the model adds them up in its head, and wrongly.
            if !wantsChange, !mentioned.isEmpty, startLine == nil, ["csv", "tsv"].contains(url.pathExtension.lowercased()) {
                let top = text.split(separator: "\n", maxSplits: 6)
                if top.count == 7, text.count > 1_000 {
                    partly.insert(url)
                    return trim(top.prefix(6).joined(separator: "\n"), to: 1_000) + "\n[more rows not shown. To count, add up or find rows, call query_data.\((try? DataQuery(url, name: name)).map { tips($0, url) } ?? "")]"
                }
            }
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
            if start == 1, taken.count < lines.count, let parts = partsNamed(mentioned, in: lines) {
                partly.insert(url)
                return trim(parts + "\n[These are the parts of \(name) the request names. Use startLine for others.]", to: room)
            }
            let last = first + taken.count - 1
            guard isNew("\(name):\(first):\(data.hashValue)") else {
                return "You already read \(first == 1 && last == lines.count ? name : "these lines of \(name)") and nothing has changed since; the text is above. Use it: make the change with edit_file, or answer."
            }
            if first == 1, last == lines.count { partly.remove(url) } else { partly.insert(url) }
            let body = trim(taken.joined(separator: "\n"), to: room)
            if first == 1, last == lines.count { return body }
            let more = last < lines.count ? " Use startLine \(last + 1) for more." : ""
            return body + "\n[lines \(first)-\(last) of \(lines.count).\(more)]"
        }
    }

    func search(_ query: String) -> String {
        attempt {
            guard !query.isEmpty else { throw ToolError("Search text is empty.") }
            guard isNew("search:\(query)") else { return "You already searched for this and nothing has changed since; the result is above. Use it: make the change with edit_file, or answer." }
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

    /// The model sometimes gives a table's name in place of the file. That is clear
    /// when only one database has such a table.
    private func dataFile(_ path: String) throws -> URL {
        let url = try workspace.resolve(path)
        guard !path.contains("/"), !FileManager.default.fileExists(atPath: url.path) else { return url }
        let found = try workspace.files(under: workspace.resolve(".")).paths.filter { DataQuery.isDatabase($0) }.prefix(20).filter {
            (try? DataQuery($0, name: "").tables())?.contains { $0.lowercased() == path.lowercased() } == true
        }
        return found.count == 1 ? found[0] : url
    }

    func queryData(_ path: String, sql: String?) -> String {
        attempt {
            let url = try dataFile(path), name = workspace.relative(url), sql = sql?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // It copies filters from the rows it saw instead of from the question.
            if let value = unaskedValues(in: sql, request: wording).first(where: { !doubted.contains($0) }) {
                doubted.insert(value)
                let tip = (try? DataQuery(url, name: name)).map { tips($0, url) } ?? ""
                return "Not run: the user did not mention '\(value)'. The question is: \(wording.prefix(400))\nFilter only by what the question says.\(tip) If '\(value)' is right after all, send the same call again."
            }
            guard isNew("query:\(name):\(sql)") else { return "You already asked this; the result is above. Use it to answer." }
            ui.note(sql.isEmpty ? "Looking at the data in \(name)" : "Asking \(name): \(sql.prefix(200))")
            let data = try DataQuery(url, name: name)
            touched.insert(name) // Asked for its content, not for a change.
            guard !sql.isEmpty else { return try data.overview() + tips(data, url) }
            let others = DataQuery.isDatabase(url) ? [] : tableFiles(besides: url)
            do {
                let result = try data.answer(sql) { table in
                    let wanted = (table as NSString).lastPathComponent.lowercased()
                    return others.first { [$0.lastPathComponent.lowercased(), $0.deletingPathExtension().lastPathComponent.lowercased()].contains(wanted) }
                }
                answers += 1
                lastValue = oneValue(result, counting: wording.contains(/\bhow many\b/.ignoresCase())).map { (name, $0.label, $0.value) }
                if !wording.isEmpty, result == "No rows." || result.hasSuffix("\nNULL") && !result.dropLast(5).contains("\n") {
                    return result + "\nNo row fits this query. Check its filter.\(tips(data, url))"
                }
                return wording.isEmpty ? result : spelledOut(result)
            } catch let error as ToolError {
                guard error.description.contains("no such") else { throw error }
                // Most mistakes are wrong names, so the right ones follow.
                if error.description.contains("no such column") { for other in others.prefix(5) { try? data.add(other, as: other.deletingPathExtension().lastPathComponent) } }
                throw ToolError("\(error). \(data.joinHint(for: error.description, sql: sql).map { $0 + ". " } ?? "")The right names are: \(trim(try data.overview(rows: 0), to: 3_000)). Correct the SQL and call query_data again. Do not guess the answer.")
            }
        }
    }

    /// Values and joins that fit the question, over this file and the others it names.
    private func tips(_ data: DataQuery, _ url: URL) -> String {
        guard !wording.isEmpty else { return "" }
        if !DataQuery.isDatabase(url) {
            let others = tableFiles(besides: url), named = Set(namedFiles(in: wording, files: others.map(workspace.relative)))
            for other in others.filter({ named.contains(workspace.relative($0)) }).prefix(3) { try? data.add(other, as: other.deletingPathExtension().lastPathComponent) }
        }
        return data.tips(for: wording)
    }

    /// Other CSV, TSV and JSON files that may be joined: only those the file tools may
    /// read, nearest folder first.
    private func tableFiles(besides url: URL) -> [URL] {
        let all = ((try? workspace.resolve(".")).map { workspace.files(under: $0).paths } ?? []).filter { $0 != url && DataQuery.tableKinds.contains($0.pathExtension.lowercased()) }
            .filter { (try? workspace.resolve(workspace.relative($0))) == $0 }
        let here = url.deletingLastPathComponent()
        return all.filter { $0.deletingLastPathComponent() == here } + all.filter { $0.deletingLastPathComponent() != here }
    }

    func editFile(_ path: String, oldText: String, newText: String) -> String {
        attempt {
            let url = try workspace.resolve(path)
            let name = workspace.relative(url)
            try requireTurn(name)
            // What the model writes fills its memory as well.
            returned += oldText.count + newText.count
            let before = try workspace.data(at: url)
            try requireSeen(url, before)
            let raw = try workspace.text(before, name: name)
            // Work with plain line breaks, then restore Windows ones.
            let windows = raw.contains("\r\n")
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            if windows, text.replacingOccurrences(of: "\n", with: "\r\n") != raw {
                throw ToolError("\(name) mixes line break styles, so it cannot be edited safely.")
            }
            if oldText.isEmpty {
                // What the model sends to add code. Refused, it replaced the whole file instead.
                let added = newText.trimmingCharacters(in: .newlines)
                guard added.contains(where: { !$0.isWhitespace }) else { throw ToolError("oldText and newText are empty.") }
                let existing = Set(definitions(in: text).map(\.name)), twice = definitions(in: added).map(\.name).filter(existing.contains)
                guard twice.isEmpty else { throw ToolError("\(name) already has \(twice.joined(separator: ", ")). To change it, use its present text as oldText. To add other code, leave it out of newText.") }
                let kept = text.replacing(/\n+$/, with: "")
                let edited = (kept.isEmpty ? "" : kept + "\n\n") + added + "\n"
                return try save(windows ? edited.replacingOccurrences(of: "\n", with: "\r\n") : edited, to: url, path: path, before: before, title: "edit \(name)", preview: diff(from: text, to: edited), replaced: "", replacement: added)
            }
            guard oldText != newText else { throw ToolError("oldText and newText are the same, so nothing would change. \(name) already contains this text. If something is wrong, newText must be different code.") }
            let count = text.components(separatedBy: oldText).count - 1
            guard count > 0 else {
                if let exact = sameExceptSpacing(oldText, in: text) {
                    throw ToolError("oldText was not found, because its spaces or line breaks differ. Call edit_file again with exactly this as oldText, and format newText the same way:\n\(exact)")
                }
                if newText.count >= 6, text.contains(newText) { throw ToolError("\(name) already has this change, so it is done. Go on with what is still missing, or stop.") }
                if let (old, new) = renamed(from: oldText, to: newText) {
                    // One block, because the model joins separate lines and loses those between them.
                    let lines = text.components(separatedBy: "\n"), uses = lines.indices.filter { !wholeWord(old, in: lines[$0]).isEmpty }
                    if let first = uses.first, let last = uses.last {
                        let whole = lines[first...last].joined(separator: "\n")
                        let block = whole.count <= 1_500 ? whole : lines[first]
                        if text.components(separatedBy: block).count == 2 {
                            var changed = block
                            for range in wholeWord(old, in: block).reversed() { changed.replaceSubrange(range, with: new) }
                            throw ToolError("\(name) does not contain that text, but it uses \(old). Call edit_file on \(name) with exactly this:\noldText:\n\(block)\nnewText:\n\(changed)")
                        }
                    }
                }
                throw ToolError("oldText was not found. Copy it exactly from read_file, including indentation. To add new code instead, leave oldText empty; newText then goes to the end of the file.")
            }
            if let rename, oldText == rename.old, newText == rename.new {
                var edited = text
                for range in wholeWord(oldText, in: text).reversed() { edited.replaceSubrange(range, with: newText) }
                guard edited != text else { throw ToolError("\(name) has no \(oldText) left.") }
                return try save(windows ? edited.replacingOccurrences(of: "\n", with: "\r\n") : edited, to: url, path: path, before: before, title: "edit \(name)", preview: diff(from: text, to: edited), replaced: text, replacement: edited, onlyRenames: true)
            }
            guard count == 1 else { throw ToolError("oldText matches \(count) places. Include more lines around it.") }
            // The model names one line but sends the whole function. Told to send the whole
            // function as oldText, it often repeated the same call.
            let whole = wholeDefinition(in: text, oldText: oldText, newText: newText)
            let oldText = whole?.old ?? oldText
            if isWholeFile(newText, of: text), !oldText.contains(text.prefix { $0 != "\n" }) {
                let edited = newText.trimmingCharacters(in: .newlines) + "\n"
                return try save(windows ? edited.replacingOccurrences(of: "\n", with: "\r\n") : edited, to: url, path: path, before: before, title: "edit \(name)", preview: diff(from: text, to: edited), replaced: text, replacement: edited)
            }
            let newText = whole?.new ?? withoutRepeatedEnd(in: text, oldText: oldText, newText: newText)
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
            try requireTurn(name)
            returned += content.count
            // After a correct edit the model sometimes types the whole file again, with mistakes.
            if focus == name, changed.contains(name) { throw ToolError("\(name) is already changed. Use edit_file if one more line has to change; otherwise stop and reply with one short sentence.") }
            var info = stat()
            let before = lstat(url.path, &info) == 0 ? try workspace.data(at: url) : nil
            // It also sends both calls at once. A retry may replace the file, in case editing does not work.
            if focus == name, before != nil, tries == 0 { throw ToolError("\(name) exists, so do not write it again. Call edit_file with only the lines that change.") }
            if let before {
                try requireSeen(url, before)
                guard !partly.contains(url) else { throw ToolError("You have seen only parts of \(name), so replacing it would lose the rest. Call edit_file with only the lines that change. To add code at the end, leave oldText empty.") }
            }
            if markdownChecklist, modes.current != .plan, before == nil, url.pathExtension.lowercased() == "md", !content.contains(/(?m)^[ \t]*[-*+][ \t]+\[[ xX]\]/) {
                throw ToolError("This change was not applied because the Markdown checklist has no Markdown checkboxes. Call write_file again with each item written as - [ ] followed by the item.")
            }
            let old = try before.map { try workspace.text($0, name: name) } ?? ""
            guard before == nil || old != content else { throw ToolError("\(name) already has this content.") }
            return try save(content, to: url, path: path, before: before, title: "\(before == nil ? "create" : "replace") \(name)", preview: diff(from: old, to: content), replaced: old, replacement: content)
        }
    }

    /// Saves a page the app built, with the same approval, limits and undo as any
    /// other change. `before` is the text it was made from, nil for a new file.
    public func putPage(_ path: String, content: String, before: String?) -> String {
        attempt {
            let url = try workspace.resolve(path), name = workspace.relative(url)
            var info = stat()
            let old = lstat(url.path, &info) == 0 ? try workspace.data(at: url) : nil
            guard old == before.map({ Data($0.utf8) }) else { throw ToolError("\(name) has changed meanwhile.") }
            // Only the user's "no" may stop it; the page itself was tried out already.
            mayRemove = true
            return try save(content, to: url, path: path, before: old, title: "\(old == nil ? "create" : "change") \(name)", preview: diff(from: before ?? "", to: content), replaced: before ?? "", replacement: content)
        }
    }

    /// The present text of a page, for a change to it.
    public func page(_ path: String) -> String? {
        guard let url = try? workspace.resolve(path), let data = try? workspace.data(at: url) else { return nil }
        return try? workspace.text(data, name: path)
    }

    /// Where a page is, for the user to open it.
    public func pageFile(_ path: String) -> URL? {
        (try? workspace.resolve(path)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// The name, or the name with a number when it is taken.
    public func freeFolder(_ name: String) -> String {
        ([name] + (2...99).map { "\(name)-\($0)" }).first { name in
            var info = stat()
            return (try? workspace.resolve(name)).map { lstat($0.path, &info) != 0 } ?? false
        } ?? name + "-" + UUID().uuidString.prefix(8)
    }

    private func pythonFiles() -> [(path: String, text: String)] {
        guard let root = try? workspace.resolve(".") else { return [] }
        return workspace.files(under: root).paths.filter { $0.pathExtension == "py" }.prefix(200).compactMap { file in
            (try? workspace.text(workspace.data(at: file), name: "")).map { (workspace.relative(file), $0) }
        }
    }

    /// Editing from memory or a guess is the main cause of wrong edits.
    private func requireSeen(_ url: URL, _ data: Data) throws {
        guard let known = seen[url] else { throw ToolError("Call read_file on \(workspace.relative(url)) first, then edit it.") }
        guard known == data else { throw ToolError("\(workspace.relative(url)) changed since you read it. Call read_file again.") }
    }

    private func save(_ content: String, to url: URL, path: String, before: Data?, title: String, preview: [PreviewLine], replaced: String, replacement: String, onlyRenames: Bool = false, remark: String? = nil) throws -> String {
        if ["js", "cjs"].contains(url.pathExtension), case let joined = joinedExports(content), joined != content {
            let old = before.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return try save(joined, to: url, path: path, before: before, title: title, preview: diff(from: old, to: joined), replaced: replaced, replacement: joinedExports(replacement), onlyRenames: onlyRenames, remark: remark)
        }
        let data = Data(content.utf8)
        guard data.count <= Workspace.maxFileSize else { throw ToolError("The new content is too large.") }
        if modes.current == .plan { return Self.planOnly }
        // Asked for a rounded average, the model rounded the numbers in the file.
        if onlyAsks, before != nil { return "Not changed: the user asked a question, so \(workspace.relative(url)) stays as it is. Answer the question: \(wording.prefix(400))" }
        // Send broken code back to the model. After two tries the user decides.
        var preview = preview, doubtful = remark != nil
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
        // Formulas often come without their import. Only a hint, once per file: the name
        // may come from a place this check does not know.
        if name.hasSuffix(".py"), !unknown.contains(url) {
            let before = old.map(undefinedNames) ?? [], elsewhere = missingImports(in: content, name: name, others: pythonFiles()).compactMap { $0.split(separator: " ").last.map(String.init) }
            // In the middle of a rename the other lines still use the old name.
            let missing = undefinedNames(in: content).filter { !before.contains($0) && !elsewhere.contains($0) && !wholeWord($0, in: replacement).isEmpty }
            if !missing.isEmpty {
                unknown.insert(url)
                let names = missing.prefix(5).joined(separator: ", ")
                ui.note("The change uses \(names) without defining it, trying again")
                throw ToolError("This change was not applied because \(name) uses \(names), which is not defined or imported there. Call the tool again with the same change and the missing import at the top of the file, or with the right name.")
            }
        }
        // Asked to add a function, the model often replaces the others with it.
        // The rename the user asked for takes no code away, whatever else it changes.
        let lost = mayRemove || onlyRenames ? [] : lostDefinitions(from: old ?? "", to: content)
        if !lost.isEmpty {
            let names = lost.joined(separator: ", ")
            warned[url, default: 0] += 1
            guard warned[url]! > 2 else {
                ui.note("The change would remove \(names), trying again")
                let both = [replaced, replacement].map { $0.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n") + "\n"
                let example = both.count <= 3_000 ? "To keep \(names) and add your code, make the call again with exactly this as the new text:\n\(both)" : "Make the call again with new text that also contains \(names)."
                throw ToolError("This change was not applied because it would delete \(names) from \(name). \(example)")
            }
            // Told twice, it sends only the new code again. Nobody asked for the old code to
            // go, so keep both when that works. Joining them at once made later steps worse.
            let text = old ?? "", kept = replaced.trimmingCharacters(in: .newlines)
            if !kept.isEmpty, text.components(separatedBy: kept).count == 2, Set(definitions(in: replaced).map(\.name)).isDisjoint(with: definitions(in: replacement).map(\.name)) {
                let joined = text.replacingOccurrences(of: kept, with: kept + "\n\n" + replacement.trimmingCharacters(in: .newlines), options: .literal)
                if !joined.contains("\r"), syntaxProblem(in: joined, name: name) == nil {
                    ui.note("Keeping \(names)")
                    let result = try save(joined, to: url, path: path, before: before, title: title, preview: diff(from: text, to: joined), replaced: "", replacement: replacement, remark: "NOTE: this change keeps \(names), which the model left out")
                    return result.hasPrefix("Edited.") ? result + " \(names) stayed in the file." : result
                }
            }
            doubtful = true
            preview.append(PreviewLine(text: "WARNING: this change removes \(names)", style: .yellow))
        }
        let twice = repeatedDefinitions(in: old ?? "", replaced: replaced, replacement: replacement)
        if twice.count > 1 {
            let names = twice.prefix(5).joined(separator: ", ")
            repeated[url, default: 0] += 1
            guard repeated[url]! > 2 else {
                ui.note("The change would add \(names) a second time, trying again")
                throw ToolError("This change was not applied because newText repeats \(names), which \(name) already has outside oldText. newText must hold only the lines that take the place of oldText.")
            }
            doubtful = true
            preview.append(PreviewLine(text: "WARNING: this change adds \(names) a second time", style: .yellow))
        }
        if let remark { preview.append(PreviewLine(text: remark, style: .yellow)) }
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
        failures = [:]
        looked = [:]
        (rejected[url], warned[url], repeated[url]) = (nil, nil, nil)
        seen[url] = data
        changed.insert(name)
        touched.insert(name)
        log.append("\(before == nil ? "Created" : "Edited") \(name): " + preview.filter { $0.text.hasPrefix("+") || $0.text.hasPrefix("-") }.map { String($0.text.prefix(60)) }.prefix(2).joined(separator: " | "))
        changeText += "\(name)\n" + preview.map(\.text).joined(separator: "\n") + "\n"
        let missing = name.hasSuffix(".py") ? missingImports(in: content, name: name, others: pythonFiles()) : []
        let hint = missing.isEmpty ? "" : " One more change is needed: \(name) uses code from another file. Add at the top of \(name):\n" + missing.joined(separator: "\n")
        return (before == nil ? "Created." : "Edited.") + hint
    }
}

/// Recognize direct requests, not questions about how to create a file.
func isFileCreationRequest(_ text: String) -> Bool {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.contains(/\b(?:do not|don't|never|without)\s+(?:create|make|write|add|generate)\b/.ignoresCase()),
          !text.contains(/\b(?:plan|example|instructions)\s+(?:for|to|on)\b/.ignoresCase()) else { return false }
    return text.contains(/^\s*(?:(?:please|kindly)\s+|(?:can|could|would|will)\s+(?:you|we)\s+|let'?s\s+|i\s+(?:want|need)\s+(?:you\s+)?to\s+)*(?:create|make|write|add|generate)\b[\s\S]{0,160}\bfiles?\b/.ignoresCase())
}

/// When newText is a complete function and oldText only a part of that same function
/// in the file: the text of the whole function there, and newText indented like it.
func wholeDefinition(in text: String, oldText: String, newText: String) -> (old: String, new: String)? {
    let lines = text.components(separatedBy: "\n"), new = newText.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
    func indent(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }
    /// Where the function that starts at `start` ends. Nil when that is not clear.
    func end(of code: [String], from start: Int) -> Int? {
        let head = code[start], depth = indent(head)
        if head.contains(/^\s*(?:async\s+)?def\s.*:\s*(?:#.*)?$/) {
            var last = start
            for index in code.indices.dropFirst(start + 1) where !code[index].allSatisfy(\.isWhitespace) {
                if indent(code[index]) <= depth { break }
                last = index
            }
            return last > start ? last : nil
        }
        if head.contains(/^\s*def\s/) { return code.indices.dropFirst(start + 1).first { indent(code[$0]) <= depth && code[$0].trimmingCharacters(in: .whitespaces) == "end" } }
        var open = 0, seen = false
        for index in code.indices.dropFirst(start) {
            for character in code[index] where character == "{" || character == "}" { open += character == "{" ? 1 : -1; seen = true }
            if seen, open <= 0 { return open == 0 ? index : nil }
            if !seen, index > start { return nil }
        }
        return nil
    }
    guard let name = definedName(new[0]), end(of: new, from: 0) == new.count - 1 else { return nil }
    let places = lines.indices.filter { definedName(lines[$0]) == name }
    guard places.count == 1, let start = places.first, let stop = end(of: lines, from: start), let part = text.range(of: oldText, options: .literal) else { return nil }
    let depth = indent(lines[start]), old = String(lines[start...stop].joined(separator: "\n").dropFirst(depth))
    // Lines before the function, their line breaks, and its indentation.
    let offset = lines[..<start].reduce(0) { $0 + $1.count + 1 } + depth
    let from = text.index(text.startIndex, offsetBy: offset), to = text.index(from, offsetBy: old.count)
    guard from < part.lowerBound, part.upperBound <= to, text.components(separatedBy: old).count == 2 else { return nil }
    let rest = new.dropFirst(), least = rest.filter { !$0.allSatisfy(\.isWhitespace) }.map(indent).min() ?? depth
    let python = new[0].contains(/^\s*(?:async\s+)?def\s.*:/), shallow = indent(new[0]) < depth && (python ? least <= depth : least < depth)
    let shifted = rest.map { shallow && !$0.isEmpty ? String(lines[start].prefix(depth)) + $0 : $0 }
    return (old, ([String(new[0].dropFirst(indent(new[0])))] + shifted).joined(separator: "\n"))
}

/// The name of the function that starts on this line, in any of the usual languages.
private func definedName(_ line: String) -> String? {
    if let match = line.firstMatch(of: /^\s*(?:(?:export|default|public|private|fileprivate|internal|open|static|final|override|mutating|async|pub|unsafe|const)\s+)*(?:def|func|function|fn|fun|sub)\s+(?:\(\w+\s+\*?\w+\)\s*)?([A-Za-z_]\w*)/) { return String(match.1) }
    // C, C++ and Java: a type, a name, parameters, and the opening brace.
    guard let match = line.firstMatch(of: /^\s*(?:[A-Za-z_][\w:<>,\[\]]*[\s*&]+)+([A-Za-z_]\w*)\s*\([^;{}]*\)[^;{}()]*\{/), !line.contains(/^\s*(?:else|return|if|for|while|switch|new|throw|case|do|try|await|catch)\b/) else { return nil }
    return String(match.1)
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

/// The ranges where a name stands alone, not as part of a longer one.
func wholeWord(_ name: String, in line: String) -> [Range<String.Index>] {
    line.matches(of: /[A-Za-z_]\w*/).filter { $0.0 == name }.map(\.range)
}

/// The old and the new name when a change swaps exactly one name for another.
func renamed(from old: String, to new: String) -> (String, String)? {
    func names(_ text: String) -> Set<String> { Set(text.matches(of: /[A-Za-z_]\w*/).map { String($0.0) }) }
    let gone = names(old).subtracting(names(new)), added = names(new).subtracting(names(old))
    guard gone.count == 1, added.count == 1 else { return nil }
    return (gone.first!, added.first!)
}

/// The top of a long file and the lines around each name the request mentions.
/// Nil when it mentions none that is in the file. Very common words do not count.
func partsNamed(_ names: Set<String>, in lines: [String]) -> String? {
    var places: [String: [Int]] = [:]
    for (index, line) in lines.enumerated() {
        for word in Set(line.matches(of: /[A-Za-z_]\w{2,}/).map { String($0.0) }) where names.contains(word) { places[word, default: []].append(index) }
    }
    let found = places.values.filter { $0.count <= 5 }.flatMap { $0 }
    guard !found.isEmpty else { return nil }
    var ranges: [ClosedRange<Int>] = [0...min(9, lines.count - 1)]
    for index in Set(found).sorted().prefix(12) {
        let next = max(0, index - 4)...min(lines.count - 1, index + 10)
        if next.lowerBound <= ranges.last!.upperBound + 1 { ranges[ranges.count - 1] = ranges.last!.lowerBound...max(ranges.last!.upperBound, next.upperBound) } else { ranges.append(next) }
    }
    return ranges.map { "[lines \($0.lowerBound + 1)-\($0.upperBound + 1) of \(lines.count)]\n" + lines[$0].joined(separator: "\n") }.joined(separator: "\n")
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
    let before = Set(definitions(in: old).map(\.name)), after = definitions(in: new), kept = Set(after.map(\.name))
    // Each new name can stand for one old function with the same first line.
    var renamed = after.filter { !before.contains($0.name) }.map(\.code)
    let lines = Set(new.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    return definitions(in: old).filter { item in
        guard !kept.contains(item.name) else { return false }
        if let match = renamed.firstIndex(of: item.code) { renamed.remove(at: match); return false }
        // Code that moved elsewhere, unless a remaining function has the same line.
        return item.code.isEmpty || !lines.contains(item.code) || after.contains { $0.code == item.code }
    }.map(\.name)
}

/// Each function or type with the first line of code after its name.
private func definitions(in text: String) -> [(name: String, code: String)] {
    let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.enumerated().compactMap { index, line in
        let next = lines[(index + 1)...].first { !$0.isEmpty } ?? ""
        if let match = line.firstMatch(of: /^(?:(?:export|default|public|private|fileprivate|internal|open|static|final|override|mutating|async|pub)\s+)*(?:class|struct|enum)\s+([A-Za-z_]\w*)/) { return (String(match.1), next) }
        // C# puts the brace on the next line.
        return definedName(line.hasSuffix(")") && next == "{" ? line + " {" : line).map { ($0, next) }
    }
}

/// Functions and types that a change would add although the same ones stay in the
/// file: the model sometimes replaces one line with a copy of the whole file.
func repeatedDefinitions(in old: String, replaced: String, replacement: String) -> [String] {
    func key(_ item: (name: String, code: String)) -> String { item.name + "\n" + item.code }
    var staying = Set(definitions(in: old).map(key))
    staying.subtract(definitions(in: replaced).map(key))
    return definitions(in: replacement).filter { staying.contains(key($0)) }.map(\.name)
}

/// The names a numbered range such as "part1.py to part10.py" stands for.
func numberedNames(in request: String) -> Set<String> {
    var words: Set<String> = []
    // "Rename step1.py to step4.py" is not a range.
    let moves = request.contains(/\b(?:renam|mov|cop|convert)/.ignoresCase())
    for range in moves ? [] : request.matches(of: /\b([A-Za-z_][\w.\/]{0,80}?)(\d{1,4})(\.\w{1,8})?\s{0,3}(?:to|through|until|-|–)\s{0,3}([\w.\/]{0,80}?)(\d{1,4})(\.\w{1,8})/) {
        guard let first = Int(range.2), let last = Int(range.5), first < last, last - first < 200, range.4.isEmpty || range.4 == range.1 else { continue }
        for number in first...last {
            words.insert("\(range.1)\(number)\(range.6)")
            words.insert("\(range.1)" + String(repeating: "0", count: max(0, range.2.count - "\(number)".count)) + "\(number)\(range.6)")
        }
    }
    return words
}

/// Whether nothing but the rename is asked, so that no judgement is needed.
func asksOnlyToRename(_ request: String, files: [String]) -> Bool {
    guard let match = request.firstMatch(of: /\brename\s.+?\sto\s+[`'"]?[A-Za-z_]\w*[`'"]?/.ignoresCase()) else { return false }
    var rest = request.replacingCharacters(in: match.range, with: " ")
    for file in files { rest = rest.replacing(file, with: " ").replacing((file as NSString).lastPathComponent, with: " ") }
    let known: Set = ["please", "can", "could", "you", "in", "across", "throughout", "the", "whole", "entire", "this", "my", "project", "codebase", "code", "repo", "everywhere", "all", "every", "file", "files", "including", "where", "it", "is", "called", "used", "and", "its", "uses", "usages", "calls"]
    return rest.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "_") }.allSatisfy { known.contains(String($0)) }
}

/// The old and new name when a request asks to rename something in the code.
func renameAsked(in request: String) -> (old: String, new: String)? {
    // After the new name the request has to end or go on with something else. In "to
    // a clearer name" the word is part of a description.
    guard !request.contains(/\bhow\b/.ignoresCase()),
          let match = request.firstMatch(of: /\brename\s+(?:the\s+)?(?:(?:function|method|class|struct|enum|type|variable|constant|field|parameter)\s+)?[`'"]?([A-Za-z_]\w*)(?:\(\))?[`'"]?\s+to\s+[`'"]?([A-Za-z_]\w*)(?:\(\))?[`'"]?(?=\s*$|\s*[,;:!?)\n]|\.(?:\s|$)|\s+(?:in|across|throughout|everywhere|inside|within|and|including|but|then|please|for|wherever)\b)/.ignoresCase()),
          match.1 != match.2, !notNames.contains(String(match.1)), !notNames.contains(String(match.2)) else { return nil }
    return (String(match.1), String(match.2))
}

/// Words that stand for a name or belong to the language. "Rename the function to
/// compute" does not say which function, and must not replace every `function`.
private let notNames: Set<String> = [
    "function", "method", "class", "struct", "enum", "type", "variable", "constant", "field", "parameter", "file", "files", "folder", "project", "name", "names",
    "it", "this", "that", "them", "these", "those", "everything", "something", "anything", "one", "a", "an", "the", "be", "use", "match", "better", "shorter", "clearer",
    "def", "func", "fn", "let", "var", "const", "return", "if", "else", "for", "while", "in", "import", "from", "self", "super", "new", "try", "catch", "throw", "switch", "case", "break",
    "public", "private", "static", "protocol", "interface", "extension", "void", "int", "string", "bool", "true", "false", "nil", "null", "none", "None", "True", "False",
]

/// Whether a rename is meant for the whole project, even if it names a file too.
func meansWholeProject(_ request: String) -> Bool {
    request.contains(/\beverywhere\b(?!\s+in\s+[\w.\/\-]+\.\w)|\b(?:whole|entire|across|throughout)\b[^.]{0,20}\b(?:project|codebase|code|repo\w*|files)\b|\b(?:project|codebase|repo\w*|(?:all|every)(?:\s+the)?\s+files?),?\s+(?:including|even|also)\b/.ignoresCase())
}

/// The project files a request names: by path, by name, or as a numbered range
/// such as "part1.py to part10.py".
func namedFiles(in request: String, files: [String]) -> [String] {
    let words = Set(request.matches(of: /[\w.\/\-]+/).map { String($0.0).trimmingCharacters(in: CharacterSet(charactersIn: "./")) }).union(numberedNames(in: request))
    let count = Dictionary(files.map { (($0 as NSString).lastPathComponent, 1) }, uniquingKeysWith: +)
    let found = files.filter { file in
        let name = (file as NSString).lastPathComponent
        // The same name in several folders is unclear, so then only the path counts.
        return words.contains(file) || words.contains(name) && count[name] == 1
    }
    return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// Whether the user's own words ask to take code away.
public func asksToRemove(_ request: String) -> Bool {
    request.contains(/\b(?:remov|delet|drop|replac|rewrit|merg|clean|simplif|get rid|start over)/.ignoresCase())
}

/// Import lines for Python functions and classes that `text` calls, that exist in
/// exactly one other file, and that it neither defines nor imports.
func missingImports(in text: String, name: String, others: [(path: String, text: String)]) -> [String] {
    guard name.hasSuffix(".py"), !text.contains("import *") else { return [] }
    let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }.joined(separator: "\n")
    var known = Set<String>()
    for match in code.matches(of: /(?:def|class)\s+(\w+)/) { known.insert(String(match.1)) }
    for match in code.matches(of: /(\w+)\s*=[^=]/) { known.insert(String(match.1)) }
    // Names in imports, parameters and loops.
    for match in code.matches(of: /(?:import\s+|def\s+\w+\(|lambda\s+|for\s+|as\s+)([^:\n]*)/) {
        for word in match.1.matches(of: /\w+/) { known.insert(String(word.0)) }
    }
    var definedIn: [String: Set<String>] = [:]
    for other in others where other.path != name {
        for line in other.text.split(separator: "\n") {
            if let match = line.prefixMatch(of: /(?:def|class)\s+(\w+)\s*[(:]/) { definedIn[String(match.1), default: []].insert(other.path) }
        }
    }
    var lines: [String] = []
    for match in code.matches(of: /(^|[^\w.])([A-Za-z_]\w*)\(/) {
        let called = String(match.2)
        guard known.insert(called).inserted else { continue }
        guard let homes = definedIn[called], homes.count == 1, let home = homes.first else { continue }
        // Files next to each other import by name, unless the folder is a package.
        let path = home as NSString, folder = path.deletingLastPathComponent
        let same = folder == (name as NSString).deletingLastPathComponent && !others.contains { $0.path == folder + "/__init__.py" }
        let module = ((same ? path.lastPathComponent : home) as NSString).deletingPathExtension.replacing("/", with: ".")
        lines.append("from \(module) import \(called)")
    }
    return lines
}

/// Whether a message is a question and asks for nothing to be changed. Unsure means no.
func isOnlyQuestion(_ request: String) -> Bool {
    !request.isEmpty && !asksForChange(request)
        && !request.contains(/\b(?:chang|fix|add|renam|set|replac|updat|mak|convert|edit|improv|refactor|translat|correct|writ|sav|stor|put|insert|creat|generat|remov|delet|drop|clean|sort|mov|solv|repair|do it|apply|implement|turn|us(?:e|ing) .* instead)/.ignoresCase())
}

/// Text values a query compares with although the request does not mention them. The
/// start of the word is enough: "Norwegian" mentions Norway.
func unaskedValues(in sql: String, request: String) -> [String] {
    guard !request.isEmpty else { return [] }
    let request = request.lowercased()
    let compared = sql.matches(of: /(?:=|<>)\s*'([^']{2,60})'/).map { String($0.1) }
    let listed = sql.matches(of: /\bin\s*\(\s*('[^()]*')\s*\)/.ignoresCase()).flatMap { $0.1.matches(of: /'([^']{2,60})'/).map { String($0.1) } }
    return (compared + listed).filter { value in
        guard value.contains(where: \.isLetter), !value.contains(where: { $0.isNumber || $0 == "%" }) else { return false }
        return !request.contains(value.lowercased().prefix(max(4, value.count - 3)))
    }
}

/// The model miscounts rows. Spelling out a lone number as well ("The result is exactly
/// 50") did not help in three alternating runs and made one question fail each time.
func spelledOut(_ result: String) -> String {
    let lines = result.components(separatedBy: "\n")
    return lines.count < 3 || lines.last?.hasPrefix("[more") == true ? result : result + "\n[\(lines.count - 1) rows]"
}

/// Two lines such as `module.exports = { a };` made into one. Only the last one counts in
/// JavaScript, so the names of the others are lost. Anything less simple stays as it is.
func joinedExports(_ text: String) -> String {
    var lines = text.components(separatedBy: "\n"), names: [String] = []
    let places = lines.indices.filter { lines[$0].contains(/^\s*module\.exports\s*=[^=]/) }
    guard places.count > 1 else { return text }
    for place in places {
        guard let match = lines[place].wholeMatch(of: /module\.exports\s*=\s*(?:\{([^{}]*)\}|([A-Za-z_$][\w$]*))\s*;?\s*/) else { return text }
        for name in (match.1 ?? match.2 ?? "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty && !names.contains(name) { names.append(name) }
    }
    lines[places.last!] = "module.exports = { \(names.joined(separator: ", ")) };"
    for place in places.dropLast().reversed() { lines.remove(at: place) }
    return lines.joined(separator: "\n")
}

/// Whether newText is the complete new version of a file. Nothing at the top level of the
/// old one may be missing from it.
func isWholeFile(_ new: String, of old: String) -> Bool {
    func top(_ text: String) -> [String] { text.components(separatedBy: "\n").filter { $0.first.map { !$0.isWhitespace && !"})]".contains($0) } ?? false } }
    let before = top(old), after = top(new), names = Set(definitions(in: old).map(\.name))
    guard before.count > 1, !names.isEmpty, before.first == after.first, lostDefinitions(from: old, to: new).isEmpty, names.isSubset(of: definitions(in: new).map(\.name)) else { return false }
    return before.allSatisfy { after.contains($0) || !definitions(in: $0).isEmpty }
}

/// A result with one value, or the number of rows when the question asks for a count.
func oneValue(_ result: String, counting: Bool) -> (label: String, value: String)? {
    let lines = result.components(separatedBy: "\n")
    guard lines.count > 1, !lines[0].contains(" | "), lines.last?.hasPrefix("[more") == false else { return nil }
    if lines.count == 2 { return lines[1] == "NULL" ? nil : (lines[0], lines[1]) }
    return counting ? ("the number of rows for \(lines[0])", "\(lines.count - 1)") : nil
}

/// Whether a reply contains a value, also rounded or as a percentage.
func mentions(_ value: String, in reply: String) -> Bool {
    guard let number = Double(value) else { return reply.localizedCaseInsensitiveContains(value) }
    let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    if let small = Int(exactly: number), words.indices.contains(small), reply.range(of: "(?i)\\b\(words[small])\\b", options: .regularExpression) != nil { return true }
    return reply.replacing(/(\d),(?=\d{3}(?!\d))/) { String($0.1) }.matches(of: /-?\d+(?:\.(\d+))?/).contains { match in
        let said = Double(match.0) ?? .nan, half = 0.5 * pow(10, -Double(match.1?.count ?? 0)) + 1e-9
        return abs(said - number) <= half || abs(said - number * 100) <= half
    }
}

extension Toolbox {
    /// What the data says when the reply does not say it. The model copies numbers wrongly
    /// (20018 became 200) even when told the exact result. Only after a single query: with
    /// more of them the last may be a step on the way, such as a count for a percentage.
    public func dataNote(for reply: String) -> String? {
        guard onlyAsks, answers == 1, let last = lastValue, !mentions(last.value, in: reply) else { return nil }
        return "Checked with \(last.file): \(last.label) is \(last.value). The reply does not say that."
    }

    /// The libraries used by the files the request names.
    public func importsInNamedFiles() -> [String] {
        let files = (try? workspace.resolve(".")).map { workspace.files(under: $0).paths } ?? []
        let named = Set(namedFiles(in: wording, files: files.map(workspace.relative)).prefix(3))
        return files.filter { $0.pathExtension == "py" && named.contains(workspace.relative($0)) }.flatMap { url -> [String] in
            guard let data = try? workspace.data(at: url), let text = try? workspace.text(data, name: "") else { return [] }
            return text.components(separatedBy: "\n").flatMap { line -> [String] in
                if let match = line.firstMatch(of: /^\s*from\s+(\w+)/) { return [String(match.1)] }
                guard let match = line.firstMatch(of: /^\s*import\s+(.+)/) else { return [] }
                return match.1.split(separator: ",").compactMap { $0.firstMatch(of: /\w+/).map { String($0.0) } }
            }
        }
    }

    /// Whether the request can be answered without the project; see `asksForFact`.
    public func needsOnlyFacts() -> Bool {
        asksForFact(wording, files: (try? workspace.resolve(".")).map { workspace.files(under: $0).paths.map(workspace.relative) } ?? [])
    }
}
