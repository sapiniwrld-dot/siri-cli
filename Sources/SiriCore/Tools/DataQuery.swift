import Foundation
import SQLite3

/// Answers questions about data with SQL, so that the database does the
/// arithmetic and not the model. Reading only: databases are opened read-only and
/// SQLite itself refuses every statement that is not a plain SELECT.
final class DataQuery {
    static let maxSize = 200_000_000, maxTableSize = 20_000_000
    static let maxRows = 50, maxCell = 200, maxColumns = 300, seconds = 5.0
    private static let header = Data("SQLite format 3\0".utf8)

    private var db: OpaquePointer?
    private var deadline = Date.distantFuture
    /// A CSV or JSON file has a single table, called data.
    private let single: Bool
    /// That file's own name without its ending, which the model uses for the table.
    private let ownName: String

    static func isDatabase(_ url: URL) -> Bool {
        // Opening a pipe would wait forever.
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: header.count)) == header
    }

    /// `url` must already have passed the workspace's path checks.
    init(_ url: URL, name: String) throws {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw ToolError("\(name) does not exist. Use list_files to see the files.") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ToolError("\(name) is not a file.") }
        single = !Self.isDatabase(url)
        ownName = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        if !single {
            guard info.st_size <= Self.maxSize else { throw ToolError("\(name) is too large.") }
            // Immutable keeps SQLite from making helper files next to the database.
            // With unsaved pages in a -wal or -journal file it has to look at that too.
            let busy = ["-wal", "-journal"].contains { end in
                var extra = stat()
                return stat(url.path + end, &extra) == 0 && extra.st_size > 0
            }
            let path = url.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "/._-"))) ?? url.path
            guard sqlite3_open_v2("file:\(path)?mode=ro" + (busy ? "" : "&immutable=1"), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw failure() }
        } else {
            guard info.st_size <= Self.maxTableSize else { throw ToolError("\(name) is too large.") }
            guard let data = try? Data(contentsOf: url) else { throw ToolError("Cannot read \(name).") }
            let table = try Self.table(in: data, name: name)
            guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw failure() }
            try load(table, as: "data")
        }
        addDateFunctions()
        // A prepared database must not run functions of its own choosing.
        sqlite3_exec(db, "PRAGMA trusted_schema = OFF; PRAGMA temp_store = MEMORY;", nil, nil, nil)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 50_000_000)
        sqlite3_progress_handler(db, 10_000, { context in
            let query = Unmanaged<DataQuery>.fromOpaque(context!).takeUnretainedValue()
            return Date.now > query.deadline || Task.isCancelled ? 1 : 0
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit { sqlite3_close_v2(db) }

    private func failure() -> ToolError {
        let code = sqlite3_errcode(db) & 0xff
        // Repairing it would mean writing, which only the owner's app should do.
        if code == SQLITE_READONLY, sqlite3_extended_errcode(db) != SQLITE_READONLY {
            return ToolError("The database has an unfinished change, so its content is not reliable. Tell the user to open it once in the app it belongs to.")
        }
        if code == SQLITE_BUSY { return ToolError("Another app is writing to the database right now. Try again later.") }
        if code == SQLITE_AUTH || code == SQLITE_READONLY { return ToolError("query_data can only read, with one SELECT.") }
        if code == SQLITE_INTERRUPT { return ToolError("The query took too long. Make it simpler.") }
        return ToolError(db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open the data.")
    }

    /// Only reading gets past this, whatever the statement looks like.
    private func onlyReading(_ on: Bool) {
        sqlite3_set_authorizer(db, on ? { _, action, _, second, _, _ in
            switch action {
            case SQLITE_SELECT, SQLITE_READ, SQLITE_RECURSIVE: SQLITE_OK
            case SQLITE_FUNCTION: second.map { String(cString: $0).lowercased() } == "load_extension" ? SQLITE_DENY : SQLITE_OK
            default: SQLITE_DENY
            }
        } : nil, nil)
    }

    // MARK: Asking

    /// `file` finds another table file of the project by its name, for joins.
    func answer(_ sql: String, file: (String) -> URL? = { _ in nil }) throws -> String {
        var sql = sql
        // Each round settles one name the database does not know.
        for _ in 0..<6 {
            do { return try read(sql) } catch let error as ToolError {
                guard single, let next = try settled(sql, error.description, file) else { throw error }
                sql = next
            }
        }
        return try read(sql)
    }

    private func read(_ sql: String) throws -> String {
        onlyReading(true)
        defer { onlyReading(false) }
        let result = try run(withDecimals(sql), limit: Self.maxRows)
        // The heading shows the query as it was asked.
        let heading = result.prefix { $0 != "\n" }
        return String(heading).replacing("*1.0/", with: "/") + result.dropFirst(heading.count)
    }

    /// The model names the table after the file, whatever it is told.
    private func settled(_ sql: String, _ error: String, _ file: (String) -> URL?) throws -> String? {
        if error.hasPrefix("no such column"), !sql.contains(/\bfrom\b/.ignoresCase()) {
            let clause = sql.firstRange(of: /\s+(?:where|group\s+by|order\s+by|limit)\b|\s*;?\s*$/.ignoresCase())?.lowerBound ?? sql.endIndex
            return sql[..<clause] + " FROM data" + sql[clause...]
        }
        guard let missing = error.wholeMatch(of: /no such table: (.+)/)?.1, missing != "data" else { return nil }
        let base = Self.baseName(String(missing))
        func renamed(to table: String) -> String? {
            let name = missing.split(separator: ".").map { "[\"'`\\[]?" + NSRegularExpression.escapedPattern(for: String($0)) + "[\"'`\\]]?" }.joined(separator: "\\.")
            let fixed = sql.replacingOccurrences(of: "(?i)\\b(from|join)\\s+[\"'`\\[]?" + name + "[\"'`\\]]?(?![\\w.])", with: "$1 " + NSRegularExpression.escapedTemplate(for: table), options: .regularExpression)
            return fixed == sql ? nil : fixed
        }
        if base.lowercased() == ownName.lowercased() {
            // A view keeps "orders.id" working next to other tables.
            try nameOwnTable()
            return base == missing ? sql : renamed(to: quoted(base))
        }
        if let url = file(String(missing)) {
            try add(url, as: base)
            return base == missing ? sql : renamed(to: quoted(base))
        }
        return renamed(to: "data")
    }

    private static func baseName(_ table: String) -> String {
        let end = (table as NSString).pathExtension.lowercased()
        return tableKinds.contains(end) ? (table as NSString).deletingPathExtension : table
    }

    static let tableKinds = ["csv", "tsv", "tab", "json"]

    private func nameOwnTable() throws {
        guard ownName.lowercased() != "data" else { return }
        guard sqlite3_exec(db, "CREATE VIEW IF NOT EXISTS \(quoted(ownName)) AS SELECT * FROM data", nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    /// Loads another table file next to the first one. `url` must have passed the
    /// workspace's path checks.
    func add(_ url: URL, as table: String) throws {
        var info = stat()
        let name = url.lastPathComponent
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ToolError("\(name) is not a file.") }
        guard info.st_size <= Self.maxTableSize else { throw ToolError("\(name) is too large.") }
        guard let data = try? Data(contentsOf: url) else { throw ToolError("Cannot read \(name).") }
        try load(Self.table(in: data, name: name), as: table)
    }

    /// YEAR, MONTH and DAY, which other databases have and the model uses. A date in
    /// another form is an error: a count of 0 would look like an answer.
    private func addDateFunctions() {
        for (index, name) in ["year", "month", "day"].enumerated() {
            sqlite3_create_function_v2(db, name, 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, UnsafeMutableRawPointer(bitPattern: index + 1), { context, _, values in
                guard let value = values?[0], sqlite3_value_type(value) != SQLITE_NULL, let raw = sqlite3_value_text(value) else { return sqlite3_result_null(context) }
                let text = String(cString: raw)
                guard let match = text.firstMatch(of: /^\s*(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)/) else {
                    return sqlite3_result_error(context, "YEAR, MONTH and DAY need dates such as 2026-03-31, but this one is \(text.prefix(40)). Use LIKE or substr() that fits this form.", -1)
                }
                let parts = [match.1, match.2, match.3]
                sqlite3_result_int(context, Int32(parts[Int(bitPattern: sqlite3_user_data(context)) - 1]) ?? 0)
            }, nil, nil, nil)
        }
    }

    private func run(_ sql: String, limit: Int, until end: Date? = nil) throws -> String {
        deadline = end ?? Date.now.addingTimeInterval(Self.seconds)
        defer { deadline = .distantFuture }
        var statement: OpaquePointer?, rest = ""
        let code = sql.withCString { start in
            var tail: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v2(db, start, -1, &statement, &tail)
            rest = tail.map { String(cString: $0) } ?? ""
            return code
        }
        defer { sqlite3_finalize(statement) }
        guard code == SQLITE_OK else { throw failure() }
        guard let statement, sqlite3_stmt_readonly(statement) != 0, sqlite3_column_count(statement) > 0, rest.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ";"))).isEmpty else {
            throw ToolError("query_data can only read, with one SELECT.")
        }
        let columns = 0..<sqlite3_column_count(statement)
        var lines = [columns.map { sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "" }.joined(separator: " | ")]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure() }
            guard lines.count <= limit else { lines.append("[more rows not shown; use LIMIT, count or sum]"); break }
            lines.append(columns.map { cell(statement, $0) }.joined(separator: " | "))
        }
        return lines.count == 1 ? "No rows." : lines.joined(separator: "\n")
    }

    private func cell(_ statement: OpaquePointer, _ column: Int32) -> String {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: return "NULL"
        case SQLITE_BLOB: return "[\(sqlite3_column_bytes(statement, column)) bytes]"
        default:
            let text = sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            return (text.count > Self.maxCell ? text.prefix(Self.maxCell) + "…" : text).replacing("\n", with: " ")
        }
    }

    /// The tables of a database, for a name that is not a file.
    func tables() throws -> [String] {
        try run("SELECT name FROM sqlite_master WHERE type IN ('table'\(single ? "" : ", 'view'")) AND name NOT LIKE 'sqlite_%' ORDER BY name", limit: 30)
            .components(separatedBy: "\n").dropFirst().filter { !$0.hasPrefix("[more") }
    }

    private func columns(_ table: String, onlyText: Bool = false) -> [String] {
        ((try? run("SELECT lower(name) FROM pragma_table_info(\(quoted(table, "'")))" + (onlyText ? " WHERE type LIKE '%TEXT%' OR type LIKE '%CHAR%'" : ""), limit: Self.maxColumns)) ?? "").components(separatedBy: "\n").dropFirst().map { $0 }
    }

    /// The table of a single file is called after the file.
    private func shown(_ table: String) -> String { single && table == "data" ? ownName : table }

    /// How two tables fit together, judged by names such as customer_id.
    private func join(_ base: String, _ other: String) -> String? {
        let here = columns(base), there = columns(other)
        func link(_ table: String, in list: [String]) -> String? {
            let name = table.lowercased()
            return [name, String(name.dropLast(name.hasSuffix("s") ? 1 : 0))].flatMap { [$0 + "_id", $0 + "id"] }.first(where: list.contains)
        }
        let (first, second) = (shown(base), shown(other))
        let on = if let key = link(second, in: here), there.contains("id") { "\(second).id = \(first).\(key)" } else if let key = link(first, in: there), here.contains("id") { "\(first).id = \(second).\(key)" } else { nil as String? }
        return on.map { "FROM \(first) JOIN \(second) ON \($0)" }
    }

    /// For "no such column": where that column is, and how to get at it. The model
    /// otherwise asks the same table again and again.
    func joinHint(for error: String, sql: String) -> String? {
        guard let column = error.wholeMatch(of: /no such column: (?:\w+\.)?(\w+)/)?.1.lowercased(),
              let from = sql.firstMatch(of: /\bfrom\s+["'`\[]?(\w+)/.ignoresCase())?.1.lowercased(), let names = try? tables(),
              let base = names.first(where: { shown($0).lowercased() == from || $0.lowercased() == from }) else { return nil }
        if let other = names.first(where: { $0 != base && columns($0).contains(column) }) {
            return "\(column) is in \(shown(other))." + (join(base, other).map { " Use: \($0)" } ?? "")
        }
        // It joins on a column that the other table does not have.
        let joined = sql.matches(of: /\bjoin\s+["'`\[]?(\w+)/.ignoresCase()).map { $0.1.lowercased() }
        return names.first { joined.contains($0.lowercased()) }.flatMap { join(base, $0) }.map { "Use: \($0)" }
    }

    /// What in the tables fits the words of a question: text values it mentions, and
    /// how the tables join. The model otherwise takes a value from the rows it saw.
    func tips(for question: String) -> String {
        guard let all = try? tables(), !question.isEmpty else { return "" }
        let names = (all.filter { single && $0 == "data" } + all.filter { !(single && $0 == "data") }).prefix(6)
        let end = Date.now.addingTimeInterval(2)
        var found: [String] = []
        for table in names {
            for column in columns(table, onlyText: true).prefix(20) {
                // Long lists are names or remarks rather than categories.
                guard let values = try? run("SELECT DISTINCT \(quoted(column)) FROM \(quoted(table)) LIMIT 201", limit: 201, until: end).components(separatedBy: "\n").dropFirst(), values.count <= 200 else { continue }
                for value in values where value != "NULL" && value.count > 1 && value.contains(where: \.isLetter) && !value.contains("'") {
                    guard question.range(of: "(?i)(?<!\\w)" + NSRegularExpression.escapedPattern(for: value) + "(?!\\w)", options: .regularExpression) != nil else { continue }
                    found.append("\(names.count > 1 ? shown(table) + "." : "")\(column) = '\(value)'")
                }
            }
        }
        let joins = names.dropFirst().compactMap { join(names[0], $0) }.prefix(3)
        return (found.isEmpty ? "" : " In this question: \(found.prefix(6).joined(separator: ", ")).") + (joins.isEmpty ? "" : " To join: \(joins.joined(separator: "; ")).")
    }

    /// The tables with their columns, sizes and first rows.
    func overview(rows: Int = 3) throws -> String {
        let names = try tables()
        guard !names.isEmpty else { return "It has no tables." }
        // One broken view or slow table must not hide the others. All of them share
        // the time of one query.
        let end = Date.now.addingTimeInterval(Self.seconds)
        return names.map { name in
            guard let columns = try? run("SELECT trim(name || ' ' || type) FROM pragma_table_info(\(quoted(name, "'")))", limit: Self.maxColumns).components(separatedBy: "\n").dropFirst().joined(separator: ", ") else {
                return "\(name) (cannot be read)"
            }
            let count = (try? run("SELECT count(*) FROM \(quoted(name))", limit: 1, until: end))?.components(separatedBy: "\n").last
            let first = rows == 0 || count == "0" ? nil : try? run("SELECT * FROM \(quoted(name)) LIMIT \(rows)", limit: rows, until: end).components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            return "\(name) (\(columns))" + (count.map { ", \($0) rows" } ?? "") + (first.map { "\n" + $0 } ?? "")
        }.joined(separator: "\n")
    }

    // MARK: Tables from CSV and JSON

    private func load(_ table: (columns: [String], rows: [[String?]]), as name: String) throws {
        let indices = table.columns.indices
        let numeric = indices.map { column in
            let values = table.rows.compactMap { $0[column] }
            // "007" and long ids are names, not numbers.
            return !values.isEmpty && values.allSatisfy { $0.wholeMatch(of: /\s*-?(?:(?:0|[1-9]\d{0,14})(?:\.\d*)?|\.\d+)(?:[eE][+\-]?\d{1,3})?\s*/) != nil }
        }
        let types = indices.map { column in !numeric[column] ? "TEXT" : table.rows.contains { $0[column]?.contains(/[.eE]/) == true } ? "REAL" : "INTEGER" }
        let definition = indices.map { quoted(table.columns[$0]) + " " + types[$0] }.joined(separator: ", ")
        guard sqlite3_exec(db, "CREATE TABLE \(quoted(name)) (\(definition)); BEGIN", nil, nil, nil) == SQLITE_OK else { throw failure() }
        var insert: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO \(quoted(name)) VALUES (\(indices.map { _ in "?" }.joined(separator: ",")))", -1, &insert, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(insert) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in table.rows {
            // The type of the column turns the text of a number into a number.
            for (index, value) in row.enumerated() {
                if let value { sqlite3_bind_text(insert, Int32(index + 1), numeric[index] ? value.trimmingCharacters(in: .whitespaces) : value, -1, copy) } else { sqlite3_bind_null(insert, Int32(index + 1)) }
            }
            guard sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
            sqlite3_reset(insert)
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private static func table(in data: Data, name: String) throws -> (columns: [String], rows: [[String?]]) {
        let kind = (name as NSString).pathExtension.lowercased()
        var columns: [String], rows: [[String?]]
        if kind == "json" {
            guard let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { throw ToolError("\(name) is not valid JSON.") }
            // Either a list, one field that holds the list, or a single record.
            let lists = (json as? [String: Any])?.values.compactMap { $0 as? [[String: Any]] }.filter { !$0.isEmpty } ?? []
            let records = json as? [[String: Any]] ?? (lists.count == 1 ? lists[0] : (json as? [String: Any]).map { [$0] }) ?? []
            columns = Set(records.flatMap(\.keys)).sorted()
            rows = records.map { record in columns.map { text(of: record[$0]) } }
        } else if ["csv", "tsv", "tab"].contains(kind) {
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else { throw ToolError("\(name) is not a text file.") }
            let all = csvRows(text)
            columns = all.first ?? []
            rows = all.dropFirst().map { row in columns.indices.map { $0 < row.count && !row[$0].isEmpty ? row[$0] : nil } }
        } else {
            throw ToolError("query_data reads SQLite databases, CSV, TSV and JSON files. Use read_file for \(name).")
        }
        guard !columns.isEmpty else { throw ToolError("\(name) has no table in it.") }
        guard columns.count <= maxColumns else { throw ToolError("\(name) has too many columns.") }
        var used: Set<String> = []
        columns = columns.enumerated().map { index, column in
            let base = column.trimmingCharacters(in: .whitespaces)
            var title = base.isEmpty ? "column\(index + 1)" : base
            while !used.insert(title.lowercased()).inserted { title += "_\(index + 1)" }
            return title
        }
        return (columns, rows)
    }

    private static func text(of value: Any?) -> String? {
        switch value {
        case nil, is NSNull: return nil
        case let text as String: return text
        case let number as NSNumber: return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "1" : "0") : number.stringValue
        default: return (try? JSONSerialization.data(withJSONObject: value!, options: [.fragmentsAllowed, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        }
    }
}

private func quoted(_ name: String, _ mark: String = "\"") -> String { mark + name.replacing(mark, with: mark + mark) + mark }

/// SQLite drops the decimals of 1 / 4; other databases and people do not. Leaves quoted
/// text and comments alone.
func withDecimals(_ sql: String) -> String {
    sql.replacing(/'[^']*'|"[^"]*"|`[^`]*`|\[[^\]]*\]|--[^\n]*|\/\*[\s\S]*?\*\/|\//) { $0.0 == "/" ? "*1.0/" : String($0.0) }
}

/// Rows of a CSV file. Finds the separator in the first line.
func csvRows(_ text: String) -> [[String]] {
    let text = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
    var inQuotes = false, seen: [Character: Int] = [:]
    for character in text {
        if character == "\"" { inQuotes.toggle() } else if !inQuotes {
            if character.isNewline { break }
            if ",;\t|".contains(character) { seen[character, default: 0] += 1 }
        }
    }
    let separator = seen.max { $0.value < $1.value }?.key ?? ","
    var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
    var index = text.startIndex
    while index < text.endIndex {
        let character = text[index]
        index = text.index(after: index)
        if quoted {
            if character != "\"" { field.append(character) } else if index < text.endIndex, text[index] == "\"" {
                field.append("\"")
                index = text.index(after: index)
            } else { quoted = false }
        } else if character == "\"", field.isEmpty { quoted = true } else if character == separator { row.append(field); field = "" } else if character.isNewline {
            if !row.isEmpty || !field.isEmpty { rows.append(row + [field]) }
            row = []
            field = ""
        } else { field.append(character) }
    }
    if !row.isEmpty || !field.isEmpty { rows.append(row + [field]) }
    return rows
}
